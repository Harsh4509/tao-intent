/**
 * P22 — wTAO -> subtensorChainId() (substrate free balance) via TaoAlphaSwap.swapErc20ForErc20.
 *
 * One-way: swapErc20ForErc20(tokenIn=wTAO, tokenOut=NATIVE_TOKEN, recipientColdkey=mapped coldkey).
 * wTAO->native requires a non-zero coldkey (unwrap-to-EVM-native uses `i_WTAO.withdraw` directly).
 *
 * Requires:
 *   - PRIVATE_KEY, SUBTENSOR_EVM_TESTNET_RPC_URL
 *   - chains.json taoAlphaSwap on Subtensor (945 / 964 per INTENT_ENV)
 */
import { ethers } from "ethers";
import { subtensorChainId } from "../lib/intent-env.js";
import { requireBroadcastEnv } from "../lib/env.js";
import { wethAddress } from "../lib/chains.js";
import { failScenario, passScenario } from "../lib/report.js";
import { ERC20_ABI, MAX_FEE_BPS, getAlphaSwapContext, minAfterSlippage } from "../lib/aswap.js";
import { NATIVE_TOKEN } from "../lib/constants.js";


/** 0.2 wTAO (18 decimals). */
const WTAO_IN = 2n * 10n ** 17n;

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const { wallet, alphaSwap, alphaSwapAddr, coldkey, poolFee, deadline } =
    await getAlphaSwapContext();

  const wtao = new ethers.Contract(wethAddress(subtensorChainId()), ERC20_ABI, wallet);

  const wtaoBefore: bigint = await wtao.balanceOf(wallet.address);
  if (wtaoBefore < WTAO_IN) {
    failScenario(`aswap-p22: wallet needs at least ${WTAO_IN} wTAO on Subtensor (have ${wtaoBefore})`);
  }

  // wTAO -> native is a direct unwrap (no DEX leg), so the minimum is just the input net of fee.
  const minNativeOut = minAfterSlippage(WTAO_IN);

  console.log("aswap-p22 (P22):", { wtaoIn: WTAO_IN.toString(), minNativeOut: minNativeOut.toString(), recipientColdkey: coldkey });

  const allowance: bigint = await wtao.allowance(wallet.address, alphaSwapAddr);
  if (allowance < WTAO_IN) {
    const approveTx = await wtao.approve(alphaSwapAddr, WTAO_IN);
    await approveTx.wait();
  }

  console.log("aswap-p22: swapErc20ForErc20 wTAO -> subtensorChainId() (substrate)");
  const tx = await alphaSwap.swapErc20ForErc20(
    wethAddress(subtensorChainId()),
    NATIVE_TOKEN,
    WTAO_IN,
    minNativeOut,
    coldkey,
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const receipt = await tx.wait();
  if (!receipt || receipt.status !== 1) {
    failScenario("aswap-p22: swapErc20ForErc20 wTAO->subtensorChainId() (substrate) reverted");
  }

  passScenario(`aswap-p22: wTAO -> subtensorChainId() (substrate) succeeded, tx=${receipt.hash}`);
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
