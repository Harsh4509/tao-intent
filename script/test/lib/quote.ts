import { spawnSync } from "node:child_process";
import path from "node:path";
import {
  encodeSubnetAsset,
  extractQuotedOpenIntentAmounts,
  extractSubstrateData,
  quoteOpenIntentOutputAmount,
} from "../../js/quoter-api.js";
import { bumpSwapInputForOpen } from "../../js/utils/swap-input.js";
import { getRepoRoot, loadDotEnv } from "./env.js";
import {
  defaultPoolFee,
  rpcUrlForChainId,
  usdcAddress,
  wethAddress,
  chainLabel,
} from "./chains.js";
import { NATIVE_TOKEN } from "./constants.js";
import { ethChainId, subtensorChainId } from "./intent-env.js";
import { decodeSubtensorData, type SubtensorData } from "./subtensor-data.js";
import {
  logCompositeQuote,
  logOpenIntentQuote,
  logV3SwapQuote,
  formatAlpha,
  formatNative,
  formatUsdc,
} from "./quote-log.js";

export type QuoteParams = {
  originChainId: number;
  destinationChainId: number;
  amount: string;
  inputAssetAddress?: string;
  outputAssetAddress?: string;
  /** Substrate AccountId32 receiver for substrate-native TAO or alpha outputs. */
  destinationReceiverColdkey?: string;
  /** Optional label printed with quote in/out logs. */
  label?: string;
  /** Skip quote in/out logging (used by composite quote helpers). */
  quiet?: boolean;
};

/** Amounts for openIntent when the HTTP quote includes an origin wTAO/wETH swap. */
export type WtaoCrossChainQuote = {
  swapInputAmount: string;
  amount: string;
  outputAmount: string;
  poolFee: string;
};

export async function quoteOutputAmount(
  params: QuoteParams,
): Promise<string> {
  const result = await quoteOpenIntent(params);
  return result.outputAmount;
}

export async function quoteOpenIntent(params: QuoteParams): Promise<{
  outputAmount: string;
  openIntentAmounts: WtaoCrossChainQuote | null;
  quoteResponse: unknown;
}> {
  loadDotEnv();
  const inputAsset =
    params.inputAssetAddress ?? usdcAddress(params.originChainId);
  const outputAsset =
    params.outputAssetAddress ?? usdcAddress(params.destinationChainId);

  const quoterBaseUrl = process.env.QUOTER_API_BASE_URL?.trim();

  const result = await quoteOpenIntentOutputAmount(
    {
      originChainId: params.originChainId,
      destinationChainId: params.destinationChainId,
      inputAmount: params.amount,
      inputAssetAddress: inputAsset,
      outputAssetAddress: outputAsset,
      destinationReceiverColdkey: params.destinationReceiverColdkey,
    },
    quoterBaseUrl,
  );

  if (!params.quiet) {
    logOpenIntentQuote({
      originChainId: params.originChainId,
      destinationChainId: params.destinationChainId,
      inputAssetAddress: inputAsset,
      outputAssetAddress: outputAsset,
      inputAmount: params.amount,
      outputAmount: result.outputAmount,
      quoteResponse: result.quoteResponse,
      label: params.label,
    });
  }

  return {
    outputAmount: result.outputAmount,
    openIntentAmounts: result.openIntentAmounts,
    quoteResponse: result.quoteResponse,
  };
}

/**
 * Single HTTP quote: exact wTAO/wETH in on Subtensor -> destination USDC out.
 * Returns swap input, origin USDC escrow, destination output, and pool fee from preview.swap_on_input.
 */
export async function quoteFromWtaoInput(params: {
  originChainId: number;
  destinationChainId: number;
  wtaoAmountWei: string;
  outputAssetAddress?: string;
  label?: string;
}): Promise<WtaoCrossChainQuote> {
  const { openIntentAmounts } = await quoteOpenIntent({
    originChainId: params.originChainId,
    destinationChainId: params.destinationChainId,
    amount: params.wtaoAmountWei,
    inputAssetAddress: wethAddress(params.originChainId),
    outputAssetAddress:
      params.outputAssetAddress ?? usdcAddress(params.destinationChainId),
    label: params.label,
  });

  if (!openIntentAmounts) {
    throw new Error(
      "Quote response did not include swap_on_input preview fields required for wTAO -> USDC",
    );
  }

  return openIntentAmounts;
}

export type StakeOutputQuote = {
  outputAmount: string;
  subtensorData: SubtensorData;
};

export type UnstakeInputQuote = WtaoCrossChainQuote & {
  subtensorData: SubtensorData;
};

