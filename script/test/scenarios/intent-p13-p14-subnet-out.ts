/**
 * P13/P14 — Subnets (alpha stake) -> Sepolia ETH / Sepolia USDC-ERC20 intents.
 *
 * P13: Subnets -> ETH (Sepolia)         — stakeInput, outputToken=NATIVE_TOKEN
 * P14: Subnets -> USDC-ERC20 (Sepolia)  — stakeInput, outputToken=USDC (Sepolia)
 *
 * The wallet's alpha stake balance is split in two so each leg unstakes a distinct amount.
 */
import { requireBroadcastEnv, requireStakeEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { NATIVE_TOKEN, MAX_UNSTAKE_ALPHA_TOTAL } from "../lib/constants.js";
import {
  MIN_ALPHA_FOR_UNSTAKE_INTENT,
  alphaSplitMeetsUnstakeMin,
  ensureAlphaStake,
} from "../lib/aswap.js";
import { openIntent } from "../lib/open-intent.js";
import { quoteUnstakeInput } from "../lib/quote.js";
import { usdcAddress } from "../lib/chains.js";
import { subtensorEnvFromData } from "../lib/subtensor-data.js";
import { encodeSubnetAsset } from "../../js/quoter-api.js";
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

  const hotkey = process.env.OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY!;
  const netuid = Number(process.env.OPEN_INTENT_ALPHA_NETUID!);

  const stakeBalance = await ensureAlphaStake(MIN_ALPHA_FOR_UNSTAKE_INTENT * 2n);
  console.log(
    `Subnet ${netuid} alpha stake (hotkey/mapped-coldkey): ${stakeBalance.toString()} raw (~${Number(stakeBalance) / 1e9} alpha)`,
  );

  const stakeToUse =
    stakeBalance > MAX_UNSTAKE_ALPHA_TOTAL
      ? MAX_UNSTAKE_ALPHA_TOTAL
      : stakeBalance;
  const half = stakeToUse / 2n;
  const remaining = stakeToUse - half;
  if (!alphaSplitMeetsUnstakeMin(half, remaining)) {
    failScenario(
      "intent-p13-p14: alpha stake too small to split across two opens (capped unstake)",
    );
  }
  if (stakeBalance > stakeToUse) {
    console.log(
      `Capping unstake total to ${stakeToUse.toString()} raw (~${Number(stakeToUse) / 1e9} alpha) of ${stakeBalance.toString()} staked`,
    );
  }

  const outcomes: PairOutcome[] = [];

  const quote13 = await quoteUnstakeInput({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    alphaAmount: half.toString(),
    netuid,
    delegatorHotkey: hotkey,
    outputAssetAddress: NATIVE_TOKEN,
    label: "P13: Subnets → ETH",
  });
  const open13 = await openIntent({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    amount: quote13.amount,
    outputAmount: quote13.outputAmount,
    outputToken: NATIVE_TOKEN,
    swapInputAmount: quote13.swapInputAmount,
    poolFee: quote13.poolFee,
    mode: "stakeInput",
    extraEnv: {
      label: `P13: Subnets(${quote13.subtensorData.amount.toString()} alpha)->ETH(Sepolia)`,
      ...subtensorEnvFromData(quote13.subtensorData),
    },
  });
  const subnetInputAsset = encodeSubnetAsset(
    subtensorChainId(),
    netuid,
    hotkey,
  );
  outcomes.push(
    await waitForOpenFill(
      open13,
      ({
        label: open13.label,
        originChainId: subtensorChainId(),
        destinationChainId: ethChainId(),
        inputAssetAddress: subnetInputAsset,
        outputAssetAddress: NATIVE_TOKEN,
        inputAmountGross: half.toString(),
        outputAmount: quote13.outputAmount,
        originEscrowUsdcRaw: quote13.amount,
        openIntentAmounts: quote13,
      }),
    ),
  );

  const quote14 = await quoteUnstakeInput({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    alphaAmount: remaining.toString(),
    netuid,
    delegatorHotkey: hotkey,
    outputAssetAddress: usdcAddress(ethChainId()),
    label: "P14: Subnets → USDC",
  });
  const open14 = await openIntent({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    amount: quote14.amount,
    outputAmount: quote14.outputAmount,
    outputToken: usdcAddress(ethChainId()),
    swapInputAmount: quote14.swapInputAmount,
    poolFee: quote14.poolFee,
    mode: "stakeInput",
    extraEnv: {
      label: `P14: Subnets(${quote14.subtensorData.amount.toString()} alpha)->USDC-ERC20(Sepolia)`,
      ...subtensorEnvFromData(quote14.subtensorData),
    },
  });
  outcomes.push(
    await waitForOpenFill(
      open14,
      ({
        label: open14.label,
        originChainId: subtensorChainId(),
        destinationChainId: ethChainId(),
        inputAssetAddress: subnetInputAsset,
        outputAssetAddress: usdcAddress(ethChainId()),
        inputAmountGross: remaining.toString(),
        outputAmount: quote14.outputAmount,
        originEscrowUsdcRaw: quote14.amount,
        openIntentAmounts: quote14,
      }),
    ),
  );

  printPairSummaryTable("intent-p13-p14-subnet-out", outcomes);

  const failed = outcomes.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(
      `${failed.length} of ${outcomes.length} intent(s) failed (see table above)`,
    );
  }
  passScenario("P13/P14: Subnets -> ETH/USDC-ERC20 (Sepolia) both filled");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
