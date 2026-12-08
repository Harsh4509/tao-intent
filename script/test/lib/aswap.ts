import { ethers } from "ethers";
import { loadDotEnv } from "./env.js";
import { NATIVE_TOKEN } from "./constants.js";
import { defaultPoolFee, getChainConfig, rpcUrlForChainId, usdcAddress } from "./chains.js";
import { getIntentEnv, subtensorChainId } from "./intent-env.js";
import { getAlphaStake, getMappedColdkey } from "./stake-onchain.js";
import { quoteTaoAlphaSwapStake } from "./quote.js";

/** Basis-point cap passed as `maxFeeBps`/`maxProxyFeeBps` — effectively "accept the on-chain fee". */
export const MAX_FEE_BPS = 65535;
/** Seconds added to `Date.now()` for the on-chain swap deadline. */
export const DEADLINE_OFFSET_SEC = 600;
/** Roundtrip recovery threshold used by aSwap scenarios: `MIN_RECOVERY_NUM / MIN_RECOVERY_DEN`. */
export const MIN_RECOVERY_NUM = 95n;
export const MIN_RECOVERY_DEN = 100n;

export const TAO_ALPHA_SWAP_ABI = [
  "function swapErc20ForAlpha(address tokenIn, uint256 amountIn, uint32 netuid, bytes32 recipientColdkey, uint256 minAlphaOut, uint24 poolFee, uint32 deadline, uint16 maxFeeBps) payable returns (uint256)",
  "function swapAlphaForErc20(uint32 netuid, bytes32 delegatorHotkey, uint256 alphaAmount, address tokenOut, uint256 quotedTaoWei, uint256 minTokenOut, uint24 poolFee, uint32 deadline, uint16 maxFeeBps) returns (uint256)",
  "function swapErc20ForErc20(address tokenIn, address tokenOut, uint256 amountIn, uint256 minAmountOut, bytes32 recipientColdkey, uint24 poolFee, uint32 deadline, uint16 maxProxyFeeBps) payable returns (uint256)",
  "function feeBps() view returns (uint16)",
  "function proxyFeeBps() view returns (uint16)",
  "event Erc20SwappedForAlpha(address indexed user, address indexed tokenIn, uint32 indexed netuid, bytes32 recipientColdkey, uint256 amountIn, uint256 alphaReceived)",
  "event AlphaSwappedForErc20(address indexed user, uint32 indexed netuid, bytes32 indexed delegatorHotkey, address tokenOut, uint256 alphaAmount, uint256 amountOut)",
  "event Erc20SwappedForErc20(address indexed user, address indexed tokenIn, address indexed tokenOut, bytes32 recipientColdkey, uint256 amountIn, uint256 amountOut)",
];

export const ERC20_ABI = [
  "function approve(address spender, uint256 amount) returns (bool)",
  "function balanceOf(address account) view returns (uint256)",
  "function allowance(address owner, address spender) view returns (uint256)",
];

export function minAfterSlippage(amount: bigint): bigint {
  return (amount * MIN_RECOVERY_NUM) / MIN_RECOVERY_DEN;
}

/** Max balance loss allowed on a roundtrip: 5% of the swap input amount. */
export function maxRoundtripLoss(amountIn: bigint): bigint {
  return (amountIn * (MIN_RECOVERY_DEN - MIN_RECOVERY_NUM)) / MIN_RECOVERY_DEN;
}

/** Resolves TaoAlphaSwap from chains.json for the active Subtensor chain (945 / 964). */
export function resolveAswapAddress(env = getIntentEnv()): string | undefined {
  const fromConfig = getChainConfig(subtensorChainId(env)).taoAlphaSwap?.trim();
  if (fromConfig && fromConfig !== ethers.ZeroAddress) {
    return ethers.getAddress(fromConfig);
  }
  return undefined;
}

/** Requires TaoAlphaSwap in chains.json; skips on testnet when unset. */
export function requireAswapConfigured(): string {
  loadDotEnv();
  const env = getIntentEnv();
  const chainId = subtensorChainId(env);
  const address = resolveAswapAddress(env);
  if (address) {
    return address;
  }
  if (env === "mainnet") {
    throw new Error(
      `TaoAlphaSwap not configured for mainnet (chains.json taoAlphaSwap is zero on Subtensor ${chainId})`,
    );
  }
  console.log(
    `aSwap: TaoAlphaSwap not configured — skipping TaoAlphaSwap scenario (set chains.json taoAlphaSwap on Subtensor ${chainId})`,
  );
  process.exit(0);
}

/** @deprecated Use requireAswapConfigured() */
export function requireAlphaSwapAddress(): string {
  return requireAswapConfigured();
}

export function requireAlphaEnv(): void {
  loadDotEnv();
  const missing = [
    "OPEN_INTENT_ALPHA_NETUID",
    "OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY",
  ].filter((name) => !process.env[name]?.trim());
  if (missing.length > 0) {
    throw new Error(
      `Missing alpha env vars for aSwap scenario: ${missing.join(", ")}`,
    );
  }
}