/** Sepolia USDC in -> subnet Alpha stake out on Subtensor. */
export async function quoteStakeOutput(params: {
  originChainId: number;
  destinationChainId: number;
  amount: string;
  netuid: number;
  delegatorHotkey: string;
  inputAssetAddress?: string;
  recipientColdkey?: string;
  label?: string;
  quiet?: boolean;
}): Promise<StakeOutputQuote> {
  const subnetOutputAsset = encodeSubnetAsset(
    params.destinationChainId,
    params.netuid,
    params.delegatorHotkey,
  );

  const { quoteResponse, outputAmount } = await quoteOpenIntent({
    originChainId: params.originChainId,
    destinationChainId: params.destinationChainId,
    amount: params.amount,
    inputAssetAddress:
      params.inputAssetAddress ?? usdcAddress(params.originChainId),
    outputAssetAddress: subnetOutputAsset,
    destinationReceiverColdkey: params.recipientColdkey,
    label: params.label,
    quiet: params.quiet,
  });

  const substrateDataHex = extractSubstrateData(quoteResponse, "output");

  return {
    outputAmount,
    subtensorData: decodeSubtensorData(substrateDataHex),
  };
}

/** Origin USDC in -> substrate free-balance TAO out on Subtensor (transfer_tao). */
export async function quoteTransferTaoOutput(params: {
  originChainId: number;
  destinationChainId: number;
  amount: string;
  recipientColdkey: string;
  inputAssetAddress?: string;
  label?: string;
}): Promise<StakeOutputQuote> {
  const { quoteResponse, outputAmount } = await quoteOpenIntent({
    originChainId: params.originChainId,
    destinationChainId: params.destinationChainId,
    amount: params.amount,
    inputAssetAddress:
      params.inputAssetAddress ?? usdcAddress(params.originChainId),
    outputAssetAddress: NATIVE_TOKEN,
    destinationReceiverColdkey: params.recipientColdkey,
    label: params.label,
  });

  const substrateDataHex = extractSubstrateData(quoteResponse, "output");

  return {
    outputAmount,
    subtensorData: decodeSubtensorData(substrateDataHex),
  };
}

/** Subnet Alpha unstake in on Subtensor -> destination USDC out. */
export async function quoteUnstakeInput(params: {
  originChainId: number;
  destinationChainId: number;
  alphaAmount: string;
  netuid: number;
  delegatorHotkey: string;
  outputAssetAddress?: string;
  label?: string;
  quiet?: boolean;
}): Promise<UnstakeInputQuote> {
  const subnetInputAsset = encodeSubnetAsset(
    params.originChainId,
    params.netuid,
    params.delegatorHotkey,
  );

  const { quoteResponse } = await quoteOpenIntent({
    originChainId: params.originChainId,
    destinationChainId: params.destinationChainId,
    amount: params.alphaAmount,
    inputAssetAddress: subnetInputAsset,
    outputAssetAddress:
      params.outputAssetAddress ?? usdcAddress(params.destinationChainId),
    label: params.label,
    quiet: params.quiet,
  });

  const openIntentAmounts = extractQuotedOpenIntentAmounts(quoteResponse);
  const substrateDataHex = extractSubstrateData(quoteResponse, "input");

  return {
    ...openIntentAmounts,
    subtensorData: decodeSubtensorData(substrateDataHex),
  };
}

/** USDC (6 dp) in -> wTAO/wETH out on the given chain (quoteExactInputSingle). */
export function quoteV3SwapUsdcToWtao(args: {
  chainId: number;
  rpcUrl: string;
  amountInUsdc: string;
  poolFee?: number;
  label?: string;
  quiet?: boolean;
}): string {
  const repoRoot = getRepoRoot();
  const scriptPath = path.join(repoRoot, "script/js/quote-v3.js");
  const tokenIn = usdcAddress(args.chainId);
  const tokenOut = wethAddress(args.chainId);
  const fee = args.poolFee ?? defaultPoolFee(args.chainId);

  const result = spawnSync("node", [scriptPath, "--amount-in-only"], {
    cwd: repoRoot,
    env: {
      ...process.env,
      CHAIN_ID: String(args.chainId),
      RPC_URL: args.rpcUrl,
      TOKEN_IN: tokenIn,
      TOKEN_OUT: tokenOut,
      AMOUNT_IN: args.amountInUsdc,
      FEE: String(fee),
    },
    encoding: "utf8",
  });

  if (result.status !== 0) {
    throw new Error(
      `quote-v3.js USDC->wTAO failed: ${result.stderr || result.stdout || "unknown error"}`,
    );
  }
  const wei = result.stdout.trim();
  if (!/^[0-9]+$/.test(wei)) {
    throw new Error(`quote-v3.js USDC->wTAO returned invalid amount: ${wei}`);
  }
  if (!args.quiet) {
    logV3SwapQuote({
      label: args.label ?? "V3 USDC → wTAO/wETH",
      chainId: args.chainId,
      tokenIn,
      tokenOut,
      amountIn: args.amountInUsdc,
      amountOut: wei,
    });
  }
  return wei;
}

