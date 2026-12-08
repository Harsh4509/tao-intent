/**
 * P40/P47 — Sepolia ETH / Sepolia USDC-ERC20 -> USDC (Subtensor EVM) intents.
 *
 * P40: ETH (Sepolia) -> USDC (subtensorChainId())         — nativeSwap, outputToken=USDC (subtensorChainId())
 * P47: USDC-ERC20 (Sepolia) -> USDC (subtensorChainId())  — noSwap, outputToken=USDC (subtensorChainId())
 */
import { requireBroadcastEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { DEFAULT_OPEN_AMOUNT } from "../lib/constants.js";

import { openIntent } from "../lib/open-intent.js";
import { quoteOutputAmount, quoteV3SwapInputWeiForOpen } from "../lib/quote.js";
import { usdcAddress, rpcUrlForChainId, defaultPoolFee } from "../lib/chains.js";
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
  const outputToken = usdcAddress(subtensorChainId());
  const outcomes: PairOutcome[] = [];

  // P40: ETH (Sepolia, nativeSwap) -> USDC (subtensorChainId())
  const outputAmount40 = await quoteOutputAmount({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount,
    inputAssetAddress: usdcAddress(ethChainId()),
    outputAssetAddress: outputToken,
  });
  const swapInputAmount40 = quoteV3SwapInputWeiForOpen({
    chainId: ethChainId(),
    rpcUrl: rpcUrlForChainId(ethChainId()),
    amountOutUsdc: amount,
    poolFee: defaultPoolFee(ethChainId()),
  });
  const open40 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount,
    outputAmount: outputAmount40,
    outputToken,
    swapInputAmount: swapInputAmount40,
    poolFee: String(defaultPoolFee(ethChainId())),
    mode: "nativeSwap",
    extraEnv: { label: "P40: ETH(Sepolia)->USDC(subtensorChainId())" },
  });
  outcomes.push(
    await waitForOpenFill(
      open40,
      ({
        label: open40.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: outputToken,
        inputAmountGross: amount,
        outputAmount: outputAmount40,
        originEscrowUsdcRaw: amount,
      }),
    ),
  );

  // P47: USDC-ERC20 (Sepolia, noSwap) -> USDC (subtensorChainId())
  const outputAmount47 = await quoteOutputAmount({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount,
    inputAssetAddress: usdcAddress(ethChainId()),
    outputAssetAddress: outputToken,
  });
  const open47 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount,
    outputAmount: outputAmount47,
    outputToken,
    mode: "noSwap",
    extraEnv: { label: "P47: USDC-ERC20(Sepolia)->USDC(subtensorChainId())" },
  });
  outcomes.push(
    await waitForOpenFill(
      open47,
      ({
        label: open47.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: outputToken,
        inputAmountGross: amount,
        outputAmount: outputAmount47,
        originEscrowUsdcRaw: amount,
      }),
    ),
  );

  printPairSummaryTable("intent-p40-p47-usdc-subtensor-in", outcomes);

  const failed = outcomes.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(`${failed.length} of ${outcomes.length} intent(s) failed (see table above)`);
  }
  passScenario("P40/P47: ETH/USDC-ERC20 (Sepolia) -> USDC (subtensorChainId()) both filled");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
