import { openIntent, type OpenIntentParams } from "./open-intent.js";
import { quoteOpenIntent } from "./quote.js";
import { usdcAddress } from "./chains.js";
import { waitForFills } from "./monitor-intent.js";
import { mergeFillResults } from "./merge-fill-results.js";
import { recordAndLogOpenAnalysis } from "./intent-analysis.js";
import type { BuildIntentAnalysisParams } from "./intent-analysis.js";
export type { BuildIntentAnalysisParams } from "./intent-analysis.js";
import type { FillOutcome, OpenResult, PairOutcome } from "./report.js";

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

export { mergeFillResults } from "./merge-fill-results.js";

export function errorMessage(err: unknown): string {
  if (err instanceof Error) return err.message;
  return String(err);
}

export async function tryQuoteAndOpen(
  params: OpenIntentParams & {
    inputAssetAddress?: string;
    outputAssetAddress?: string;
  },
): Promise<PairOutcome> {
  const { originChainId, destinationChainId } = params;
  const amount = params.amount;
  if (!amount) {
    return {
      originChainId,
      destinationChainId,
      quoteOk: false,
      openOk: false,
      failedStep: "quote",
      error: "amount is required",
      label: params.extraEnv?.label,
    };
  }

  let outputAmount: string;
  let quoteResponse: unknown;
  let openIntentAmounts: Awaited<ReturnType<typeof quoteOpenIntent>>["openIntentAmounts"];
  try {
    const quoted = await quoteOpenIntent({
      originChainId,
      destinationChainId,
      amount,
      inputAssetAddress: params.inputAssetAddress ?? usdcAddress(originChainId),
      outputAssetAddress: params.outputAssetAddress ?? usdcAddress(destinationChainId),
      label: params.extraEnv?.label,
    });
    outputAmount = quoted.outputAmount;
    quoteResponse = quoted.quoteResponse;
    openIntentAmounts = quoted.openIntentAmounts;
  } catch (err) {
    console.error(
      `Quote failed ${originChainId} -> ${destinationChainId}: ${errorMessage(err)}`,
    );
    return {
      originChainId,
      destinationChainId,
      quoteOk: false,
      openOk: false,
      failedStep: "quote",
      error: errorMessage(err),
      label: params.extraEnv?.label,
    };
  }

  try {
    const open = await openIntent({
      ...params,
      amount,
      outputAmount,
      // Map quote asset addresses onto open-intent token fields when callers only set the quote keys.
      outputToken:
        params.outputToken ?? params.outputAssetAddress ?? usdcAddress(destinationChainId),
      inputToken: params.inputToken ?? params.inputAssetAddress,
    });
    await recordAndLogOpenAnalysis(
      {
        label: open.label,
        originChainId,
        destinationChainId,
        inputAssetAddress: params.inputAssetAddress ?? usdcAddress(originChainId),
        outputAssetAddress:
          params.outputAssetAddress ?? usdcAddress(destinationChainId),
        inputAmountGross: amount,
        outputAmount,
        quoteResponse,
        openIntentAmounts,
      },
      open,
    );
    return {
      originChainId,
      destinationChainId,
      quoteOk: true,
      openOk: true,
      orderId: open.orderId,
      txHash: open.txHash,
      fillDeadline: open.fillDeadline,
      openedAtMs: open.openedAtMs,
      label: open.label,
    };
  } catch (err) {
    console.error(
      `Open failed ${originChainId} -> ${destinationChainId}: ${errorMessage(err)}`,
    );
    return {
      originChainId,
      destinationChainId,
      quoteOk: true,
      openOk: false,
      failedStep: "open",
      error: errorMessage(err),
      label: params.extraEnv?.label,
    };
  }
}

export function collectOpens(outcomes: PairOutcome[]): OpenResult[] {
  const opens: OpenResult[] = [];
  for (const outcome of outcomes) {
    if (
      !outcome.openOk ||
      !outcome.orderId ||
      !outcome.txHash ||
      outcome.fillDeadline === undefined ||
      outcome.openedAtMs === undefined
    ) {
      continue;
    }
    opens.push({
      originChainId: outcome.originChainId,
      destinationChainId: outcome.destinationChainId,
      orderId: outcome.orderId,
      txHash: outcome.txHash,
      fillDeadline: outcome.fillDeadline,
      openedAtMs: outcome.openedAtMs,
      label: outcome.label,
    });
  }
  return opens;
}

export async function monitorOpens(
  opens: OpenResult[],
): Promise<FillOutcome[]> {
  if (opens.length === 0) return [];
  return waitForFills(opens);
}

/** Wait for a single open to fill and return the merged `PairOutcome`. */
export async function waitForOpenFill(
  open: OpenResult,
  analysisParams?: BuildIntentAnalysisParams,
): Promise<PairOutcome> {
  if (analysisParams) {
    await recordAndLogOpenAnalysis(analysisParams, open);
  }
  const outcome = openResultToPairOutcome(open);
  const fills = await monitorOpens(collectOpens([outcome]));
  return mergeFillResults([outcome], fills)[0];
}

export async function runPairsWithFillMonitor(
  outcomes: PairOutcome[],
): Promise<PairOutcome[]> {
  const fills = await monitorOpens(collectOpens(outcomes));
  return mergeFillResults(outcomes, fills);
}

/** Converts a successful open into a `PairOutcome` seed for `runPairsWithFillMonitor`. */
export function openResultToPairOutcome(open: OpenResult): PairOutcome {
  return {
    originChainId: open.originChainId,
    destinationChainId: open.destinationChainId,
    quoteOk: true,
    openOk: true,
    orderId: open.orderId,
    txHash: open.txHash,
    fillDeadline: open.fillDeadline,
    openedAtMs: open.openedAtMs,
    label: open.label,
  };
}

export type TwoIntentRunOptions = {
  /** When true, wait for the first intent to fill before quoting and opening the second. */
  waitForFillBetween?: boolean;
};

/**
 * Opens exactly two intents via `tryQuoteAndOpen`, then waits for fills.
 * With `waitForFillBetween`, the second leg is quoted and opened only after the first fills
 * (for paths where a concurrent fill would move pool or stake rates).
 */
export async function runTwoIntentsWithFillMonitor(
  opens: Array<OpenIntentParams & { inputAssetAddress?: string; outputAssetAddress?: string }>,
  options?: TwoIntentRunOptions,
): Promise<PairOutcome[]> {
  const outcomes: PairOutcome[] = [];
  for (let i = 0; i < opens.length; i++) {
    const outcome = await tryQuoteAndOpen(opens[i]);
    outcomes.push(outcome);

    if (i < opens.length - 1) {
      if (options?.waitForFillBetween) {
        const open = collectOpens([outcome])[0];
        if (open) {
          const filled = await waitForOpenFill(open);
          outcomes[outcomes.length - 1] = filled;
        }
      } else {
        await sleep(2000);
      }
    }
  }
  return runPairsWithFillMonitor(outcomes);
}