export type TaoAlphaSwapStakeQuote = StakeOutputQuote & {
  /** wTAO wei from Uniswap V3 USDC -> wTAO on Subtensor. */
  wtaoOutWei: string;
};

export type TaoAlphaSwapUnstakeQuote = {
  /** Minimum native TAO wei expected from unstaking alpha (from cross-chain quoter). */
  quotedTaoWei: string;
  /** USDC out from Uniswap V3 wTAO -> USDC on Subtensor. */
  usdcOut: string;
  subtensorData: SubtensorData;
  poolFee: string;
};

/**
 * TaoAlphaSwap stake leg: V3 USDC -> wTAO on Subtensor plus cross-chain quoter for alpha out.
 * The HTTP quoter requires origin != destination, so alpha uses Sepolia -> Subtensor.
 */
export async function quoteTaoAlphaSwapStake(params: {
  usdcAmount: string;
  netuid: number;
  delegatorHotkey: string;
  label?: string;
}): Promise<TaoAlphaSwapStakeQuote> {
  const stakeQuote = await quoteStakeOutput({
    originChainId: ethChainId(),
    destinationChainId: subtensorChainId(),
    amount: params.usdcAmount,
    netuid: params.netuid,
    delegatorHotkey: params.delegatorHotkey,
    inputAssetAddress: usdcAddress(ethChainId()),
    quiet: true,
  });
  const wtaoOutWei = quoteV3SwapUsdcToWtao({
    chainId: subtensorChainId(),
    rpcUrl: rpcUrlForChainId(subtensorChainId()),
    amountInUsdc: params.usdcAmount,
    label: "TaoAlphaSwap V3 USDC → wTAO",
    quiet: true,
  });
  logCompositeQuote({
    label: params.label ?? "TaoAlphaSwap stake (combined)",
    route: `${chainLabel(subtensorChainId())} on-chain swap + cross-chain alpha quote`,
    inLines: [
      {
        label: "in: USDC",
        raw: params.usdcAmount,
        human: formatUsdc(params.usdcAmount),
      },
    ],
    outLines: [
      {
        label: "out: alpha stake",
        raw: stakeQuote.subtensorData.amount.toString(),
        human: formatAlpha(stakeQuote.subtensorData.amount, params.netuid),
      },
      {
        label: "out: native TAO (quoter outputAmount)",
        raw: stakeQuote.outputAmount,
        human: formatNative(stakeQuote.outputAmount, "TAO"),
      },
      {
        label: "out: wTAO (V3 on Subtensor)",
        raw: wtaoOutWei,
        human: formatNative(wtaoOutWei, "wTAO"),
      },
    ],
  });
  return { ...stakeQuote, wtaoOutWei };
}

/**
 * TaoAlphaSwap unstake leg: cross-chain quoter for alpha -> TAO, then V3 wTAO -> USDC on Subtensor.
 */
export async function quoteTaoAlphaSwapUnstake(params: {
  alphaAmount: string;
  netuid: number;
  delegatorHotkey: string;
  label?: string;
}): Promise<TaoAlphaSwapUnstakeQuote> {
  const unstakeQuote = await quoteUnstakeInput({
    originChainId: subtensorChainId(),
    destinationChainId: ethChainId(),
    alphaAmount: params.alphaAmount,
    netuid: params.netuid,
    delegatorHotkey: params.delegatorHotkey,
    outputAssetAddress: usdcAddress(ethChainId()),
    quiet: true,
  });
  const usdcOut = quoteV3SwapOutputUsdc({
    chainId: subtensorChainId(),
    rpcUrl: rpcUrlForChainId(subtensorChainId()),
    amountInWei: unstakeQuote.swapInputAmount,
    label: "TaoAlphaSwap V3 wTAO → USDC",
    quiet: true,
  });
  logCompositeQuote({
    label: params.label ?? "TaoAlphaSwap unstake (combined)",
    route: `${chainLabel(subtensorChainId())} alpha → TAO → USDC`,
    inLines: [
      {
        label: "in: alpha",
        raw: params.alphaAmount,
        human: formatAlpha(params.alphaAmount, params.netuid),
      },
    ],
    outLines: [
      {
        label: "out: native TAO (unstake proceeds)",
        raw: unstakeQuote.swapInputAmount,
        human: formatNative(unstakeQuote.swapInputAmount, "TAO"),
      },
      {
        label: "out: USDC (V3 on Subtensor)",
        raw: usdcOut,
        human: formatUsdc(usdcOut),
      },
      {
        label: "out: cross-chain USDC (quoter)",
        raw: unstakeQuote.outputAmount,
        human: formatUsdc(unstakeQuote.outputAmount),
      },
    ],
  });
  return {
    quotedTaoWei: unstakeQuote.swapInputAmount,
    usdcOut,
    subtensorData: unstakeQuote.subtensorData,
    poolFee: unstakeQuote.poolFee,
  };
}

