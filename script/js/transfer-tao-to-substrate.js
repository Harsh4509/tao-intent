#!/usr/bin/env node
/**
 * Transfer native TAO from Subtensor EVM to a Substrate free balance via precompile 0x800.
 *
 * Usage:
 *   SUBTENSOR_EVM_TESTNET_RPC_URL=https://... PRIVATE_KEY=0x... \
 *     AMOUNT_TAO=0.1 node script/js/transfer-tao-to-substrate.js
 *
 * Recipient (one of):
 *   5EZ5H23...                            SS58 address (CLI arg or TRANSFER_TAO_TO_SS58)
 *   TRANSFER_TAO_TO_ADDRESS=0x<64-hex>   Substrate AccountId32 (bytes32)
 *   RECIPIENT_EVM=0x...                   Map an EVM address via precompile 0x80C
 *   (default)                             Map msg.sender via precompile 0x80C
 *
 * Amount (one of):
 *   AMOUNT_TAO=0.1                        Human-readable TAO (18 decimals on EVM)
 *   AMOUNT=100000000000000000             Wei sent as msg.value to the precompile
 *
 * Options:
 *   CHAIN_ID=945                          Subtensor testnet (default) or 964 mainnet
 *   DRY_RUN=1                             Print tx params without broadcasting
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { ethers } from "ethers";
import { decodeAddress } from "@polkadot/util-crypto";

const REPO_ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..", "..");
const SUBTENSOR_TESTNET = 945;
const SUBTENSOR_MAINNET = 964;

const BALANCE_TRANSFER = "0x0000000000000000000000000000000000000800";
const ADDRESS_MAPPING = "0x000000000000000000000000000000000000080C";

const BALANCE_TRANSFER_ABI = ["function transfer(bytes32 data) external payable"];
const ADDRESS_MAPPING_ABI = ["function addressMapping(address) view returns (bytes32)"];

function loadDotEnv() {
  const envPath = path.join(REPO_ROOT, ".env");
  if (!fs.existsSync(envPath)) return;
  for (const line of fs.readFileSync(envPath, "utf8").split("\n")) {
    let trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    if (trimmed.startsWith("export ")) trimmed = trimmed.slice("export ".length).trim();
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
    if (process.env[key] === undefined) process.env[key] = value;
  }
}

function envRequired(name) {
  const value = process.env[name];
  if (!value?.trim()) throw new Error(`Missing required env var: ${name}`);
  return value.trim();
}

function rpcUrlForChainId(chainId) {
  if (chainId === SUBTENSOR_TESTNET) {
    return envRequired("SUBTENSOR_EVM_TESTNET_RPC_URL");
  }
  if (chainId === SUBTENSOR_MAINNET) {
    const rpc = process.env.SUBTENSOR_EVM_RPC_URL ?? process.env.SUBTENSOR_RPC_URL;
    if (!rpc?.trim()) {
      throw new Error("Missing SUBTENSOR_EVM_RPC_URL (or SUBTENSOR_RPC_URL) for mainnet");
    }
    return rpc.trim();
  }
  throw new Error(`Unsupported CHAIN_ID=${chainId}. Use ${SUBTENSOR_TESTNET} or ${SUBTENSOR_MAINNET}.`);
}

function parseAmountWei() {
  if (process.env.AMOUNT) return BigInt(process.env.AMOUNT);
  if (process.env.AMOUNT_TAO) return ethers.parseEther(process.env.AMOUNT_TAO);
  throw new Error("Set AMOUNT (wei) or AMOUNT_TAO (e.g. 0.1)");
}

function normalizeBytes32(value, label) {
  let hex = value.trim();
  if (!hex.startsWith("0x")) hex = `0x${hex}`;
  if (hex.length !== 66) {
    throw new Error(`${label} must be 32 bytes (0x + 64 hex chars), got length ${hex.length - 2}`);
  }
  return hex;
}

function isBytes32Hex(value) {
  let hex = value.trim();
  if (!hex.startsWith("0x")) hex = `0x${hex}`;
  return /^0x[0-9a-fA-F]{64}$/.test(hex);
}

function ss58ToBytes32(address, label) {
  try {
    const pubkey = decodeAddress(address.trim());
    if (pubkey.length !== 32) {
      throw new Error(`expected 32-byte public key, got ${pubkey.length} bytes`);
    }
    return ethers.hexlify(pubkey);
  } catch (err) {
    const reason = err instanceof Error ? err.message : String(err);
    throw new Error(`Invalid SS58 address for ${label}: ${reason}`);
  }
}

function parseRecipientInput(value, label) {
  const trimmed = value.trim();
  if (isBytes32Hex(trimmed)) return normalizeBytes32(trimmed, label);
  return ss58ToBytes32(trimmed, label);
}

function recipientFromCliArgs() {
  const arg = process.argv.slice(2).find((value) => !value.startsWith("-"));
  return arg?.trim() || undefined;
}

function explicitRecipientInput() {
  return (
    recipientFromCliArgs() ??
    process.env.TRANSFER_TAO_TO_SS58?.trim() ??
    process.env.SUBSTRATE_ADDRESS?.trim() ??
    process.env.TRANSFER_TAO_TO_ADDRESS?.trim()
  );
}

async function resolveRecipientColdkey(provider, sender) {
  const explicit = explicitRecipientInput();
  if (explicit) return parseRecipientInput(explicit, "recipient");

  const recipientEvm = process.env.RECIPIENT_EVM?.trim() ?? sender;
  const mapping = new ethers.Contract(ADDRESS_MAPPING, ADDRESS_MAPPING_ABI, provider);
  const coldkey = await mapping.addressMapping(recipientEvm);
  if (coldkey === ethers.ZeroHash) {
    throw new Error(`addressMapping(${recipientEvm}) returned zero; provide TRANSFER_TAO_TO_ADDRESS`);
  }
  return coldkey;
}

async function main() {
  loadDotEnv();

  const chainId = Number(process.env.CHAIN_ID ?? SUBTENSOR_TESTNET);
  const dryRun = process.env.DRY_RUN === "1" || process.argv.includes("--dry-run");
  const amountWei = parseAmountWei();
  const rpcUrl = rpcUrlForChainId(chainId);
  const privateKey = envRequired("PRIVATE_KEY");

  const provider = new ethers.JsonRpcProvider(rpcUrl, chainId);
  const wallet = new ethers.Wallet(privateKey, provider);
  const precompile = new ethers.Contract(BALANCE_TRANSFER, BALANCE_TRANSFER_ABI, wallet);

  const recipientColdkey = await resolveRecipientColdkey(provider, wallet.address);
  const recipientInput = explicitRecipientInput();
  const balance = await provider.getBalance(wallet.address);

  console.error(`chainId:           ${chainId}`);
  console.error(`sender (EVM):      ${wallet.address}`);
  if (recipientInput && !isBytes32Hex(recipientInput)) {
    console.error(`recipient (SS58):  ${recipientInput}`);
  }
  console.error(`recipient coldkey: ${recipientColdkey}`);
  console.error(`amount (wei):     ${amountWei}`);
  console.error(`amount (TAO):     ${ethers.formatEther(amountWei)}`);
  console.error(`EVM balance:      ${ethers.formatEther(balance)} TAO`);

  if (balance < amountWei) {
    throw new Error("Insufficient EVM native balance");
  }

  if (dryRun) {
    const data = precompile.interface.encodeFunctionData("transfer", [recipientColdkey]);
    console.error(`dry run — would send tx to ${BALANCE_TRANSFER} value=${amountWei} data=${data}`);
    return;
  }

  const tx = await precompile.transfer(recipientColdkey, { value: amountWei });
  console.error(`submitted: ${tx.hash}`);
  const receipt = await tx.wait();
  console.log(receipt.hash);
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
