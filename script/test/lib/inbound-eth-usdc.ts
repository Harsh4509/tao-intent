import { ethChainId, subtensorChainId } from "./intent-env.js";
import { DEFAULT_OPEN_AMOUNT } from "./constants.js";
import { openIntent } from "./open-intent.js";
import { quoteOpenIntent, quoteV3SwapInputWeiForOpen } from "./quote.js";
import { chainLabel, defaultPoolFee, rpcUrlForChainId, usdcAddress } from "./chains.js";
import { waitForOpenFill } from "./pair-run.js";
import { failScenario, pairSucceeded, passScenario, printPairSummaryTable, type PairOutcome } from "./report.js";

/**
 * Two opens onto one Subtensor output token, matching the other inbound scenarios:
 * native ETH swap-in, then USDC with no origin swap. The second quote runs after the
 * first fill. Origin and destination follow INTENT_ENV (Sepolia→945 or Ethereum→964).
 */
export async function runEthAndUsdcToSubtensorOutput(params: {
  scenarioName: string;
  outputToken: string;
  outputAssetLabel: string;
}): Promise<void> {
  const amount = DEFAULT_OPEN_AMOUNT.toString();
  const origin = ethChainId();
  const destination = subtensorChainId();
  const originName = chainLabel(origin);
  const outputToken = params.outputToken;
  const outcomes: PairOutcome[] = [];

  const ethLabel = `ETH(${originName})->${params.outputAssetLabel}(${destination})`;
  const quotedEth = await quoteOpenIntent({
    originChainId: origin,
    destinationChainId: destination,
    amount,
    inputAssetAddress: usdcAddress(origin),
    outputAssetAddress: outputToken,
    label: ethLabel,
  });
  const swapInputAmount = quoteV3SwapInputWeiForOpen({
    chainId: origin,
    rpcUrl: rpcUrlForChainId(origin),
    amountOutUsdc: amount,
    poolFee: defaultPoolFee(origin),
  });
  const openEth = await openIntent({
    originChainId: origin,
    destinationChainId: destination,
    amount,
    outputAmount: quotedEth.outputAmount,
    outputToken,
    swapInputAmount,
    poolFee: String(defaultPoolFee(origin)),
    mode: "nativeSwap",
    extraEnv: { label: ethLabel },
  });
  outcomes.push(
    await waitForOpenFill(openEth, {
      label: openEth.label,
      originChainId: origin,
      destinationChainId: destination,
      inputAssetAddress: usdcAddress(origin),
      outputAssetAddress: outputToken,
      inputAmountGross: amount,
      outputAmount: quotedEth.outputAmount,
      quoteResponse: quotedEth.quoteResponse,
      openIntentAmounts: quotedEth.openIntentAmounts,
      originEscrowUsdcRaw: amount,
    }),
  );

  const usdcLabel = `USDC-ERC20(${originName})->${params.outputAssetLabel}(${destination})`;
  const quotedUsdc = await quoteOpenIntent({
    originChainId: origin,
    destinationChainId: destination,
    amount,
    inputAssetAddress: usdcAddress(origin),
    outputAssetAddress: outputToken,
    label: usdcLabel,
  });
  const openUsdc = await openIntent({
    originChainId: origin,
    destinationChainId: destination,
    amount,
    outputAmount: quotedUsdc.outputAmount,
    outputToken,
    mode: "noSwap",
    extraEnv: { label: usdcLabel },
  });
  outcomes.push(
    await waitForOpenFill(openUsdc, {
      label: openUsdc.label,
      originChainId: origin,
      destinationChainId: destination,
      inputAssetAddress: usdcAddress(origin),
      outputAssetAddress: outputToken,
      inputAmountGross: amount,
      outputAmount: quotedUsdc.outputAmount,
      quoteResponse: quotedUsdc.quoteResponse,
      openIntentAmounts: quotedUsdc.openIntentAmounts,
      originEscrowUsdcRaw: amount,
    }),
  );

  printPairSummaryTable(params.scenarioName, outcomes);
  const failed = outcomes.filter((outcome) => !pairSucceeded(outcome));
  if (failed.length > 0) {
    failScenario(`${failed.length} of ${outcomes.length} intent(s) failed (see table above)`);
  }
  passScenario(
    `${params.scenarioName}: ETH/USDC-ERC20 (${originName}) -> ${params.outputAssetLabel} (${destination}) both filled`,
  );
}
