import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { clearEip7702Delegations } from "./clear-eip7702.js";
import { chainsForEnv, getIntentEnv, type IntentEnv } from "./intent-env.js";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../../..");

export function getRepoRoot(): string {
  return REPO_ROOT;
}

export function loadDotEnv(): void {
  const envPath = path.join(REPO_ROOT, ".env");
  if (!fs.existsSync(envPath)) return;

  const content = fs.readFileSync(envPath, "utf8");
  for (const line of content.split("\n")) {
    let trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    if (trimmed.startsWith("export ")) {
      trimmed = trimmed.slice("export ".length).trim();
    }
    const eq = trimmed.indexOf("=");
    if (eq === -1) continue;
    const key = trimmed.slice(0, eq).trim();
    let value = trimmed.slice(eq + 1).trim();
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    if (process.env[key] === undefined) {
      process.env[key] = value;
    }
  }
}

const REQUIRED_VARS_BY_ENV: Record<IntentEnv, readonly string[]> = {
  testnet: [
    "INTENTS_PRIVATE_KEY_TESTNET",
    "SEPOLIA_RPC_URL",
    "ARBITRUM_SEPOLIA_RPC_URL",
    "SUBTENSOR_EVM_TESTNET_RPC_URL",
  ],
  mainnet: [
    "INTENTS_PRIVATE_KEY_MAINNET",
    "ETH_RPC_URL",
    "BASE_RPC_URL",
    "SUBTENSOR_EVM_RPC_URL",
  ],
};

function quoterSourceVar(env: IntentEnv): "QUOTER_API_BASE_URL_MAINNET" | "QUOTER_API_BASE_URL_TESTNET" {
  return env === "mainnet" ? "QUOTER_API_BASE_URL_MAINNET" : "QUOTER_API_BASE_URL_TESTNET";
}

function privateKeySourceVar(
  env: IntentEnv,
): "INTENTS_PRIVATE_KEY_MAINNET" | "INTENTS_PRIVATE_KEY_TESTNET" {
  return env === "mainnet" ? "INTENTS_PRIVATE_KEY_MAINNET" : "INTENTS_PRIVATE_KEY_TESTNET";
}

export function resolvePrivateKey(env: IntentEnv = getIntentEnv()): void {
  const sourceVar = privateKeySourceVar(env);
  const value = process.env[sourceVar]?.trim();
  if (!value) {
    throw new Error(`Missing required env var: ${sourceVar} (INTENT_ENV=${env})`);
  }
  process.env.PRIVATE_KEY = value;
}

export function resolveQuoterBaseUrl(env: IntentEnv = getIntentEnv()): void {
  const envSpecific = process.env[quoterSourceVar(env)]?.trim();
  if (envSpecific) {
    process.env.QUOTER_API_BASE_URL = envSpecific;
  }
}

function requireQuoterBaseUrl(env: IntentEnv): void {
  const sourceVar = quoterSourceVar(env);
  if (!process.env[sourceVar]?.trim()) {
    throw new Error(`Missing required env var: ${sourceVar}`);
  }
  resolveQuoterBaseUrl(env);
}

export function requireTestEnv(): void {
  loadDotEnv();
  const env = getIntentEnv();
  const required = REQUIRED_VARS_BY_ENV[env];
  const missing = required.filter((name) => !process.env[name]?.trim());
  if (missing.length > 0) {
    throw new Error(`Missing required env vars (INTENT_ENV=${env}): ${missing.join(", ")}`);
  }
  resolvePrivateKey(env);
  requireQuoterBaseUrl(env);
}

export async function requireBroadcastEnv(): Promise<void> {
  requireTestEnv();
  await clearEip7702Delegations([...chainsForEnv()]);
}

/** @deprecated Use requireBroadcastEnv() */
export async function requireBroadcastTestEnv(): Promise<void> {
  await requireBroadcastEnv();
}

export function requireStakeEnv(): void {
  const stakeVars = [
    "OPEN_INTENT_ALPHA_NETUID",
    "OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY",
    "OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY",
  ] as const;
  const missing = stakeVars.filter((name) => !process.env[name]?.trim());
  if (missing.length > 0) {
    throw new Error(`Missing stake env vars for s5/s6: ${missing.join(", ")}`);
  }
}
