import { ethers } from "ethers";
import { getChainConfig, rpcUrlForChainId } from "./chains.js";

/** Default subnet for wstAlpha intents. Override with WST_ALPHA_NETUID. */
export const DEFAULT_WST_ALPHA_NETUID = 288;

const VAULT_FOR_ABI = ["function vaultFor(uint256 netuid) view returns (address)"];

export function wstAlphaNetuid(raw: string | undefined = process.env.WST_ALPHA_NETUID): number {
  if (raw == null || raw.trim() === "") return DEFAULT_WST_ALPHA_NETUID;
  const netuid = Number(raw.trim());
  if (!Number.isInteger(netuid) || netuid < 0) {
    throw new Error(`Invalid WST_ALPHA_NETUID: ${raw}`);
  }
  return netuid;
}

export function requireConfiguredAddress(
  value: string | undefined,
  what: string,
): string {
  if (!value || value.toLowerCase() === ethers.ZeroAddress) {
    throw new Error(`${what} is not set`);
  }
  return ethers.getAddress(value);
}

/** wstTao proxy from chains.json for this chain. Throws when the address is missing. */
export function wstTaoAddress(chainId: number): string {
  return requireConfiguredAddress(
    getChainConfig(chainId).wstTao,
    `chains.json wstTao for chain ${chainId}`,
  );
}

export function requireVaultAddress(
  vault: string,
  netuid: number,
  registry: string,
  chainId: number,
): string {
  const address = ethers.getAddress(vault);
  if (address === ethers.ZeroAddress) {
    throw new Error(
      `wstAlphaRegistry ${registry} vaultFor(${netuid}) returned the zero address on chain ${chainId}`,
    );
  }
  return address;
}

/**
 * wstAlpha vault for `netuid` from the env's wstAlphaRegistry (`vaultFor`).
 * Throws when the registry is unset or `vaultFor` returns the zero address.
 */
export async function wstAlphaVaultAddress(
  chainId: number,
  netuid: number = wstAlphaNetuid(),
): Promise<string> {
  const registry = requireConfiguredAddress(
    getChainConfig(chainId).wstAlphaRegistry,
    `chains.json wstAlphaRegistry for chain ${chainId}`,
  );
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(chainId), chainId, {
    staticNetwork: true,
  });
  try {
    const contract = new ethers.Contract(registry, VAULT_FOR_ABI, provider);
    const vault = await contract.vaultFor(netuid);
    return requireVaultAddress(String(vault), netuid, registry, chainId);
  } finally {
    provider.destroy();
  }
}
