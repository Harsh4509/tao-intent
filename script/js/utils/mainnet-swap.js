/** Floor applied when SWAP_MIN_OUT_ZERO=1 (basis points of quoted out). */
export const MIN_OUT_ZERO_FLOOR_BPS = 5000;

export function requireMainnetIntentEnv(intentEnv) {
  if (intentEnv !== "mainnet") {
    throw new Error(
      "INTENT_ENV=mainnet is required (this script swaps on Subtensor mainnet 964)",
    );
  }
}

export function minWtaoOut(quotedWtaoOut, slippageBps, minOutZero) {
  if (minOutZero) {
    return (quotedWtaoOut * BigInt(MIN_OUT_ZERO_FLOOR_BPS)) / 10_000n;
  }
  return (quotedWtaoOut * BigInt(10_000 - slippageBps)) / 10_000n;
}
