import {
  ARB_SEPOLIA,
  BASE,
  ETH_MAINNET,
  SEPOLIA,
  SUBTENSOR_MAINNET,
  TAO,
} from "./constants.js";

const DEFAULT_BLOCK_TIME_SEC = 12;

const BLOCK_TIME_SEC_BY_CHAIN: Record<number, number> = {
  [SEPOLIA]: 12,
  [TAO]: 12,
  [SUBTENSOR_MAINNET]: 12,
  [ETH_MAINNET]: 12,
  [ARB_SEPOLIA]: 0.25,
  [BASE]: 2,
};

/** Seconds per block for fill-log fromBlock estimates. Env override is global. */
export function blockTimeSecForChain(chainId: number): number {
  const raw = process.env.INTENT_CHAIN_BLOCK_TIME_SEC?.trim();
  if (raw) {
    const n = Number(raw);
    if (!Number.isFinite(n) || n <= 0) {
      throw new Error(
        `INTENT_CHAIN_BLOCK_TIME_SEC must be a positive number, got: ${raw}`,
      );
    }
    return n;
  }
  return BLOCK_TIME_SEC_BY_CHAIN[chainId] ?? DEFAULT_BLOCK_TIME_SEC;
}
