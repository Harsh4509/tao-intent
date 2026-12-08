const DEST_MODES = ["usdc", "weth", "stake", "transfer_tao"];

/**
 * @param {{
 *   fixedOrigin?: string,
 *   fixedDest?: string,
 *   randomOrigin: string,
 *   randomDest: string,
 * }} args
 */
export function resolveChainSelection({
  fixedOrigin,
  fixedDest,
  randomOrigin,
  randomDest,
}) {
  const originId = fixedOrigin || randomOrigin;
  const destId = fixedDest || randomDest;
  if (!originId || !destId) {
    throw new Error("origin and destination chain ids are required");
  }
  if (originId === destId) {
    throw new Error("origin and destination chain ids must differ");
  }
  return {
    originId,
    destId,
    originPinned: Boolean(fixedOrigin),
    destPinned: Boolean(fixedDest),
  };
}

/**
 * @param {{ fixedAmount?: string, randomAmount: string }} args
 */
export function resolveAmount({ fixedAmount, randomAmount }) {
  if (!randomAmount && !fixedAmount) {
    throw new Error("amount is required");
  }
  return fixedAmount || randomAmount;
}

export function validateDestMode(mode, destIsSubtensor) {
  if (!DEST_MODES.includes(mode)) {
    throw new Error(
      `OPEN_INTENT_FIXED_DEST_MODE must be one of ${DEST_MODES.join("|")}, got: ${mode}`,
    );
  }
  if ((mode === "stake" || mode === "transfer_tao") && !destIsSubtensor) {
    throw new Error(`${mode} destination mode requires a Subtensor destination`);
  }
  return mode;
}

export function shouldRandomOriginWeth({ originPinned, eligible, roll }) {
  return !originPinned && eligible && roll === 0;
}

const cmd = process.argv[2];
if (cmd === "validate-dest-mode") {
  validateDestMode(process.argv[3], process.argv[4] === "1");
}
