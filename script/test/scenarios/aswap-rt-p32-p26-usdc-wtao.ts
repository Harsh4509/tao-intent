/**
 * P32/P26 — USDC (Subtensor EVM) ↔ wTAO roundtrip via TaoAlphaSwap.swapErc20ForErc20.
 *
 * P32: USDC (Subtensor EVM) -> wTAO   — swapErc20ForErc20(tokenOut=wTAO)
 * P26: wTAO -> USDC (Subtensor EVM)   — swapErc20ForErc20(tokenIn=wTAO)
 *
 * Requires:
 *   - PRIVATE_KEY, SUBTENSOR_EVM_TESTNET_RPC_URL
 *   - chains.json taoAlphaSwap on Subtensor (945 / 964 per INTENT_ENV)
 *
 * Flow:
 *   1. V3 quote USDC -> wTAO; swapErc20ForErc20 USDC -> wTAO (P32)
 *   2. V3 quote wTAO -> USDC; swapErc20ForErc20 wTAO -> USDC (P26)
 *   3. Assert USDC loss is <= 5% of the swap input amount
 */
import { ethers } from "ethers";
import { subtensorChainId } from "../lib/intent-env.js";
import { requireBroadcastEnv } from "../lib/env.js";
import { usdcAddress, wethAddress, rpcUrlForChainId } from "../lib/chains.js";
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


const USDC_IN = 5_000_000n; // 5 USDC (6 decimals)

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const { wallet, alphaSwap, alphaSwapAddr, poolFee, deadline } = await getAlphaSwapContext();
  const rpc = rpcUrlForChainId(subtensorChainId());

  const usdc = new ethers.Contract(usdcAddress(subtensorChainId()), ERC20_ABI, wallet);
  const wtao = new ethers.Contract(wethAddress(subtensorChainId()), ERC20_ABI, wallet);

  const usdcBefore: bigint = await usdc.balanceOf(wallet.address);
  if (usdcBefore < USDC_IN) {
    failScenario(
      `aswap-rt-p32-p26: wallet needs at least ${USDC_IN} USDC on Subtensor (have ${usdcBefore})`,
    );
  }

  const wtaoQuoteWei = BigInt(
    quoteV3SwapUsdcToWtao({ chainId: subtensorChainId(), rpcUrl: rpc, amountInUsdc: USDC_IN.toString() }),
  );
  const minWtaoOut = minAfterSlippage(wtaoQuoteWei);

  console.log("aswap-rt-p32-p26 (P32) quote:", {
    usdcIn: USDC_IN.toString(),
    quotedWtaoOutWei: wtaoQuoteWei.toString(),
    minWtaoOut: minWtaoOut.toString(),
  });

  const usdcAllowance: bigint = await usdc.allowance(wallet.address, alphaSwapAddr);
  if (usdcAllowance < USDC_IN) {
    const approveTx = await usdc.approve(alphaSwapAddr, USDC_IN);
    await approveTx.wait();
  }

  console.log("aswap-rt-p32-p26 (P32): swapErc20ForErc20 USDC -> wTAO");
  const toWtaoTx = await alphaSwap.swapErc20ForErc20(
    usdcAddress(subtensorChainId()),
    wethAddress(subtensorChainId()),
    USDC_IN,
    minWtaoOut,
    ethers.ZeroHash,
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const toWtaoReceipt = await toWtaoTx.wait();
  if (!toWtaoReceipt || toWtaoReceipt.status !== 1) {
    failScenario("aswap-rt-p32-p26: swapErc20ForErc20 USDC->wTAO (P32) reverted");
  }

  const wtaoReceived = parseSwapOutputFromReceipt(alphaSwap, toWtaoReceipt);
  if (!wtaoReceived || wtaoReceived === 0n) {
    failScenario("aswap-rt-p32-p26: could not determine wTAO received from P32 swap");
  }

  const usdcQuote = BigInt(
    quoteV3SwapOutputUsdc({ chainId: subtensorChainId(), rpcUrl: rpc, amountInWei: wtaoReceived.toString() }),
  );
  const minUsdcOut = minAfterSlippage(usdcQuote);

  console.log("aswap-rt-p32-p26 (P26) quote:", {
    wtaoIn: wtaoReceived.toString(),
    quotedUsdcOut: usdcQuote.toString(),
    minUsdcOut: minUsdcOut.toString(),
  });

  const wtaoAllowance: bigint = await wtao.allowance(wallet.address, alphaSwapAddr);
  if (wtaoAllowance < wtaoReceived) {
    const approveTx = await wtao.approve(alphaSwapAddr, wtaoReceived);
    await approveTx.wait();
  }

  console.log("aswap-rt-p32-p26 (P26): swapErc20ForErc20 wTAO -> USDC");
  const toUsdcTx = await alphaSwap.swapErc20ForErc20(
    wethAddress(subtensorChainId()),
    usdcAddress(subtensorChainId()),
    wtaoReceived,
    minUsdcOut,
    ethers.ZeroHash,
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const toUsdcReceipt = await toUsdcTx.wait();
  if (!toUsdcReceipt || toUsdcReceipt.status !== 1) {
    failScenario("aswap-rt-p32-p26: swapErc20ForErc20 wTAO->USDC (P26) reverted");
  }

  const usdcAfter: bigint = await usdc.balanceOf(wallet.address);
  const usdcLoss = usdcBefore - usdcAfter;
  const maxUsdcLoss = maxRoundtripLoss(USDC_IN);
  console.log(
    `aswap-rt-p32-p26: USDC before=${usdcBefore} after=${usdcAfter} loss=${usdcLoss} maxLoss=${maxUsdcLoss}`,
  );

  if (usdcLoss > maxUsdcLoss) {
    failScenario(
      `aswap-rt-p32-p26: USDC roundtrip loss exceeds 5% of swap amount (before=${usdcBefore}, after=${usdcAfter}, loss=${usdcLoss}, maxLoss=${maxUsdcLoss})`,
    );
  }

  passScenario("aswap-rt-p32-p26: USDC<->wTAO roundtrip succeeded with <=5% USDC loss");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
