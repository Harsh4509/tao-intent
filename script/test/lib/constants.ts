export const NATIVE_TOKEN = "0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE";

export const SEPOLIA = 11155111;
export const ARB_SEPOLIA = 421614;
export const TAO = 945;

export const ETH_MAINNET = 1;
export const BASE = 8453;
export const SUBTENSOR_MAINNET = 964;

export const DEFAULT_TAO_USD = 190;

export function taoUsdPrice(): number {
  const raw = process.env.OPEN_INTENT_TAO_USD?.trim();
  if (!raw) return DEFAULT_TAO_USD;
  const n = Number(raw);
  if (!Number.isFinite(n) || n <= 0) {
    throw new Error(`OPEN_INTENT_TAO_USD must be a positive number, got: ${raw}`);
  }
  return n;
}

export const TESTNET_CHAINS = [SEPOLIA, ARB_SEPOLIA, TAO] as const;
export const MAINNET_CHAINS = [ETH_MAINNET, BASE, SUBTENSOR_MAINNET] as const;

/** Max USDC-equivalent notional (6 dp) for a single intent open. */
export const DEFAULT_OPEN_AMOUNT = 30_000_000n;
export const SMALLEST_OPEN_AMOUNT = 5_000_000n;

/** Native TAO input per P20/P21 leg (18 dp); ~0.2 TAO, sized for ~$30 notional. */
export const NATIVE_TAO_OUTBOUND_INPUT_WEI = 2n * 10n ** 17n;

/** wTAO input per P27/P28 leg (18 dp); 0.18 wTAO, sized for ~$30 notional. */
export const WTAO_OUTBOUND_INPUT_WEI = 18n * 10n ** 16n;

/**
 * Max alpha (raw, ~9 dp) unstaked across P13+P14 combined (~$30/leg notional; alpha/USD varies).
 * Split evenly per leg; capped to wallet stake balance.
 */
export const MAX_UNSTAKE_ALPHA_TOTAL = 6n * 10n ** 9n;

export const FILL_WAIT_MS = 300_000;
export const POLL_INTERVAL_MS = 5_000;

export function formatFillWaitDuration(
  timeoutMs: number = FILL_WAIT_MS,
): string {
  const seconds = Math.round(timeoutMs / 1000);
  const minutes = Math.floor(seconds / 60);
  const remainder = seconds % 60;
  if (remainder === 0) {
    return minutes === 1 ? "1 minute" : `${minutes} minutes`;
  }
  if (minutes === 0) {
    return remainder === 1 ? "1 second" : `${remainder} seconds`;
  }
  return `${minutes}m ${remainder}s`;
}

export const FULL_SETTLER_ABI = [
  "function fillRecords(bytes32 orderId) view returns (bytes32)",
  "function orderStatus(bytes32 orderId) view returns (uint8)",
  "function protocolFeeBps() view returns (uint16)",
];

export const FULL_SETTLER_FILL_ABI = [
  "function fill(bytes32 orderId, bytes originData, bytes fillerData) payable",
  "event IntentFilled(address indexed solver, tuple(address user, uint32 fillDeadline, address inputToken, uint256 inputAmount, address outputToken, uint256 outputAmount, uint256 originChainId, uint256 destinationChainId, bytes32 recipient, bytes32 destinationSettler, bytes subtensorData, uint256 nonce, address refundTo) order)",
];
