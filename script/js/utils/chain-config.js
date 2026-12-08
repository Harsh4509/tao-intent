import { ethers } from "ethers";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

export function loadChainsConfig() {
  const thisDir = path.dirname(fileURLToPath(import.meta.url));
  const chainsPath = path.resolve(thisDir, "../../config/chains.json");
  const raw = fs.readFileSync(chainsPath, "utf8");
  return JSON.parse(raw);
}

export function getIntentEnv() {
  const v = process.env.INTENT_ENV?.trim().toLowerCase();
  if (v === "mainnet") return "mainnet";
  if (v && v !== "testnet") {
    throw new Error(`Invalid INTENT_ENV: ${v} (expected testnet or mainnet)`);
  }
  return "testnet";
}

export const TESTNET_CHAIN_IDS = [11155111, 421614, 945];
export const MAINNET_CHAIN_IDS = [1, 8453, 964];

export function chainIdsForEnv(env = getIntentEnv()) {
  return env === "mainnet" ? MAINNET_CHAIN_IDS : TESTNET_CHAIN_IDS;
}

export function ethChainId(env = getIntentEnv()) {
  return env === "mainnet" ? 1 : 11155111;
}

export function subtensorChainId(env = getIntentEnv()) {
  return env === "mainnet" ? 964 : 945;
}

export function isSubtensorChain(chainId, env = getIntentEnv()) {
  return chainId === subtensorChainId(env);
}

export const CHAIN_NAMES = {
  1: "Ethereum",
  8453: "Base",
  964: "Subtensor",
  11155111: "Sepolia",
  421614: "Arbitrum Sepolia",
  945: "Subtensor testnet",
};

function testnetRpcByChainId() {
  return {
    11155111: process.env.SEPOLIA_RPC_URL,
    421614: process.env.ARBITRUM_SEPOLIA_RPC_URL,
    945: process.env.SUBTENSOR_EVM_TESTNET_RPC_URL,
  };
}

function mainnetRpcByChainId() {
  return {
    1: process.env.ETH_RPC_URL,
    8453: process.env.BASE_RPC_URL,
    964: process.env.SUBTENSOR_EVM_RPC_URL,
  };
}

export function rpcByChainIdFromEnv(env = getIntentEnv()) {
  return env === "mainnet" ? mainnetRpcByChainId() : testnetRpcByChainId();
}

export function rpcUrlForChainId(chainId, env = getIntentEnv()) {
  const rpc = rpcByChainIdFromEnv(env)[chainId];
  if (!rpc) {
    const hint =
      env === "mainnet"
        ? "ETH_RPC_URL, BASE_RPC_URL, SUBTENSOR_EVM_RPC_URL"
        : "SEPOLIA_RPC_URL, ARBITRUM_SEPOLIA_RPC_URL, SUBTENSOR_EVM_TESTNET_RPC_URL";
    throw new Error(
      `No RPC configured for chainId=${chainId} (INTENT_ENV=${env}). Set the matching env var (${hint}).`,
    );
  }
  return rpc;
}

export function resolveRpcUrl() {
  if (process.env.RPC_URL) {
    return process.env.RPC_URL;
  }

  const rpcByChainId = rpcByChainIdFromEnv();

  if (process.env.CHAIN_ID) {
    const requestedChainId = Number(process.env.CHAIN_ID);
    const rpc = rpcByChainId[requestedChainId];
    if (!rpc) {
      throw new Error(
        `No RPC configured for CHAIN_ID=${requestedChainId}. Set RPC_URL or chain-specific RPC env var.`,
      );
    }
    return rpc;
  }

  const configured = Object.entries(rpcByChainId).filter(([, value]) => Boolean(value));
  if (configured.length === 1) {
    return configured[0][1];
  }
  if (configured.length === 0) {
    throw new Error("Set RPC_URL or one chain-specific RPC env var");
  }
  const env = getIntentEnv();
  const chainHint =
    env === "mainnet" ? "1, 8453, 964" : "11155111, 421614, 945";
  throw new Error(
    `Multiple chain RPC env vars are set. Specify RPC_URL explicitly or set CHAIN_ID (${chainHint}).`,
  );
}

export function requiredAddress(value, label) {
  if (!value) {
    throw new Error(`Missing required address: ${label}`);
  }
  const addr = ethers.getAddress(value);
  if (addr === ethers.ZeroAddress) {
    throw new Error(`Invalid zero address for: ${label}`);
  }
  return addr;
}

/** Configured WETH/USDC pool for a fee tier (see chains.json uniswapV3.wethUsdcPool*). */
export function resolveWethUsdcPool(uni, fee) {
  if (!uni) return undefined;
  const f = Number(fee);
  if (f === 10000 && uni.wethUsdcPool10000 && uni.wethUsdcPool10000 !== ethers.ZeroAddress) {
    return uni.wethUsdcPool10000;
  }
  if (f === 500 && uni.wethUsdcPool500 && uni.wethUsdcPool500 !== ethers.ZeroAddress) {
    return uni.wethUsdcPool500;
  }
  if (f === 3000 && uni.wethUsdcPool3000 && uni.wethUsdcPool3000 !== ethers.ZeroAddress) {
    return uni.wethUsdcPool3000;
  }
  if (uni.wethUsdcPool && uni.wethUsdcPool !== ethers.ZeroAddress) {
    return uni.wethUsdcPool;
  }
  return undefined;
}
