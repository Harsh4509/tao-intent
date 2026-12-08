/**
 * P37/P44 — Sepolia ETH / Sepolia USDC-ERC20 -> Subnets (alpha stake) intents.
 *
 * P37: ETH (Sepolia) -> Subnets         — nativeSwap, alpha stake output (was s6-native-in)
 * P44: USDC-ERC20 (Sepolia) -> Subnets  — noSwap, alpha stake output (was s6-usdc-in)
 */
import { requireBroadcastEnv, requireStakeEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { NATIVE_TOKEN, DEFAULT_OPEN_AMOUNT } from "../lib/constants.js";

import { openIntent } from "../lib/open-intent.js";
import { quoteStakeOutput, quoteV3SwapInputWeiForOpen } from "../lib/quote.js";
import {
  usdcAddress,
  rpcUrlForChainId,
  defaultPoolFee,
} from "../lib/chains.js";
import { subtensorEnvFromData } from "../lib/subtensor-data.js";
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
  requireStakeEnv();

  const netuid = Number(process.env.OPEN_INTENT_ALPHA_NETUID!);
  const hotkey = process.env.OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY!;
  const recipientColdkey = process.env.OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY!;

  const outcomes: PairOutcome[] = [];

  // P37: ETH (Sepolia, nativeSwap) -> Subnets (alpha stake)
  const amount37 = DEFAULT_OPEN_AMOUNT.toString();
  const quote37 = await quoteStakeOutput({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amount37,
    netuid,
    delegatorHotkey: hotkey,
    inputAssetAddress: usdcAddress(ethChainId()),
    recipientColdkey,
  });
  const swapInputAmount37 = quoteV3SwapInputWeiForOpen({
    chainId: ethChainId(),
    rpcUrl: rpcUrlForChainId(ethChainId()),
    amountOutUsdc: amount37,
    poolFee: defaultPoolFee(ethChainId()),
  });
  const open37 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amount37,
    outputAmount: quote37.outputAmount,
    outputToken: NATIVE_TOKEN,
    swapInputAmount: swapInputAmount37,
    poolFee: String(defaultPoolFee(ethChainId())),
    mode: "nativeSwap",
    extraEnv: {
      label: "P37: ETH(Sepolia)->Subnets",
      ...subtensorEnvFromData(quote37.subtensorData),
    },
  });
  outcomes.push(
    await waitForOpenFill(
      open37,
      ({
        label: open37.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: NATIVE_TOKEN,
        inputAmountGross: amount37,
        outputAmount: quote37.outputAmount,
        originEscrowUsdcRaw: amount37,
      }),
    ),
  );

  // P44: USDC-ERC20 (Sepolia, noSwap) -> Subnets (alpha stake)
  const amount44 = DEFAULT_OPEN_AMOUNT.toString();
  const quote44 = await quoteStakeOutput({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amount44,
    netuid,
    delegatorHotkey: hotkey,
    inputAssetAddress: usdcAddress(ethChainId()),
    recipientColdkey,
  });
  const open44 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amount44,
    outputAmount: quote44.outputAmount,
    outputToken: NATIVE_TOKEN,
    mode: "noSwap",
    extraEnv: {
      label: "P44: USDC-ERC20(Sepolia)->Subnets",
      ...subtensorEnvFromData(quote44.subtensorData),
    },
  });
  outcomes.push(
    await waitForOpenFill(
      open44,
      ({
        label: open44.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: NATIVE_TOKEN,
        inputAmountGross: amount44,
        outputAmount: quote44.outputAmount,
        originEscrowUsdcRaw: amount44,
      }),
    ),
  );

  printPairSummaryTable("intent-p37-p44-subnet-in", outcomes);

  const failed = outcomes.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(
      `${failed.length} of ${outcomes.length} intent(s) failed (see table above)`,
    );
  }
  passScenario("P37/P44: ETH/USDC-ERC20 (Sepolia) -> Subnets both filled");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
