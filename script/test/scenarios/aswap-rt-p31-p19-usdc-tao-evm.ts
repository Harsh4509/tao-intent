/**
 * P31/P19 — USDC (Subtensor EVM) ↔ native subtensorChainId() (EVM) roundtrip via TaoAlphaSwap.swapErc20ForErc20.
 *
 * P31: USDC (Subtensor EVM) -> subtensorChainId() (EVM)   — swapErc20ForErc20(tokenOut=NATIVE_TOKEN, coldkey=0)
 * P19: subtensorChainId() (EVM) -> USDC (Subtensor EVM)   — swapErc20ForErc20(tokenIn=NATIVE_TOKEN, msg.value)
 *
 * Requires:
 *   - PRIVATE_KEY, SUBTENSOR_EVM_TESTNET_RPC_URL
 *   - chains.json taoAlphaSwap on Subtensor (945 / 964 per INTENT_ENV)
 *
 * Flow:
 *   1. V3 quote USDC -> wTAO (proxy for native, 1:1 wrap); swapErc20ForErc20 to native subtensorChainId() (P31)
 *   2. V3 quote native -> USDC; swapErc20ForErc20 native subtensorChainId() -> USDC (P19)
 *   3. Assert USDC loss is <= 5% of the swap input amount
 */
import { ethers } from "ethers";
import { subtensorChainId } from "../lib/intent-env.js";
import { requireBroadcastEnv } from "../lib/env.js";
import { usdcAddress, rpcUrlForChainId } from "../lib/chains.js";
import { quoteV3SwapUsdcToWtao, quoteV3SwapOutputUsdc } from "../lib/quote.js";
import { failScenario, passScenario } from "../lib/report.js";
import {
  ERC20_ABI,
  MAX_FEE_BPS,
  getAlphaSwapContext,
  maxRoundtripLoss,
  minAfterSlippage,
  parseSwapOutputFromReceipt,
} from "../lib/aswap.js";
import { NATIVE_TOKEN } from "../lib/constants.js";


const USDC_IN = 5_000_000n; // 5 USDC (6 decimals)

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const { wallet, alphaSwap, alphaSwapAddr, poolFee, deadline } = await getAlphaSwapContext();
  const rpc = rpcUrlForChainId(subtensorChainId());

  const usdc = new ethers.Contract(usdcAddress(subtensorChainId()), ERC20_ABI, wallet);

  const usdcBefore: bigint = await usdc.balanceOf(wallet.address);
  if (usdcBefore < USDC_IN) {
    failScenario(
      `aswap-rt-p31-p19: wallet needs at least ${USDC_IN} USDC on Subtensor (have ${usdcBefore})`,
    );
  }

  const nativeQuoteWei = BigInt(
    quoteV3SwapUsdcToWtao({ chainId: subtensorChainId(), rpcUrl: rpc, amountInUsdc: USDC_IN.toString() }),
  );
  const minNativeOut = minAfterSlippage(nativeQuoteWei);

  console.log("aswap-rt-p31-p19 (P31) quote:", {
    usdcIn: USDC_IN.toString(),
    quotedNativeOutWei: nativeQuoteWei.toString(),
    minNativeOut: minNativeOut.toString(),
  });

  const allowance: bigint = await usdc.allowance(wallet.address, alphaSwapAddr);
  if (allowance < USDC_IN) {
    const approveTx = await usdc.approve(alphaSwapAddr, USDC_IN);
    await approveTx.wait();
  }

  console.log("aswap-rt-p31-p19 (P31): swapErc20ForErc20 USDC -> native subtensorChainId()");
  const toNativeTx = await alphaSwap.swapErc20ForErc20(
    usdcAddress(subtensorChainId()),
    NATIVE_TOKEN,
    USDC_IN,
    minNativeOut,
    ethers.ZeroHash,
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const toNativeReceipt = await toNativeTx.wait();
  if (!toNativeReceipt || toNativeReceipt.status !== 1) {
    failScenario("aswap-rt-p31-p19: swapErc20ForErc20 USDC->native (P31) reverted");
  }

  const nativeReceived = parseSwapOutputFromReceipt(alphaSwap, toNativeReceipt);
  if (!nativeReceived || nativeReceived === 0n) {
    failScenario("aswap-rt-p31-p19: could not determine native subtensorChainId() received from P31 swap");
  }

  const usdcQuote = BigInt(
    quoteV3SwapOutputUsdc({ chainId: subtensorChainId(), rpcUrl: rpc, amountInWei: nativeReceived.toString() }),
  );
  const minUsdcOut = minAfterSlippage(usdcQuote);

  console.log("aswap-rt-p31-p19 (P19) quote:", {
    nativeIn: nativeReceived.toString(),
    quotedUsdcOut: usdcQuote.toString(),
    minUsdcOut: minUsdcOut.toString(),
  });

  console.log("aswap-rt-p31-p19 (P19): swapErc20ForErc20 native subtensorChainId() -> USDC");
  const toUsdcTx = await alphaSwap.swapErc20ForErc20(
    NATIVE_TOKEN,
    usdcAddress(subtensorChainId()),
    nativeReceived,
    minUsdcOut,
    ethers.ZeroHash,
    poolFee,
    deadline,
    MAX_FEE_BPS,
    { value: nativeReceived },
  );
  const toUsdcReceipt = await toUsdcTx.wait();
  if (!toUsdcReceipt || toUsdcReceipt.status !== 1) {
    failScenario("aswap-rt-p31-p19: swapErc20ForErc20 native->USDC (P19) reverted");
  }

  const usdcAfter: bigint = await usdc.balanceOf(wallet.address);
  const usdcLoss = usdcBefore - usdcAfter;
  const maxUsdcLoss = maxRoundtripLoss(USDC_IN);
  console.log(
    `aswap-rt-p31-p19: USDC before=${usdcBefore} after=${usdcAfter} loss=${usdcLoss} maxLoss=${maxUsdcLoss}`,
  );

  if (usdcLoss > maxUsdcLoss) {
    failScenario(
      `aswap-rt-p31-p19: USDC roundtrip loss exceeds 5% of swap amount (before=${usdcBefore}, after=${usdcAfter}, loss=${usdcLoss}, maxLoss=${maxUsdcLoss})`,
    );
  }

  passScenario("aswap-rt-p31-p19: USDC<->native subtensorChainId() (EVM) roundtrip succeeded with <=5% USDC loss");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
