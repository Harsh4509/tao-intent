/**
 * P23/P11 — wTAO ↔ Subnets (alpha) roundtrip via TaoAlphaSwap on Subtensor testnet (945).
 *
 * P23: wTAO -> Subnets   — swapErc20ForAlpha(tokenIn=wTAO)
 * P11: Subnets -> wTAO   — swapAlphaForErc20(tokenOut=wTAO)
 *
 * Same-chain wTAO<->alpha legs have no cross-chain HTTP quote, so `minAlphaOut`/`quotedTaoWei`
 * are left at their permissive floors (0 / 1 wei) — the roundtrip recovery check below is the
 * real correctness assertion.
 *
 * Requires:
 *   - PRIVATE_KEY, SUBTENSOR_EVM_TESTNET_RPC_URL
 *   - chains.json taoAlphaSwap on Subtensor (945 / 964 per INTENT_ENV)
 *   - OPEN_INTENT_ALPHA_NETUID, OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY
 */
import { ethers } from "ethers";
import { subtensorChainId } from "../lib/intent-env.js";
import { requireBroadcastEnv } from "../lib/env.js";
import { wethAddress } from "../lib/chains.js";
import { getAlphaStake, ensureStakeAllowance } from "../lib/stake-onchain.js";
import { failScenario, passScenario } from "../lib/report.js";
import {
  ERC20_ABI,
  MAX_FEE_BPS,
  getAlphaSwapContext,
  maxRoundtripLoss,
  parseAlphaReceivedFromReceipt,
} from "../lib/aswap.js";


/** 0.2 wTAO (18 decimals). */
const WTAO_IN = (2n * 10n ** 17n);

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const { wallet, alphaSwap, alphaSwapAddr, netuid, hotkey, coldkey, poolFee, deadline } =
    await getAlphaSwapContext({ requireAlpha: true });

  const wtao = new ethers.Contract(wethAddress(subtensorChainId()), ERC20_ABI, wallet);

  const wtaoBefore: bigint = await wtao.balanceOf(wallet.address);
  if (wtaoBefore < WTAO_IN) {
    failScenario(
      `aswap-rt-p23-p11: wallet needs at least ${WTAO_IN} wTAO on Subtensor (have ${wtaoBefore})`,
    );
  }

  const stakeBefore = await getAlphaStake({ hotkey, coldkey, netuid });

  const allowance: bigint = await wtao.allowance(wallet.address, alphaSwapAddr);
  if (allowance < WTAO_IN) {
    const approveTx = await wtao.approve(alphaSwapAddr, WTAO_IN);
    await approveTx.wait();
  }

  console.log(`aswap-rt-p23-p11 (P23): swapErc20ForAlpha ${WTAO_IN} wTAO -> alpha`);
  const stakeTx = await alphaSwap.swapErc20ForAlpha(
    wethAddress(subtensorChainId()),
    WTAO_IN,
    netuid,
    coldkey,
    0n, // minAlphaOut — no HTTP quote for same-chain wTAO->alpha
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const stakeReceipt = await stakeTx.wait();
  if (!stakeReceipt || stakeReceipt.status !== 1) {
    failScenario("aswap-rt-p23-p11: swapErc20ForAlpha (P23) reverted");
  }

  let alphaReceived = parseAlphaReceivedFromReceipt(alphaSwap, stakeReceipt);
  if (!alphaReceived || alphaReceived === 0n) {
    const stakeAfter = await getAlphaStake({ hotkey, coldkey, netuid });
    alphaReceived = stakeAfter - stakeBefore;
  }
  if (!alphaReceived || alphaReceived === 0n) {
    failScenario("aswap-rt-p23-p11: could not determine alpha received from P23 swap");
  }

  console.log(`aswap-rt-p23-p11 (P11): swapAlphaForErc20 ${alphaReceived} alpha -> wTAO`);
  await ensureStakeAllowance({ wallet, spender: alphaSwapAddr, netuid, alphaAmount: alphaReceived });

  const unstakeTx = await alphaSwap.swapAlphaForErc20(
    netuid,
    hotkey,
    alphaReceived,
    wethAddress(subtensorChainId()),
    1n, // quotedTaoWei — permissive floor, no HTTP quote for same-chain alpha->wTAO
    0n, // minTokenOut — recovery is asserted below via wTAO balance
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const unstakeReceipt = await unstakeTx.wait();
  if (!unstakeReceipt || unstakeReceipt.status !== 1) {
    failScenario("aswap-rt-p23-p11: swapAlphaForErc20 (P11) reverted");
  }

  const wtaoAfter: bigint = await wtao.balanceOf(wallet.address);
  const wtaoLoss = wtaoBefore - wtaoAfter;
  const maxWtaoLoss = maxRoundtripLoss(WTAO_IN);
  console.log(
    `aswap-rt-p23-p11: wTAO before=${wtaoBefore} after=${wtaoAfter} loss=${wtaoLoss} maxLoss=${maxWtaoLoss}`,
  );

  if (wtaoLoss > maxWtaoLoss) {
    failScenario(
      `aswap-rt-p23-p11: wTAO roundtrip loss exceeds 5% of swap amount (before=${wtaoBefore}, after=${wtaoAfter}, loss=${wtaoLoss}, maxLoss=${maxWtaoLoss})`,
    );
  }

  passScenario("aswap-rt-p23-p11: wTAO<->Subnets roundtrip succeeded with <=5% wTAO loss");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
