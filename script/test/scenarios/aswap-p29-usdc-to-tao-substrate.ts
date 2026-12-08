/**
 * P29 — USDC (Subtensor EVM) -> subtensorChainId() (substrate free balance) via TaoAlphaSwap.swapErc20ForErc20.
 *
 * One-way: swapErc20ForErc20(tokenIn=USDC, tokenOut=NATIVE_TOKEN, recipientColdkey=mapped coldkey)
 * routes the native subtensorChainId() proceeds to the caller's substrate free balance instead of their EVM address.
 *
 * Requires:
 *   - PRIVATE_KEY, SUBTENSOR_EVM_TESTNET_RPC_URL
 *   - chains.json taoAlphaSwap on Subtensor (945 / 964 per INTENT_ENV)
 */
import { ethers } from "ethers";
import { subtensorChainId } from "../lib/intent-env.js";
import { requireBroadcastEnv } from "../lib/env.js";
import { usdcAddress, rpcUrlForChainId } from "../lib/chains.js";
import { quoteV3SwapUsdcToWtao } from "../lib/quote.js";
import { failScenario, passScenario } from "../lib/report.js";
import {
  ERC20_ABI,
  MAX_FEE_BPS,
  getAlphaSwapContext,
  minAfterSlippage,
} from "../lib/aswap.js";
import { NATIVE_TOKEN } from "../lib/constants.js";


const USDC_IN = 5_000_000n; // 5 USDC (6 decimals)

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const { wallet, alphaSwap, alphaSwapAddr, coldkey, poolFee, deadline } =
    await getAlphaSwapContext();
  const rpc = rpcUrlForChainId(subtensorChainId());

  const usdc = new ethers.Contract(usdcAddress(subtensorChainId()), ERC20_ABI, wallet);

  const usdcBefore: bigint = await usdc.balanceOf(wallet.address);
  if (usdcBefore < USDC_IN) {
    failScenario(`aswap-p29: wallet needs at least ${USDC_IN} USDC on Subtensor (have ${usdcBefore})`);
  }

  const nativeQuoteWei = BigInt(
    quoteV3SwapUsdcToWtao({ chainId: subtensorChainId(), rpcUrl: rpc, amountInUsdc: USDC_IN.toString() }),
  );
  const minNativeOut = minAfterSlippage(nativeQuoteWei);

  console.log("aswap-p29 (P29) quote:", {
    usdcIn: USDC_IN.toString(),
    quotedNativeOutWei: nativeQuoteWei.toString(),
    minNativeOut: minNativeOut.toString(),
    recipientColdkey: coldkey,
  });

  const allowance: bigint = await usdc.allowance(wallet.address, alphaSwapAddr);
  if (allowance < USDC_IN) {
    const approveTx = await usdc.approve(alphaSwapAddr, USDC_IN);
    await approveTx.wait();
  }

  console.log("aswap-p29: swapErc20ForErc20 USDC -> subtensorChainId() (substrate)");
  const tx = await alphaSwap.swapErc20ForErc20(
    usdcAddress(subtensorChainId()),
    NATIVE_TOKEN,
    USDC_IN,
    minNativeOut,
    coldkey,
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const receipt = await tx.wait();
  if (!receipt || receipt.status !== 1) {
    failScenario("aswap-p29: swapErc20ForErc20 USDC->subtensorChainId() (substrate) reverted");
  }

  passScenario(`aswap-p29: USDC -> subtensorChainId() (substrate) succeeded, tx=${receipt.hash}`);
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
