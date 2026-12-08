/**
 * P36/P43 — Sepolia ETH / Sepolia USDC-ERC20 -> subtensorChainId() (substrate free balance) intents.
 *
 * P36: ETH (Sepolia) -> subtensorChainId() (substrate)         — nativeSwap, transfer_tao to mapped coldkey
 * P43: USDC-ERC20 (Sepolia) -> subtensorChainId() (substrate)  — noSwap, transfer_tao to mapped coldkey
 */
import { ethers } from "ethers";
import { requireBroadcastEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { NATIVE_TOKEN, DEFAULT_OPEN_AMOUNT } from "../lib/constants.js";

import { openIntent } from "../lib/open-intent.js";
import { quoteTransferTaoOutput, quoteV3SwapInputWeiForOpen } from "../lib/quote.js";
import { usdcAddress, rpcUrlForChainId, defaultPoolFee } from "../lib/chains.js";
import { getMappedColdkey } from "../lib/stake-onchain.js";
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
  const coldkey = await getMappedColdkey(new ethers.Wallet(process.env.PRIVATE_KEY!).address);

  const outcomes: PairOutcome[] = [];

  const amountP36 = DEFAULT_OPEN_AMOUNT.toString();
  const amountP43 = DEFAULT_OPEN_AMOUNT.toString();

  // P36: ETH (Sepolia, nativeSwap) -> subtensorChainId() (substrate transfer_tao)
  const quote36 = await quoteTransferTaoOutput({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amountP36,
    recipientColdkey: coldkey,
    inputAssetAddress: usdcAddress(ethChainId()),
  });
  const subtensorEnv36 = subtensorEnvFromData(quote36.subtensorData);
  const swapInputAmount36 = quoteV3SwapInputWeiForOpen({
    chainId: ethChainId(),
    rpcUrl: rpcUrlForChainId(ethChainId()),
    amountOutUsdc: amountP36,
    poolFee: defaultPoolFee(ethChainId()),
  });
  const open36 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amountP36,
    outputAmount: quote36.outputAmount,
    outputToken: NATIVE_TOKEN,
    swapInputAmount: swapInputAmount36,
    poolFee: String(defaultPoolFee(ethChainId())),
    mode: "nativeSwap",
    extraEnv: { label: "P36: ETH(Sepolia)->subtensorChainId()(substrate)", ...subtensorEnv36 },
  });
  outcomes.push(
    await waitForOpenFill(
      open36,
      ({
        label: open36.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: NATIVE_TOKEN,
        inputAmountGross: amountP36,
        outputAmount: quote36.outputAmount,
        originEscrowUsdcRaw: amountP36,
      }),
    ),
  );

  // P43: USDC-ERC20 (Sepolia, noSwap) -> subtensorChainId() (substrate transfer_tao)
  const quote43 = await quoteTransferTaoOutput({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amountP43,
    recipientColdkey: coldkey,
    inputAssetAddress: usdcAddress(ethChainId()),
  });
  const open43 = await openIntent({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: amountP43,
    outputAmount: quote43.outputAmount,
    outputToken: NATIVE_TOKEN,
    mode: "noSwap",
    extraEnv: {
      label: "P43: USDC-ERC20(Sepolia)->subtensorChainId()(substrate)",
      ...subtensorEnvFromData(quote43.subtensorData),
    },
  });
  outcomes.push(
    await waitForOpenFill(
      open43,
      ({
        label: open43.label,
        originChainId: ethChainId(),
        destinationChainId: subtensorChainId(),
        inputAssetAddress: usdcAddress(ethChainId()),
        outputAssetAddress: NATIVE_TOKEN,
        inputAmountGross: amountP43,
        outputAmount: quote43.outputAmount,
        originEscrowUsdcRaw: amountP43,
      }),
    ),
  );

  printPairSummaryTable("intent-p36-p43-tao-substrate-in", outcomes);

  const failed = outcomes.filter((o) => !pairSucceeded(o));
  if (failed.length > 0) {
    failScenario(`${failed.length} of ${outcomes.length} intent(s) failed (see table above)`);
  }
  passScenario("P36/P43: ETH/USDC-ERC20 (Sepolia) -> subtensorChainId() (substrate) both filled");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
