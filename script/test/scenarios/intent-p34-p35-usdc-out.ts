/**
 * P34/P35 — USDC (Subtensor EVM) -> Sepolia ETH / Sepolia USDC-ERC20 intents.
 *
 * P34: USDC (Subtensor EVM) -> ETH (Sepolia)         — noSwap, outputToken=NATIVE_TOKEN
 * P35: USDC (Subtensor EVM) -> USDC-ERC20 (Sepolia)  — noSwap, outputToken=USDC (Sepolia)
 */
import { requireBroadcastEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { NATIVE_TOKEN, DEFAULT_OPEN_AMOUNT } from "../lib/constants.js";

import { runTwoIntentsWithFillMonitor } from "../lib/pair-run.js";
import { usdcAddress } from "../lib/chains.js";
import {
  printPairSummaryTable,
  failScenario,
  passScenario,
  pairSucceeded,
} from "../lib/report.js";

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const amount = DEFAULT_OPEN_AMOUNT.toString();

  const merged = await runTwoIntentsWithFillMonitor(
    [
      {
        originChainId: subtensorChainId(),
        destinationChainId: ethChainId(),
        amount,
        outputAssetAddress: NATIVE_TOKEN,
        mode: "noSwap",
        extraEnv: { label: "P34: USDC(subtensorChainId())->ETH(Sepolia)" },
      },
      {
        originChainId: subtensorChainId(),
        destinationChainId: ethChainId(),
        amount,
        outputAssetAddress: usdcAddress(ethChainId()),
        mode: "noSwap",
        extraEnv: { label: "P35: USDC(subtensorChainId())->USDC-ERC20(Sepolia)" },
      },
    ],
    { waitForFillBetween: true },
  );

  printPairSummaryTable("intent-p34-p35-usdc-out", merged);

  const failed = merged.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(`${failed.length} of ${merged.length} intent(s) failed (see table above)`);
  }
  passScenario("P34/P35: USDC(subtensorChainId()) -> ETH/USDC-ERC20 (Sepolia) both filled");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
