export type OpenResult = {
  originChainId: number;
  destinationChainId: number;
  orderId: string;
  txHash: string;
  fillDeadline: number;
  /** On-chain open time (ms since epoch), from the open tx block timestamp. */
  openedAtMs: number;
  /** Block number of the open transaction on the origin chain. */
  openBlock?: number;
  label?: string;
};

export type FillOutcome = OpenResult & {
  filled: boolean;
  elapsedMs: number;
  orderStatus?: number;
  fillTxHash?: string;
  fillSolver?: string;
  destSwapUsdcSpentRaw?: string;
  slippageUsdc?: number;
  slippagePct?: number;
};

/** Per origin/destination pair: quote, open, and optional fill monitoring. */
export type PairOutcome = {
  originChainId: number;
  destinationChainId: number;
  quoteOk: boolean;
  openOk: boolean;
  fillOk?: boolean;
  failedStep?: "quote" | "open" | "fill";
  error?: string;
  orderId?: string;
  txHash?: string;
  fillDeadline?: number;
  openedAtMs?: number;
  elapsedMs?: number;
  orderStatus?: number;
  label?: string;
  fillTxHash?: string;
  slippageUsdc?: number;
  slippagePct?: number;
};

export function pairSucceeded(outcome: PairOutcome): boolean {
  return outcome.quoteOk && outcome.openOk && outcome.fillOk === true;
}

function stepMark(ok: boolean | undefined): string {
  if (ok === true) return "ok ";
  if (ok === false) return "fail";
  return " - ";
}

function truncateError(message: string, maxLen = 48): string {
  const oneLine = message.replace(/\s+/g, " ").trim();
  if (oneLine.length <= maxLen) return oneLine;
  return oneLine.slice(0, maxLen - 1) + "…";
}

export function printPairSummaryTable(title: string, rows: PairOutcome[]): void {
  console.log(`\n=== ${title} ===`);
  console.log("origin -> dest   | orderId     | quote | open | fill | label / error");
  for (const row of rows) {
    const pair = `${row.originChainId} -> ${row.destinationChainId}`;
    const orderId = row.orderId ? `${row.orderId.slice(0, 10)}…` : "-".padEnd(11);
    const err = row.error ? truncateError(row.error) : "";
    const slip =
      row.slippageUsdc != null && row.slippagePct != null
        ? ` slip=${row.slippageUsdc.toFixed(2)}USDC (${row.slippagePct.toFixed(2)}%)`
        : "";
    const trail = [row.label, err].filter(Boolean).join(" | ");
    console.log(
      `${pair.padEnd(17)}| ${orderId.padEnd(11)} | ${stepMark(row.quoteOk)} | ${stepMark(row.openOk)} | ${stepMark(row.fillOk)} | ${trail}${slip}`,
    );
  }
  const failed = rows.filter((r) => !pairSucceeded(r));
  if (failed.length > 0) {
    const byStep = (step: PairOutcome["failedStep"]) =>
      failed.filter((r) => r.failedStep === step).length;
    console.log(
      `\n${failed.length} of ${rows.length} pair(s) failed (quote: ${byStep("quote")}, open: ${byStep("open")}, fill: ${byStep("fill")}).`,
    );
  }
}

export function printSummaryTable(title: string, rows: FillOutcome[]): void {
  console.log(`\n=== ${title} ===`);
  console.log(
    "origin -> dest | orderId | filled | elapsedMs",
  );
  for (const row of rows) {
    const pair = `${row.originChainId} -> ${row.destinationChainId}`;
    const id = row.orderId.slice(0, 10) + "…";
    console.log(`${pair.padEnd(16)} | ${id} | ${row.filled ? "yes" : "no "} | ${row.elapsedMs}`);
  }
  const failed = rows.filter((r) => !r.filled);
  if (failed.length > 0) {
    console.log(`\n${failed.length} intent(s) not filled within timeout.`);
  }
}

export function failScenario(message: string): never {
  console.error(`FAIL: ${message}`);
  process.exit(1);
}

export function passScenario(message: string): void {
  console.log(`PASS: ${message}`);
}