function requireMappedColdkey(coldkey: string): void {
  if (coldkey === ethers.ZeroHash) {
    throw new Error(
      "Wallet has no mapped substrate coldkey (addressMapping returned zero)",
    );
  }
}

export function parseAlphaReceivedFromReceipt(
  alphaSwap: ethers.Contract,
  receipt: ethers.ContractTransactionReceipt,
): bigint | undefined {
  for (const log of receipt.logs) {
    try {
      const parsed = alphaSwap.interface.parseLog(log);
      if (parsed?.name === "Erc20SwappedForAlpha") {
        return parsed.args.alphaReceived as bigint;
      }
    } catch {
      // not from TaoAlphaSwap
    }
  }
  return undefined;
}

/** Parses `amountOut` from an `Erc20SwappedForErc20` log in `receipt`, if present. */
export function parseSwapOutputFromReceipt(
  alphaSwap: ethers.Contract,
  receipt: ethers.ContractTransactionReceipt,
): bigint | undefined {
  for (const log of receipt.logs) {
    try {
      const parsed = alphaSwap.interface.parseLog(log);
      if (
        parsed?.name === "Erc20SwappedForErc20" ||
        parsed?.name === "AlphaSwappedForErc20"
      ) {
        return parsed.args.amountOut as bigint;
      }
    } catch {
      // not from TaoAlphaSwap
    }
  }
  return undefined;
}

export type AlphaSwapContext = {
  wallet: ethers.Wallet;
  provider: ethers.JsonRpcProvider;
  alphaSwap: ethers.Contract;
  alphaSwapAddr: string;
  netuid: number;
  hotkey: string;
  coldkey: string;
  poolFee: number;
  deadline: number;
};

/**
 * Builds the shared wallet/contract context every aSwap scenario needs.
 * Pass `{ requireAlpha: true }` for subnet (alpha) legs — otherwise stake env is optional.
 */
export async function getAlphaSwapContext(opts?: {
  requireAlpha?: boolean;
}): Promise<AlphaSwapContext> {
  if (opts?.requireAlpha) {
    requireAlphaEnv();
  }
  const alphaSwapAddr = requireAlphaSwapAddress();

  const subtensor = subtensorChainId();
  const rpc = rpcUrlForChainId(subtensor);
  const provider = new ethers.JsonRpcProvider(rpc);
  const wallet = new ethers.Wallet(process.env.PRIVATE_KEY!, provider);
  const alphaSwap = new ethers.Contract(
    alphaSwapAddr,
    TAO_ALPHA_SWAP_ABI,
    wallet,
  );

  const netuid = Number(process.env.OPEN_INTENT_ALPHA_NETUID ?? "0");
  const hotkey = process.env.OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY?.trim() ?? "";
  const coldkey = await getMappedColdkey(wallet.address);
  requireMappedColdkey(coldkey);
  const poolFee = defaultPoolFee(subtensor);
  const deadline = Math.floor(Date.now() / 1000) + DEADLINE_OFFSET_SEC;

  return {
    wallet,
    provider,
    alphaSwap,
    alphaSwapAddr,
    netuid,
    hotkey,
    coldkey,
    poolFee,
    deadline,
  };
}

/** Minimum alpha (raw) to split across two unstake opens in intent-p13-p14. */
export const MIN_ALPHA_FOR_UNSTAKE_INTENT = 2n * 10n ** 9n;

export function alphaSplitMeetsUnstakeMin(
  half: bigint,
  remaining: bigint,
  min: bigint = MIN_ALPHA_FOR_UNSTAKE_INTENT,
): boolean {
  return half >= min && remaining >= min;
}
const NATIVE_TAO_FOR_STAKE = 2n * 10n ** 17n; // 0.2 native TAO
const USDC_FOR_STAKE = 5_000_000n; // 5 USDC (6 decimals)

function formatAlphaRaw(raw: bigint): string {
  return `${raw.toString()} raw (~${Number(raw) / 1e9} alpha)`;
}

function recipientColdkeyFromEnv(): string | undefined {
  const raw =
    process.env.OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY ??
    process.env.OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY;
  const trimmed = raw?.trim();
  return trimmed && trimmed !== ethers.ZeroHash ? trimmed : undefined;
}

/**
 * Ensures the wallet holds enough alpha stake for subnet-unstake intent scenarios.
 * Stakes via TaoAlphaSwap when balance is below `minAlpha` (native TAO preferred, else USDC).
 */
