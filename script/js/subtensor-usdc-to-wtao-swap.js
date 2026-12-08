#!/usr/bin/env node
/**
 * Swap USDC.e -> wTAO on Subtensor (964) via SwapRouter02.exactInputSingle.
 *
 * Usage (from repo root):
 *   INTENT_ENV=mainnet node script/js/subtensor-usdc-to-wtao-swap.js
 *
 * Env:
 *   SWAP_USDC_RAW     — USDC input per swap (6 dp), default 30000000 (30 USDC)
 *   SWAP_COUNT        — number of sequential swaps, default 1
 *   SWAP_SLIPPAGE_BPS — min-out slippage vs quoter, default 1500 (15%; thin pool)
 *   SWAP_SLEEP_MS       — delay between swaps when SWAP_COUNT>1, default 15000
 *   SWAP_DRY_RUN        — 1 quotes and logs without sending txs
 *   SWAP_MIN_OUT_ZERO   — 1 floors minOut at 50% of quote (last resort; quoter/router mismatch)
 */
import { ethers } from "ethers";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { loadChainsConfig } from "./utils/chain-config.js";
import { minWtaoOut, requireMainnetIntentEnv } from "./utils/mainnet-swap.js";

const CHAIN_ID = 964n;

const ERC20_ABI = [
  "function balanceOf(address) view returns (uint256)",
  "function approve(address,uint256) returns (bool)",
  "function allowance(address,address) view returns (uint256)",
];
const QUOTER_ABI = [
  "function quoteExactInputSingle((address,address,uint256,uint24,uint160)) external returns (uint256,uint160,uint32,uint256)",
];
const ROUTER_ABI = [
  "function exactInputSingle((address,address,uint24,address,uint256,uint256,uint160)) external payable returns (uint256)",
];

function loadDotEnv(repoRoot) {
  const envPath = path.join(repoRoot, ".env");
  if (!fs.existsSync(envPath)) return;
  for (const line of fs.readFileSync(envPath, "utf8").split("\n")) {
    let trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    const eq = trimmed.indexOf("=");
    if (eq <= 0) continue;
    const key = trimmed.slice(0, eq).trim();
    let value = trimmed.slice(eq + 1).trim();
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    if (process.env[key] === undefined) process.env[key] = value;
  }
}

async function main() {
  const repoRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
  loadDotEnv(repoRoot);
  requireMainnetIntentEnv(process.env.INTENT_ENV);

  const pk = process.env.INTENTS_PRIVATE_KEY_MAINNET?.trim();
  const rpc = process.env.SUBTENSOR_EVM_RPC_URL;
  if (!pk || !rpc) {
    throw new Error("INTENTS_PRIVATE_KEY_MAINNET and SUBTENSOR_EVM_RPC_URL required");
  }

  const usdcPerSwap = BigInt(process.env.SWAP_USDC_RAW ?? "30000000");
  const swapCount = Number(process.env.SWAP_COUNT ?? "1");
  const slippageBps = Number(process.env.SWAP_SLIPPAGE_BPS ?? "1500");
  const dryRun = process.env.SWAP_DRY_RUN === "1";
  const sleepMs = Number(process.env.SWAP_SLEEP_MS ?? "15000");

  if (!Number.isFinite(swapCount) || swapCount < 1) throw new Error("SWAP_COUNT must be >= 1");

  const chains = loadChainsConfig();
  const cfg = chains[String(CHAIN_ID)];
  if (!cfg) throw new Error("Missing chains.json entry for 964");

  const uni = cfg.uniswapV3;
  const provider = new ethers.JsonRpcProvider(rpc);
  const wallet = new ethers.Wallet(pk, provider);
  const usdc = new ethers.Contract(cfg.usdcAddress, ERC20_ABI, wallet);
  const wtao = new ethers.Contract(cfg.wETH, ERC20_ABI, wallet);
  const quoter = new ethers.Contract(uni.quoterV2, QUOTER_ABI, provider);
  const router = new ethers.Contract(uni.swapRouter, ROUTER_ABI, wallet);

  const usdcBefore = await usdc.balanceOf(wallet.address);
  const wtaoBefore = await wtao.balanceOf(wallet.address);
  const nativeBefore = await provider.getBalance(wallet.address);

  console.log("=== Subtensor USDC.e -> wTAO swap ===");
  console.log("wallet", wallet.address);
  console.log("dryRun", dryRun);
  console.log("usdcPerSwap", usdcPerSwap.toString());
  console.log("swapCount", swapCount);
  console.log("slippageBps", slippageBps);
  console.log("usdcBefore", usdcBefore.toString());
  console.log("wtaoBefore", wtaoBefore.toString());
  console.log("nativeBefore", nativeBefore.toString());

  const totalUsdcNeeded = usdcPerSwap * BigInt(swapCount);
  if (!dryRun && usdcBefore < totalUsdcNeeded) {
    throw new Error(`insufficient USDC.e: need ${totalUsdcNeeded}, have ${usdcBefore}`);
  }

  const txHashes = [];

  for (let i = 0; i < swapCount; i++) {
    const quoteResult = await quoter.quoteExactInputSingle.staticCall([
      cfg.usdcAddress,
      cfg.wETH,
      usdcPerSwap,
      uni.defaultFee,
      0,
    ]);
    const quotedWtaoOut = quoteResult[0];
    const minOut = minWtaoOut(
      quotedWtaoOut,
      slippageBps,
      process.env.SWAP_MIN_OUT_ZERO === "1",
    );
    const impliedPrice = Number(usdcPerSwap) / 1e6 / (Number(quotedWtaoOut) / 1e18);

    console.log(`--- swap ${i + 1}/${swapCount} ---`);
    console.log("quotedWtaoOut", quotedWtaoOut.toString());
    console.log("minWtaoOut", minOut.toString());
    console.log("impliedUsdcPerTao", impliedPrice.toFixed(2));

    if (dryRun) continue;

    const allowance = await usdc.allowance(wallet.address, uni.swapRouter);
    if (allowance < usdcPerSwap) {
      await (await usdc.approve(uni.swapRouter, ethers.MaxUint256)).wait();
    }

    const swapTx = await router.exactInputSingle([
      cfg.usdcAddress,
      cfg.wETH,
      uni.defaultFee,
      wallet.address,
      usdcPerSwap,
      minOut,
      0,
    ]);
    const rc = await swapTx.wait();
    if (rc.status === 0) {
      throw new Error(`swap ${i + 1} reverted on-chain (tx ${rc.hash})`);
    }
    txHashes.push(rc.hash);
    console.log("swapTx", rc.hash);

    if (i + 1 < swapCount && sleepMs > 0) {
      await new Promise((r) => setTimeout(r, sleepMs));
    }
  }

  const usdcAfter = await usdc.balanceOf(wallet.address);
  const wtaoAfter = await wtao.balanceOf(wallet.address);
  const nativeAfter = await provider.getBalance(wallet.address);

  console.log("usdcAfter", usdcAfter.toString());
  console.log("wtaoAfter", wtaoAfter.toString());
  console.log("nativeAfter", nativeAfter.toString());
  console.log("usdcSpent", (usdcBefore - usdcAfter).toString());
  console.log("wtaoReceived", (wtaoAfter - wtaoBefore).toString());
  if (txHashes.length > 0) console.log("txHashes", txHashes.join(", "));
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
