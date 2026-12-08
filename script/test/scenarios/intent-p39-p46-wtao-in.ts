/**
 * P39/P46 — Sepolia ETH / Sepolia USDC-ERC20 -> wTAO (on subtensorChainId()) intents.
 *
 * P39: ETH (Sepolia) -> wTAO (subtensorChainId())         — nativeSwap, outputToken=wTAO
 * P46: USDC-ERC20 (Sepolia) -> wTAO (subtensorChainId())  — noSwap, outputToken=wTAO
 */
import { requireBroadcastEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { DEFAULT_OPEN_AMOUNT } from "../lib/constants.js";

import { openIntent } from "../lib/open-intent.js";
import { quoteOpenIntent, quoteV3SwapInputWeiForOpen } from "../lib/quote.js";
import { usdcAddress, wethAddress, rpcUrlForChainId, defaultPoolFee } from "../lib/chains.js";
import { waitForOpenFill } from "../lib/pair-run.js";
import {
  printPairSummaryTable,
  failScenario,
  passScenario,
  pairSucceeded,
  type PairOutcome,
} from "../lib/report.js";

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const amount = DEFAULT_OPEN_AMOUNT.toString();
  const outputToken = wethAddress(subtensorChainId());
  const outcomes: PairOutcome[] = [];

  // P39: ETH (Sepolia, nativeSwap) -> wTAO (subtensorChainId())
  const quoted39 = await quoteOpenIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount,
    inputAssetAddress: usdcAddress(ethChainId()),
    outputAssetAddress: outputToken,
    label: "P39: ETH(Sepolia)->wTAO(subtensorChainId())",
  });
  const swapInputAmount39 = quoteV3SwapInputWeiForOpen({
    chainId: ethChainId(),
    rpcUrl: rpcUrlForChainId(ethChainId()),
    amountOutUsdc: amount,
    poolFee: defaultPoolFee(ethChainId()),
  });
  const open39 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount,
    outputAmount: quoted39.outputAmount,
    outputToken,
    swapInputAmount: swapInputAmount39,
    poolFee: String(defaultPoolFee(ethChainId())),
    mode: "nativeSwap",
    extraEnv: { label: "P39: ETH(Sepolia)->wTAO(subtensorChainId())" },
  });
  outcomes.push(
    await waitForOpenFill(
      open39,
      ({
        label: open39.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: outputToken,
        inputAmountGross: amount,
        outputAmount: quoted39.outputAmount,
        quoteResponse: quoted39.quoteResponse,
        openIntentAmounts: quoted39.openIntentAmounts,
        originEscrowUsdcRaw: amount,
      }),
    ),
  );

  const quoted46 = await quoteOpenIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount,
    inputAssetAddress: usdcAddress(ethChainId()),
    outputAssetAddress: outputToken,
    label: "P46: USDC-ERC20(Sepolia)->wTAO(subtensorChainId())",
  });
  const open46 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount,
    outputAmount: quoted46.outputAmount,
    outputToken,
    mode: "noSwap",
    extraEnv: { label: "P46: USDC-ERC20(Sepolia)->wTAO(subtensorChainId())" },
  });
  outcomes.push(
    await waitForOpenFill(
      open46,
      ({
        label: open46.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: outputToken,
        inputAmountGross: amount,
        outputAmount: quoted46.outputAmount,
        quoteResponse: quoted46.quoteResponse,
        openIntentAmounts: quoted46.openIntentAmounts,
        originEscrowUsdcRaw: amount,
      }),
    ),
  );

  printPairSummaryTable("intent-p39-p46-wtao-in", outcomes);

  const failed = outcomes.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(`${failed.length} of ${outcomes.length} intent(s) failed (see table above)`);
  }
  passScenario("P39/P46: ETH/USDC-ERC20 (Sepolia) -> wTAO (subtensorChainId()) both filled");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
