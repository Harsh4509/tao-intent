import { ethers } from "ethers";
import {
  ARB_SEPOLIA,
  BASE,
  ETH_MAINNET,
  MAINNET_CHAINS,
  SEPOLIA,
  SUBTENSOR_MAINNET,
  TAO,
  TESTNET_CHAINS,
} from "./constants.js";
import { getChainConfig } from "./chains.js";

export type IntentEnv = "testnet" | "mainnet";

export function getIntentEnv(): IntentEnv {
  const v = process.env.INTENT_ENV?.trim().toLowerCase();
  if (v === "mainnet") return "mainnet";
  if (v && v !== "testnet") {
    throw new Error(`Invalid INTENT_ENV: ${v} (expected testnet or mainnet)`);
  }
  return "testnet";
}

export function chainsForEnv(env: IntentEnv = getIntentEnv()): readonly number[] {
  return env === "mainnet" ? MAINNET_CHAINS : TESTNET_CHAINS;
}

export function ethChainId(env: IntentEnv = getIntentEnv()): number {
  return env === "mainnet" ? ETH_MAINNET : SEPOLIA;
}

export function settlementChainId(env: IntentEnv = getIntentEnv()): number {
  return env === "mainnet" ? BASE : ARB_SEPOLIA;
}

export function subtensorChainId(env: IntentEnv = getIntentEnv()): number {
  return env === "mainnet" ? SUBTENSOR_MAINNET : TAO;
}

export function isSubtensorChain(
  chainId: number,
  env: IntentEnv = getIntentEnv(),
): boolean {
  return chainId === subtensorChainId(env);
}

function hasFullSettler(chainId: number): boolean {
  const full = getChainConfig(chainId).fullSettler;
  return Boolean(full && full !== ethers.ZeroAddress);
}

/** Origins that can call open() — fullSettler != 0 in chains.json. */
export function meshOriginChains(env: IntentEnv = getIntentEnv()): number[] {
  return chainsForEnv(env).filter(hasFullSettler);
}

/** Chains that can originate or receive intent fills — fullSettler != 0 (excludes settlement-only Base). */
export function meshDestinationChains(env: IntentEnv = getIntentEnv()): number[] {
  return meshOriginChains(env);
}

/** Pairs for s1 mesh: full-settler origins × full-settler destinations, skip same-chain. */
export function meshChainPairs(
  env: IntentEnv = getIntentEnv(),
): Array<{ origin: number; dest: number }> {
  const destinations = meshDestinationChains(env);
  const origins = meshOriginChains(env);
  const pairs: Array<{ origin: number; dest: number }> = [];
  for (const origin of origins) {
    for (const dest of destinations) {
      if (origin !== dest) {
        pairs.push({ origin, dest });
      }
    }
  }
  return pairs;
}
