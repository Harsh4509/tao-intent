/** Slippage added to local V3 exact-out swap-input quotes before intent open (basis points). */
export const SWAP_INPUT_SLIPPAGE_BPS = 100;

/**
 * Bump a quoted swap-input amount (wei) for intent opens that start with an origin swap.
 * @param {string} quotedWei
 * @param {number} [slippageBps]
 */
export function bumpSwapInputForOpen(quotedWei, slippageBps = SWAP_INPUT_SLIPPAGE_BPS) {
  if (!/^[0-9]+$/.test(quotedWei)) {
    throw new Error(`bumpSwapInputForOpen: invalid amount ${quotedWei}`);
  }
  const bumped = (BigInt(quotedWei) * (10000n + BigInt(slippageBps))) / 10000n;
  return bumped.toString();
}
