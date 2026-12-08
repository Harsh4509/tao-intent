/**
 * P27/P28 — wTAO -> Sepolia ETH / Sepolia USDC-ERC20 intents.
 *
 * P27: wTAO -> ETH (Sepolia)         — withSwap, inputToken=wTAO, outputToken=NATIVE_TOKEN
 * P28: wTAO -> USDC-ERC20 (Sepolia)  — withSwap, inputToken=wTAO, outputToken=USDC (Sepolia)
 */
import { requireBroadcastEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { NATIVE_TOKEN, WTAO_OUTBOUND_INPUT_WEI } from "../lib/constants.js";

import { openIntent } from "../lib/open-intent.js";
import { quoteFromWtaoInput } from "../lib/quote.js";
import { usdcAddress, wethAddress } from "../lib/chains.js";
import { waitForOpenFill } from "../lib/pair-run.js";
import {
  printPairSummaryTable,
  failScenario,
  passScenario,
  pairSucceeded,
  type PairOutcome,
} from "../lib/report.js";

/** 0.18 wTAO (18 decimals) — exact-input size for the HTTP quoter. */
const WTAO_INPUT_WEI = WTAO_OUTBOUND_INPUT_WEI.toString();

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const inputToken = wethAddress(subtensorChainId());
  const outcomes: PairOutcome[] = [];

  const quote27 = await quoteFromWtaoInput({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    wtaoAmountWei: WTAO_INPUT_WEI,
    outputAssetAddress: NATIVE_TOKEN,
  });
  const open27 = await openIntent({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    amount: quote27.amount,
    outputAmount: quote27.outputAmount,
    outputToken: NATIVE_TOKEN,
    swapInputAmount: quote27.swapInputAmount,
    inputToken,
    poolFee: quote27.poolFee,
    mode: "withSwap",
    extraEnv: { label: "P27: wTAO->ETH(Sepolia)" },
  });
  outcomes.push(
    await waitForOpenFill(
      open27,
      ({
        label: open27.label,
        originChainId: subtensorChainId(),
        destinationChainId: ethChainId(),
        inputAssetAddress: inputToken,
        outputAssetAddress: NATIVE_TOKEN,
        inputAmountGross: WTAO_INPUT_WEI,
        outputAmount: quote27.outputAmount,
        originEscrowUsdcRaw: quote27.amount,
        openIntentAmounts: quote27,
      }),
    ),
  );

  const quote28 = await quoteFromWtaoInput({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    wtaoAmountWei: WTAO_INPUT_WEI,
    outputAssetAddress: usdcAddress(ethChainId()),
  });
  const open28 = await openIntent({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    amount: quote28.amount,
    outputAmount: quote28.outputAmount,
    outputToken: usdcAddress(ethChainId()),
    swapInputAmount: quote28.swapInputAmount,
    inputToken,
    poolFee: quote28.poolFee,
    mode: "withSwap",
    extraEnv: { label: "P28: wTAO->USDC-ERC20(Sepolia)" },
  });
  outcomes.push(
    await waitForOpenFill(
      open28,
      ({
        label: open28.label,
        originChainId: subtensorChainId(),
        destinationChainId: ethChainId(),
        inputAssetAddress: inputToken,
        outputAssetAddress: usdcAddress(ethChainId()),
        inputAmountGross: WTAO_INPUT_WEI,
        outputAmount: quote28.outputAmount,
        originEscrowUsdcRaw: quote28.amount,
        openIntentAmounts: quote28,
      }),
    ),
  );

  printPairSummaryTable("intent-p27-p28-wtao-out", outcomes);

  const failed = outcomes.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(`${failed.length} of ${outcomes.length} intent(s) failed (see table above)`);
  }
  passScenario("P27/P28: wTAO -> ETH/USDC-ERC20 (Sepolia) both filled");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
