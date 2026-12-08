/**
 * P20/P21 — Subtensor native subtensorChainId() (EVM) -> Sepolia ETH / Sepolia USDC-ERC20 intents.
 *
 * P20: subtensorChainId() (EVM) -> ETH (Sepolia)         — nativeSwap, outputToken=NATIVE_TOKEN
 * P21: subtensorChainId() (EVM) -> USDC-ERC20 (Sepolia)  — nativeSwap, outputToken=USDC (Sepolia)
 */
import { requireBroadcastEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { NATIVE_TOKEN, NATIVE_TAO_OUTBOUND_INPUT_WEI } from "../lib/constants.js";

import { openIntent } from "../lib/open-intent.js";
import { quoteFromWtaoInput } from "../lib/quote.js";
import { usdcAddress } from "../lib/chains.js";
import { waitForOpenFill } from "../lib/pair-run.js";
import { wethAddress } from "../lib/chains.js";
import {
  printPairSummaryTable,
  failScenario,
  passScenario,
  pairSucceeded,
  type PairOutcome,
} from "../lib/report.js";

/** ~0.2 native subtensorChainId() (18 decimals) — exact-input size for the HTTP quoter (~30 USDC escrow). */
const NATIVE_INPUT_WEI = NATIVE_TAO_OUTBOUND_INPUT_WEI.toString();

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const outcomes: PairOutcome[] = [];

  const quote20 = await quoteFromWtaoInput({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    wtaoAmountWei: NATIVE_INPUT_WEI,
    outputAssetAddress: NATIVE_TOKEN,
  });
  const open20 = await openIntent({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    amount: quote20.amount,
    outputAmount: quote20.outputAmount,
    outputToken: NATIVE_TOKEN,
    swapInputAmount: quote20.swapInputAmount,
    poolFee: quote20.poolFee,
    mode: "nativeSwap",
    extraEnv: { label: "P20: subtensorChainId()(EVM)->ETH(Sepolia)" },
  });
  outcomes.push(
    await waitForOpenFill(
      open20,
      ({
        label: open20.label,
        originChainId: subtensorChainId(),
        destinationChainId: ethChainId(),
        inputAssetAddress: wethAddress(subtensorChainId()),
        outputAssetAddress: NATIVE_TOKEN,
        inputAmountGross: NATIVE_INPUT_WEI,
        outputAmount: quote20.outputAmount,
        originEscrowUsdcRaw: quote20.amount,
        openIntentAmounts: quote20,
      }),
    ),
  );

  const quote21 = await quoteFromWtaoInput({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    wtaoAmountWei: NATIVE_INPUT_WEI,
    outputAssetAddress: usdcAddress(ethChainId()),
  });
  const open21 = await openIntent({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    amount: quote21.amount,
    outputAmount: quote21.outputAmount,
    outputToken: usdcAddress(ethChainId()),
    swapInputAmount: quote21.swapInputAmount,
    poolFee: quote21.poolFee,
    mode: "nativeSwap",
    extraEnv: { label: "P21: subtensorChainId()(EVM)->USDC-ERC20(Sepolia)" },
  });
  outcomes.push(
    await waitForOpenFill(
      open21,
      ({
        label: open21.label,
        originChainId: subtensorChainId(),
        destinationChainId: ethChainId(),
        inputAssetAddress: wethAddress(subtensorChainId()),
        outputAssetAddress: usdcAddress(ethChainId()),
        inputAmountGross: NATIVE_INPUT_WEI,
        outputAmount: quote21.outputAmount,
        originEscrowUsdcRaw: quote21.amount,
        openIntentAmounts: quote21,
      }),
    ),
  );

  printPairSummaryTable("intent-p20-p21-tao-evm-out", outcomes);

  const failed = outcomes.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(`${failed.length} of ${outcomes.length} intent(s) failed (see table above)`);
  }
  passScenario("P20/P21: subtensorChainId()(EVM) -> ETH/USDC-ERC20 (Sepolia) both filled");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