export async function ensureAlphaStake(
  minAlpha: bigint = MIN_ALPHA_FOR_UNSTAKE_INTENT,
): Promise<bigint> {
  requireAlphaEnv();
  const netuid = Number(process.env.OPEN_INTENT_ALPHA_NETUID ?? "0");
  const hotkey = process.env.OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY!.trim();
  const wallet = new ethers.Wallet(
    process.env.PRIVATE_KEY!,
    new ethers.JsonRpcProvider(rpcUrlForChainId(subtensorChainId())),
  );
  const coldkey = await getMappedColdkey(wallet.address);
  requireMappedColdkey(coldkey);

  let stake = await getAlphaStake({ hotkey, coldkey, netuid });
  if (stake >= minAlpha) {
    console.log(`ensureAlphaStake: ${formatAlphaRaw(stake)} — sufficient`);
    return stake;
  }

  const recipientColdkey = recipientColdkeyFromEnv();
  if (recipientColdkey && recipientColdkey.toLowerCase() !== coldkey.toLowerCase()) {
    const recipientStake = await getAlphaStake({
      hotkey,
      coldkey: recipientColdkey,
      netuid,
    });
    if (recipientStake >= minAlpha) {
      throw new Error(
        `ensureAlphaStake: wallet mapped coldkey ${coldkey} has ${formatAlphaRaw(stake)} ` +
          `but OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY (or OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY) has ${formatAlphaRaw(recipientStake)}. ` +
          "P13/P14 unstake requires stake on the wallet mapped coldkey. " +
          "Set OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY (preferred) or OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY to your mapped coldkey for inbound stake intents.",
      );
    }
  }

  const aswapAddr = resolveAswapAddress();
  if (!aswapAddr) {
    throw new Error(
      `ensureAlphaStake: wallet mapped coldkey ${coldkey} has ${formatAlphaRaw(stake)} ` +
        `(need >= ${formatAlphaRaw(minAlpha)}). TaoAlphaSwap is not configured on Subtensor ${subtensorChainId()} — stake manually on the mapped coldkey or set chains.json taoAlphaSwap.`,
    );
  }

  const ctx = await getAlphaSwapContext({ requireAlpha: true });
  const { alphaSwap, alphaSwapAddr, poolFee, deadline } = ctx;

  console.log(
    `ensureAlphaStake: ${stake.toString()} raw below min ${minAlpha.toString()} — staking via aSwap`,
  );
  const stakeBefore = stake;

  const nativeBal = await wallet.provider!.getBalance(wallet.address);
  if (nativeBal >= NATIVE_TAO_FOR_STAKE) {
    console.log(
      `ensureAlphaStake: swapErc20ForAlpha ${NATIVE_TAO_FOR_STAKE.toString()} native TAO -> alpha`,
    );
    const tx = await alphaSwap.swapErc20ForAlpha(
      NATIVE_TOKEN,
      NATIVE_TAO_FOR_STAKE,
      netuid,
      coldkey,
      0n,
      poolFee,
      deadline,
      MAX_FEE_BPS,
      { value: NATIVE_TAO_FOR_STAKE },
    );
    const receipt = await tx.wait();
    if (!receipt || receipt.status !== 1) {
      throw new Error("ensureAlphaStake: native TAO -> alpha swap reverted");
    }
  } else {
    const usdc = new ethers.Contract(usdcAddress(subtensorChainId()), ERC20_ABI, wallet);
    const usdcBal: bigint = await usdc.balanceOf(wallet.address);
    if (usdcBal < USDC_FOR_STAKE) {
      throw new Error(
        `ensureAlphaStake: need >= ${NATIVE_TAO_FOR_STAKE} native TAO or ${USDC_FOR_STAKE} USDC on Subtensor (native=${nativeBal}, usdc=${usdcBal})`,
      );
    }

    const stakeQuote = await quoteTaoAlphaSwapStake({
      usdcAmount: USDC_FOR_STAKE.toString(),
      netuid,
      delegatorHotkey: hotkey,
    });
    const minAlphaOut = minAfterSlippage(stakeQuote.subtensorData.amount);

    const allowance: bigint = await usdc.allowance(
      wallet.address,
      alphaSwapAddr,
    );
    if (allowance < USDC_FOR_STAKE) {
      const approveTx = await usdc.approve(alphaSwapAddr, USDC_FOR_STAKE);
      await approveTx.wait();
    }

    console.log(
      `ensureAlphaStake: swapErc20ForAlpha ${USDC_FOR_STAKE.toString()} USDC -> alpha`,
    );
    const tx = await alphaSwap.swapErc20ForAlpha(
      usdcAddress(subtensorChainId()),
      USDC_FOR_STAKE,
      netuid,
      coldkey,
      minAlphaOut,
      poolFee,
      deadline,
      MAX_FEE_BPS,
    );
    const receipt = await tx.wait();
    if (!receipt || receipt.status !== 1) {
      throw new Error("ensureAlphaStake: USDC -> alpha swap reverted");
    }
  }

  stake = await getAlphaStake({ hotkey, coldkey, netuid });
  const gained = stake - stakeBefore;
  if (stake < minAlpha) {
    throw new Error(
      `ensureAlphaStake: stake still below min after aSwap (before=${stakeBefore}, after=${stake}, gained=${gained})`,
    );
  }
  console.log(
    `ensureAlphaStake: now ${stake.toString()} raw (~${Number(stake) / 1e9} alpha, +${gained.toString()})`,
  );
  return stake;
}
