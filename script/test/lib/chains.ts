import { ethers } from "ethers";
import {
  CHAIN_NAMES,
  loadChainsConfig,
  rpcUrlForChainId,
} from "../../js/utils/chain-config.js";

export { CHAIN_NAMES, loadChainsConfig, rpcUrlForChainId };

export type ChainEntry = {
  fullSettler: string;
  usdcAddress: string;
  wETH?: string;
  taoAlphaSwap?: string;
  wstTao?: string;
  wstAlphaRegistry?: string;
  defaultAdmin: string;
  uniswapV3?: { defaultFee?: number; swapRouter?: string };
};

export function getChainConfig(chainId: number): ChainEntry {
  const cfg = loadChainsConfig();
  const chain = cfg[String(chainId)] as ChainEntry | undefined;
  if (!chain) {
    throw new Error(`Missing chain config for ${chainId}`);
  }
  return chain;
}

export function usdcAddress(chainId: number): string {
  return ethers.getAddress(getChainConfig(chainId).usdcAddress);
}

export function wethAddress(chainId: number): string {
  const w = getChainConfig(chainId).wETH;
  if (!w) {
    throw new Error(`No wETH in chains.json for chain ${chainId}`);
  }
  return ethers.getAddress(w);
}

export function fullSettlerAddress(chainId: number): string {
  return ethers.getAddress(getChainConfig(chainId).fullSettler);
}

export function defaultPoolFee(chainId: number): number {
  return getChainConfig(chainId).uniswapV3?.defaultFee ?? 3000;
}

export function chainLabel(chainId: number): string {
  return CHAIN_NAMES[chainId as keyof typeof CHAIN_NAMES] ?? String(chainId);
}
