import { requireBroadcastEnv } from "../lib/env.js";
import { SMALLEST_OPEN_AMOUNT } from "../lib/constants.js";
import { meshChainPairs } from "../lib/intent-env.js";
import { tryQuoteAndOpen, runPairsWithFillMonitor } from "../lib/pair-run.js";
import {
  printPairSummaryTable,
  failScenario,
  passScenario,
  pairSucceeded,
  type PairOutcome,
} from "../lib/report.js";

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const amount = SMALLEST_OPEN_AMOUNT.toString();
  const outcomes: PairOutcome[] = [];

  for (const { origin, dest } of meshChainPairs()) {
    outcomes.push(
      await tryQuoteAndOpen({
        originChainId: origin,
        destinationChainId: dest,
        amount,
        mode: "noSwap",
      }),
    );
    await new Promise((resolve) => setTimeout(resolve, 2000));
  }

  const merged = await runPairsWithFillMonitor(outcomes);
  printPairSummaryTable("s1-usdc-chain-mesh", merged);

  const failed = merged.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(
      `${failed.length} of ${merged.length} pairs failed (see table above)`,
    );
  }
  const opened = merged.filter((o) => o.openOk).length;
  passScenario(`All ${opened} opened intents filled`);
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
