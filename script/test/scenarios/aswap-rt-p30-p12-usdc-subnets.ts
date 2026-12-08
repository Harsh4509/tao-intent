/**
 * P30/P12 — USDC (Subtensor EVM) ↔ Subnets (alpha) roundtrip via TaoAlphaSwap on Subtensor testnet (945).
 *
 * P30: USDC (Subtensor EVM) -> Subnets   — swapErc20ForAlpha
 * P12: Subnets -> USDC (Subtensor EVM)   — swapAlphaForErc20
 *
 * Requires:
 *   - PRIVATE_KEY, SUBTENSOR_EVM_TESTNET_RPC_URL, QUOTER_API_BASE_URL
 *   - chains.json taoAlphaSwap on Subtensor (945 / 964 per INTENT_ENV)
 *   - OPEN_INTENT_ALPHA_NETUID, OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY
 *
 * Flow:
 *   1. Quote USDC -> alpha via quoter; swapErc20ForAlpha (P30)
 *   2. Quote alpha -> USDC via quoter; swapAlphaForErc20 (P12)
 *   3. Assert USDC loss is <= 5% of the swap input amount
 */
import { ethers } from "ethers";
import { subtensorChainId } from "../lib/intent-env.js";
import { requireBroadcastEnv } from "../lib/env.js";
import { usdcAddress } from "../lib/chains.js";
import {
  quoteTaoAlphaSwapStake,
  quoteTaoAlphaSwapUnstake,
} from "../lib/quote.js";
import { getAlphaStake, ensureStakeAllowance } from "../lib/stake-onchain.js";
import { failScenario, passScenario } from "../lib/report.js";
import {
  ERC20_ABI,
  MAX_FEE_BPS,
  getAlphaSwapContext,
  maxRoundtripLoss,
  minAfterSlippage,
  parseAlphaReceivedFromReceipt,
} from "../lib/aswap.js";


const USDC_IN = 5_000_000n; // 5 USDC (6 decimals)

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const {
    wallet,
    alphaSwap,
    alphaSwapAddr,
    netuid,
    hotkey,
    coldkey,
    poolFee,
    deadline,
  } = await getAlphaSwapContext({ requireAlpha: true });

  const usdc = new ethers.Contract(usdcAddress(subtensorChainId()), ERC20_ABI, wallet);

  const stakeQuote = await quoteTaoAlphaSwapStake({
    usdcAmount: USDC_IN.toString(),
    netuid,
    delegatorHotkey: hotkey,
  });
  const minAlphaOut = minAfterSlippage(stakeQuote.subtensorData.amount);

  console.log("aswap-rt-p30-p12 stake quote:", {
    usdcIn: USDC_IN.toString(),
    quotedWtaoWei: stakeQuote.wtaoOutWei,
    quotedAlpha: stakeQuote.subtensorData.amount.toString(),
    minAlphaOut: minAlphaOut.toString(),
    quotedNativeTao: stakeQuote.outputAmount,
    recipientColdkey: coldkey,
  });

  const usdcBefore = await usdc.balanceOf(wallet.address);
  if (usdcBefore < USDC_IN) {
    failScenario(
      `aswap-rt-p30-p12: wallet needs at least ${USDC_IN} USDC on Subtensor (have ${usdcBefore})`,
    );
  }

  const stakeBefore = await getAlphaStake({ hotkey, coldkey, netuid });

  const allowance: bigint = await usdc.allowance(wallet.address, alphaSwapAddr);
  if (allowance < USDC_IN) {
    const approveTx = await usdc.approve(alphaSwapAddr, USDC_IN);
    await approveTx.wait();
  }

  console.log("aswap-rt-p30-p12 (P30): swapErc20ForAlpha USDC -> alpha");
  const stakeTx = await alphaSwap.swapErc20ForAlpha(
    usdcAddress(subtensorChainId()),
    USDC_IN,
    netuid,
    coldkey,
    minAlphaOut,
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const stakeReceipt = await stakeTx.wait();
  if (!stakeReceipt || stakeReceipt.status !== 1) {
    failScenario("aswap-rt-p30-p12: swapErc20ForAlpha (P30) reverted");
  }

  let alphaReceived = parseAlphaReceivedFromReceipt(alphaSwap, stakeReceipt);
  if (!alphaReceived || alphaReceived === 0n) {
    const stakeAfter = await getAlphaStake({ hotkey, coldkey, netuid });
    alphaReceived = stakeAfter - stakeBefore;
  }
  if (!alphaReceived || alphaReceived === 0n) {
    failScenario(
      "aswap-rt-p30-p12: could not determine alpha received after swapErc20ForAlpha",
    );
  }

  const unstakeQuote = await quoteTaoAlphaSwapUnstake({
    alphaAmount: alphaReceived.toString(),
    netuid,
    delegatorHotkey: hotkey,
  });
  const quotedTaoWei = minAfterSlippage(BigInt(unstakeQuote.quotedTaoWei));
  const minUsdcOut = minAfterSlippage(BigInt(unstakeQuote.usdcOut));

  console.log("aswap-rt-p30-p12 unstake quote:", {
    alphaIn: alphaReceived.toString(),
    quotedTaoWei: quotedTaoWei.toString(),
    quotedUsdcOut: unstakeQuote.usdcOut,
    minUsdcOut: minUsdcOut.toString(),
    poolFee: unstakeQuote.poolFee,
  });
  console.log(
    `aswap-rt-p30-p12 (P12): swapAlphaForErc20 ${alphaReceived} alpha -> USDC`,
  );

  await ensureStakeAllowance({
    wallet,
    spender: alphaSwapAddr,
    netuid,
    alphaAmount: alphaReceived,
  });

  const unstakeTx = await alphaSwap.swapAlphaForErc20(
    netuid,
    hotkey,
    alphaReceived,
    usdcAddress(subtensorChainId()),
    quotedTaoWei,
    minUsdcOut,
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const unstakeReceipt = await unstakeTx.wait();
  if (!unstakeReceipt || unstakeReceipt.status !== 1) {
    failScenario("aswap-rt-p30-p12: swapAlphaForErc20 (P12) reverted");
  }

  const usdcAfter = await usdc.balanceOf(wallet.address);
  const usdcLoss = usdcBefore - usdcAfter;
  const maxUsdcLoss = maxRoundtripLoss(USDC_IN);
  console.log(
    `aswap-rt-p30-p12: USDC before=${usdcBefore} after=${usdcAfter} loss=${usdcLoss} maxLoss=${maxUsdcLoss}`,
  );

  if (usdcLoss > maxUsdcLoss) {
    failScenario(
      `aswap-rt-p30-p12: USDC roundtrip loss exceeds 5% of swap amount (before=${usdcBefore}, after=${usdcAfter}, loss=${usdcLoss}, maxLoss=${maxUsdcLoss})`,
    );
  }

  passScenario(
    "aswap-rt-p30-p12: USDC<->Subnets roundtrip succeeded with <=5% USDC loss",
  );
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