export function doubleAmount(amount: string): string {
  return (BigInt(amount) * 2n).toString();
}

export function quotedSwapInputWeiFromStdout(quotedWei: string): string {
  if (!/^[0-9]+$/.test(quotedWei)) {
    throw new Error(`quote-v3.js returned invalid amount: ${quotedWei}`);
  }
  return quotedWei;
}

export function quoteV3SwapInputWei(args: {
  chainId: number;
  rpcUrl: string;
  amountOutUsdc: string;
  poolFee?: number;
  label?: string;
  quiet?: boolean;
}): string {
  const repoRoot = getRepoRoot();
  const scriptPath = path.join(repoRoot, "script/js/quote-v3.js");
  const tokenIn = wethAddress(args.chainId);
  const tokenOut = usdcAddress(args.chainId);
  const fee = args.poolFee ?? defaultPoolFee(args.chainId);

  const result = spawnSync("node", [scriptPath, "--amount-in-only"], {
    cwd: repoRoot,
    env: {
      ...process.env,
      CHAIN_ID: String(args.chainId),
      RPC_URL: args.rpcUrl,
      TOKEN_IN: tokenIn,
      TOKEN_OUT: tokenOut,
      AMOUNT_OUT: args.amountOutUsdc,
      FEE: String(fee),
    },
    encoding: "utf8",
  });

  if (result.status !== 0) {
    throw new Error(
      `quote-v3.js failed: ${result.stderr || result.stdout || "unknown error"}`,
    );
  }
  const wei = quotedSwapInputWeiFromStdout(result.stdout.trim());
  if (!args.quiet) {
    logV3SwapQuote({
      label: args.label ?? "V3 wTAO/wETH → USDC (exact out)",
      chainId: args.chainId,
      tokenIn,
      tokenOut,
      amountIn: wei,
      amountOut: args.amountOutUsdc,
    });
  }
  return wei;
}

/** Exact-out V3 quote plus the +1% open slippage bump. */
export function quoteV3SwapInputWeiForOpen(
  args: Parameters<typeof quoteV3SwapInputWei>[0],
): string {
  return bumpSwapInputForOpen(quoteV3SwapInputWei(args));
}

/** USDC (6 dp) out for exact wTAO/wETH in on the origin chain (quoteExactInputSingle). */
export function quoteV3SwapOutputUsdc(args: {
  chainId: number;
  rpcUrl: string;
  amountInWei: string;
  poolFee?: number;
  label?: string;
  quiet?: boolean;
}): string {
  const repoRoot = getRepoRoot();
  const scriptPath = path.join(repoRoot, "script/js/quote-v3.js");
  const tokenIn = wethAddress(args.chainId);
  const tokenOut = usdcAddress(args.chainId);
  const fee = args.poolFee ?? defaultPoolFee(args.chainId);

  const result = spawnSync("node", [scriptPath, "--amount-in-only"], {
    cwd: repoRoot,
    env: {
      ...process.env,
      CHAIN_ID: String(args.chainId),
      RPC_URL: args.rpcUrl,
      TOKEN_IN: tokenIn,
      TOKEN_OUT: tokenOut,
      AMOUNT_IN: args.amountInWei,
      FEE: String(fee),
    },
    encoding: "utf8",
  });

  if (result.status !== 0) {
    throw new Error(
      `quote-v3.js failed: ${result.stderr || result.stdout || "unknown error"}`,
    );
  }
  const usdc = result.stdout.trim();
  if (!/^[0-9]+$/.test(usdc)) {
    throw new Error(`quote-v3.js returned invalid amount: ${usdc}`);
  }
  if (!args.quiet) {
    logV3SwapQuote({
      label: args.label ?? "V3 wTAO/wETH → USDC",
      chainId: args.chainId,
      tokenIn,
      tokenOut,
      amountIn: args.amountInWei,
      amountOut: usdc,
    });
  }
  return usdc;
}
