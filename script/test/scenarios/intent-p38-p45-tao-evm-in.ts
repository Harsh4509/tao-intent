/**
 * P38/P45 — Sepolia ETH / Sepolia USDC-ERC20 -> native subtensorChainId() (EVM) intents.
 *
 * P38: ETH (Sepolia) -> subtensorChainId() (EVM)         — nativeSwap, outputToken=NATIVE_TOKEN (no transfer_tao)
 * P45: USDC-ERC20 (Sepolia) -> subtensorChainId() (EVM)  — noSwap, outputToken=NATIVE_TOKEN (no transfer_tao)
 */
import { requireBroadcastEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { NATIVE_TOKEN, DEFAULT_OPEN_AMOUNT } from "../lib/constants.js";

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
  const amountP45 = DEFAULT_OPEN_AMOUNT.toString();
  const amountP38 = DEFAULT_OPEN_AMOUNT.toString();
  const outcomes: PairOutcome[] = [];

  // P38: ETH (Sepolia, nativeSwap) -> subtensorChainId() (EVM native)
  const outputAmount38 = await quoteOutputAmount({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amountP38,
    inputAssetAddress: usdcAddress(ethChainId()),
    outputAssetAddress: NATIVE_TOKEN,
  });
  const swapInputAmount38 = quoteV3SwapInputWeiForOpen({
    chainId: ethChainId(),
    rpcUrl: rpcUrlForChainId(ethChainId()),
    amountOutUsdc: amountP38,
    poolFee: defaultPoolFee(ethChainId()),
  });
  const open38 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amountP38,
    outputAmount: outputAmount38,
    outputToken: NATIVE_TOKEN,
    swapInputAmount: swapInputAmount38,
    poolFee: String(defaultPoolFee(ethChainId())),
    mode: "nativeSwap",
    extraEnv: { label: "P38: ETH(Sepolia)->subtensorChainId()(EVM)" },
  });
  outcomes.push(
    await waitForOpenFill(
      open38,
      ({
        label: open38.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: NATIVE_TOKEN,
        inputAmountGross: amountP38,
        outputAmount: outputAmount38,
        originEscrowUsdcRaw: amountP38,
      }),
    ),
  );

  // P45: USDC-ERC20 (Sepolia, noSwap) -> subtensorChainId() (EVM native)
  const outputAmount45 = await quoteOutputAmount({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amountP45,
    inputAssetAddress: usdcAddress(ethChainId()),
    outputAssetAddress: NATIVE_TOKEN,
  });
  const open45 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amountP45,
    outputAmount: outputAmount45,
    outputToken: NATIVE_TOKEN,
    mode: "noSwap",
    extraEnv: { label: "P45: USDC-ERC20(Sepolia)->subtensorChainId()(EVM)" },
  });
  outcomes.push(
    await waitForOpenFill(
      open45,
      ({
        label: open45.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: NATIVE_TOKEN,
        inputAmountGross: amountP45,
        outputAmount: outputAmount45,
        originEscrowUsdcRaw: amountP45,
      }),
    ),
  );

  printPairSummaryTable("intent-p38-p45-tao-evm-in", outcomes);

  const failed = outcomes.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(`${failed.length} of ${outcomes.length} intent(s) failed (see table above)`);
  }
  passScenario("P38/P45: ETH/USDC-ERC20 (Sepolia) -> subtensorChainId() (EVM) both filled");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
