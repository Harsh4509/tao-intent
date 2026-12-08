import type { FillOutcome, PairOutcome } from "./report.js";

/**
 * Merge per-order fill results into open outcomes.
 * Must key by `orderId` (not origin/destination): path scenarios often open
 * multiple intents on the same route (e.g. P13/P14 both 945 -> Sepolia).
 */
export function mergeFillResults(
  outcomes: PairOutcome[],
  fills: FillOutcome[],
): PairOutcome[] {
  const fillByOrderId = new Map(fills.map((f) => [f.orderId.toLowerCase(), f]));

  return outcomes.map((outcome) => {
    if (!outcome.openOk || !outcome.orderId) return outcome;

    const fill = fillByOrderId.get(outcome.orderId.toLowerCase());
    if (!fill) return outcome;

    if (fill.filled) {
      return {
        ...outcome,
        fillOk: true,
        elapsedMs: fill.elapsedMs,
        orderStatus: fill.orderStatus,
        fillTxHash: fill.fillTxHash,
        slippageUsdc: fill.slippageUsdc,
        slippagePct: fill.slippagePct,
      };
    }

    return {
      ...outcome,
      fillOk: false,
      failedStep: "fill",
      error: "Not filled within timeout",
      elapsedMs: fill.elapsedMs,
      orderStatus: fill.orderStatus,
    };
  });
}
