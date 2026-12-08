import {
  decodeSubstrateData,
  extractQuotedOpenIntentAmounts,
} from "../../js/quoter-api.js";
import { chainLabel, usdcAddress, wethAddress } from "./chains.js";
import { NATIVE_TOKEN } from "./constants.js";
import {
  ALPHA_DECIMALS,
  decodeSubtensorData,
  SubtensorOperation,
  type SubtensorData,
} from "./subtensor-data.js";

const USDC_DECIMALS = 6n;
const NATIVE_DECIMALS = 18n;

/** Uniswap V3 fee is hundredths of a bip (3000 = 0.30% = 30 bps). */
export function formatUniswapFeeTier(fee: number): string {
  const bps = fee / 100;
  const pct = fee / 10_000;
  return `${fee} (${pct.toFixed(2)}%, ${bps} bps)`;
}

export type QuoteLogLine = {
  label: string;
  raw: string;
  human: string;
};

export type QuoteLogSummary = {
  route: string;
  label?: string;
  inLines: QuoteLogLine[];
  outLines: QuoteLogLine[];
};

function isQuoteLogDisabled(): boolean {
  const v = process.env.INTENT_QUOTE_LOG?.trim().toLowerCase();
  return v === "0" || v === "false" || v === "off";
}

export function formatUsdc(raw: string | bigint): string {
  const value = Number(BigInt(raw)) / Number(10n ** USDC_DECIMALS);
  return `${value.toLocaleString("en-US", { minimumFractionDigits: 2, maximumFractionDigits: 6 })} USDC`;
}

export function formatNative(raw: string | bigint, symbol = "native"): string {
  const value = Number(BigInt(raw)) / Number(10n ** NATIVE_DECIMALS);
  return `${value.toLocaleString("en-US", { minimumFractionDigits: 6, maximumFractionDigits: 8 })} ${symbol}`;
}

export function formatAlpha(raw: string | bigint, netuid?: number): string {
  const value = Number(BigInt(raw)) / Number(10n ** ALPHA_DECIMALS);
  const suffix = netuid != null ? ` alpha (subnet ${netuid})` : " alpha";
  return `${value.toLocaleString("en-US", { minimumFractionDigits: 6, maximumFractionDigits: 9 })}${suffix}`;
}

function shortAddr(addr: string): string {
  if (addr.length <= 12) return addr;
  return `${addr.slice(0, 6)}…${addr.slice(-4)}`;
}

function isSubnetAsset(address: string | undefined): boolean {
  return typeof address === "string" && address.toLowerCase().startsWith("0x00018080");
}

function isNativeAsset(address: string | undefined): boolean {
  return (
    typeof address === "string" &&
    address.toLowerCase() === NATIVE_TOKEN.toLowerCase()
  );
}

function evmAssetLabel(
  chainId: number,
  address: string | undefined,
): string {
  if (!address) return "unknown";
  if (isSubnetAsset(address)) return "alpha subnet asset";
  if (isNativeAsset(address)) return `native (${chainLabel(chainId)})`;
  try {
    if (address.toLowerCase() === usdcAddress(chainId).toLowerCase()) {
      return "USDC";
    }
    if (address.toLowerCase() === wethAddress(chainId).toLowerCase()) {
      return "wTAO/wETH";
    }
  } catch {
    // chain may not define the token
  }
  return shortAddr(address);
}

function subtensorLine(
  side: "in" | "out",
  data: SubtensorData,
): QuoteLogLine {
  const op =
    data.operationType === SubtensorOperation.TransferTao
      ? "substrate TAO"
      : "alpha stake";
  const amount =
    data.operationType === SubtensorOperation.TransferTao
      ? formatNative(data.amount, "substrate TAO")
      : formatAlpha(data.amount, data.netuid);
  return {
    label: `${side}: ${op}`,
    raw: data.amount.toString(),
    human: `${amount} (netuid=${data.netuid}, hotkey=${shortAddr(data.delegatorHotkey)})`,
  };
}

function tryDecodeSubtensorData(hex: string | undefined): SubtensorData | null {
  if (!hex || hex === "0x" || hex.length <= 2) return null;
  try {
    return decodeSubtensorData(hex);
  } catch {
    try {
      const decoded = decodeSubstrateData(hex);
      return {
        operationType: decoded.operationType as SubtensorOperation,
        netuid: decoded.netuid,
        delegatorHotkey: decoded.delegatorHotkey,
        recipientColdkey: decoded.recipientColdkey,
        amount: BigInt(decoded.amount),
      };
    } catch {
      return null;
    }
  }
}

function previewFromResponse(quoteResponse: unknown): {
  inputs?: Array<{
    amount?: string;
    swap_on_input?: {
      input_amount?: string;
      input_amount_to_swap_from?: string;
      pool_fee?: string;
    };
    subtensorData?: string;
  }>;
  outputs?: Array<{ amount?: string; subtensorData?: string }>;
} | null {
  const preview = (
    quoteResponse as { quotes?: Array<{ preview?: unknown }> } | undefined
  )?.quotes?.[0]?.preview;
  return (preview as ReturnType<typeof previewFromResponse>) ?? null;
}

export function buildOpenIntentQuoteLog(args: {
  originChainId: number;
  destinationChainId: number;
  inputAssetAddress?: string;
  outputAssetAddress?: string;
  inputAmount?: string;
  outputAmount?: string;
  quoteResponse: unknown;
  label?: string;
}): QuoteLogSummary {
  const route = `${chainLabel(args.originChainId)} (${args.originChainId}) → ${chainLabel(args.destinationChainId)} (${args.destinationChainId})`;
  const inLines: QuoteLogLine[] = [];
  const outLines: QuoteLogLine[] = [];

  const inputLabel = evmAssetLabel(args.originChainId, args.inputAssetAddress);
  const outputLabel = evmAssetLabel(
    args.destinationChainId,
    args.outputAssetAddress,
  );

  if (args.inputAmount) {
    const human = isSubnetAsset(args.inputAssetAddress)
      ? formatAlpha(args.inputAmount)
      : inputLabel === "USDC"
        ? formatUsdc(args.inputAmount)
        : inputLabel.startsWith("wTAO")
          ? formatNative(args.inputAmount, "wTAO/wETH")
          : isNativeAsset(args.inputAssetAddress)
            ? formatNative(args.inputAmount, `native (${chainLabel(args.originChainId)})`)
            : `${args.inputAmount} raw (${inputLabel})`;
    inLines.push({
      label: `in: ${inputLabel}`,
      raw: args.inputAmount,
      human,
    });
  }

  const preview = previewFromResponse(args.quoteResponse);
  const inputPreview = preview?.inputs?.[0];
  const outputPreview = preview?.outputs?.[0];

  const inputSubtensor = tryDecodeSubtensorData(inputPreview?.subtensorData);
  if (inputSubtensor) {
    inLines.push(subtensorLine("in", inputSubtensor));
  }

  const swap = inputPreview?.swap_on_input;
  if (swap) {
    const swapFrom = swap.input_amount_to_swap_from ?? inputPreview?.amount;
    if (swapFrom) {
      inLines.push({
        label: "in: native swap leg",
        raw: swapFrom.toString(),
        human: formatNative(swapFrom, "wTAO/wETH/native"),
      });
    }
    if (swap.input_amount) {
      inLines.push({
        label: "in: origin escrow",
        raw: swap.input_amount.toString(),
        human: formatUsdc(swap.input_amount),
      });
    }
    if (swap.pool_fee) {
      inLines.push({
        label: "pool fee",
        raw: swap.pool_fee.toString(),
        human: formatUniswapFeeTier(Number(swap.pool_fee)),
      });
    }
  } else if (inputPreview?.amount && !args.inputAmount) {
    inLines.push({
      label: `in: ${inputLabel}`,
      raw: inputPreview.amount,
      human:
        inputLabel === "USDC"
          ? formatUsdc(inputPreview.amount)
          : `${inputPreview.amount} raw`,
    });
  }

  let openIntentAmounts: ReturnType<typeof extractQuotedOpenIntentAmounts> | null =
    null;
  try {
    openIntentAmounts = extractQuotedOpenIntentAmounts(args.quoteResponse);
  } catch {
    // no swap_on_input path
  }

  if (openIntentAmounts) {
    if (
      !inLines.some((line) => line.label === "in: native swap leg") &&
      openIntentAmounts.swapInputAmount
    ) {
      inLines.push({
        label: "in: native swap leg",
        raw: openIntentAmounts.swapInputAmount,
        human: formatNative(openIntentAmounts.swapInputAmount, "wTAO/wETH/native"),
      });
    }
    if (
      !inLines.some((line) => line.label === "in: origin escrow") &&
      openIntentAmounts.amount
    ) {
      inLines.push({
        label: "in: origin escrow",
        raw: openIntentAmounts.amount,
        human: formatUsdc(openIntentAmounts.amount),
      });
    }
  }

  const primaryOut = args.outputAmount ?? outputPreview?.amount;
  if (primaryOut) {
    const human =
      outputLabel === "USDC"
        ? formatUsdc(primaryOut)
        : outputLabel.startsWith("native")
          ? formatNative(primaryOut, `native (${chainLabel(args.destinationChainId)})`)
          : outputLabel.startsWith("wTAO")
            ? formatNative(primaryOut, "wTAO/wETH")
            : `${primaryOut} raw (${outputLabel})`;
    outLines.push({
      label: `out: ${outputLabel}`,
      raw: primaryOut,
      human,
    });
  }

  const outputSubtensor = tryDecodeSubtensorData(outputPreview?.subtensorData);
  if (outputSubtensor) {
    outLines.push(subtensorLine("out", outputSubtensor));
    if (
      outputSubtensor.operationType === SubtensorOperation.AlphaStake &&
      primaryOut &&
      !outLines.some((line) => line.label.startsWith("out: native"))
    ) {
      outLines.push({
        label: "out: native TAO (quoter outputAmount)",
        raw: primaryOut,
        human: formatNative(primaryOut, "TAO"),
      });
    }
  }

  return { route, label: args.label, inLines, outLines };
}

export function printQuoteLog(summary: QuoteLogSummary): void {
  if (isQuoteLogDisabled()) return;

  const title = summary.label
    ? `[quote] ${summary.label} — ${summary.route}`
    : `[quote] ${summary.route}`;
  console.log(`\n${title}`);
  for (const line of summary.inLines) {
    console.log(`  ${line.label}: ${line.human} (${line.raw} raw)`);
  }
  for (const line of summary.outLines) {
    console.log(`  ${line.label}: ${line.human} (${line.raw} raw)`);
  }
}

export function logOpenIntentQuote(args: {
  originChainId: number;
  destinationChainId: number;
  inputAssetAddress?: string;
  outputAssetAddress?: string;
  inputAmount?: string;
  outputAmount?: string;
  quoteResponse: unknown;
  label?: string;
}): void {
  printQuoteLog(buildOpenIntentQuoteLog(args));
}

export function logCompositeQuote(args: {
  label: string;
  route?: string;
  inLines: QuoteLogLine[];
  outLines: QuoteLogLine[];
}): void {
  if (isQuoteLogDisabled()) return;

  const title = args.route
    ? `[quote] ${args.label} — ${args.route}`
    : `[quote] ${args.label}`;
  console.log(`\n${title}`);
  for (const line of args.inLines) {
    console.log(`  ${line.label}: ${line.human} (${line.raw} raw)`);
  }
  for (const line of args.outLines) {
    console.log(`  ${line.label}: ${line.human} (${line.raw} raw)`);
  }
}

export function logV3SwapQuote(args: {
  label: string;
  chainId: number;
  tokenIn: string;
  tokenOut: string;
  amountIn?: string;
  amountOut?: string;
}): void {
  if (isQuoteLogDisabled()) return;

  const inLabel = evmAssetLabel(args.chainId, args.tokenIn);
  const outLabel = evmAssetLabel(args.chainId, args.tokenOut);
  const inLines: QuoteLogLine[] = [];
  const outLines: QuoteLogLine[] = [];

  if (args.amountIn) {
    inLines.push({
      label: `in: ${inLabel}`,
      raw: args.amountIn,
      human:
        inLabel === "USDC"
          ? formatUsdc(args.amountIn)
          : formatNative(args.amountIn, inLabel),
    });
  }
  if (args.amountOut) {
    outLines.push({
      label: `out: ${outLabel}`,
      raw: args.amountOut,
      human:
        outLabel === "USDC"
          ? formatUsdc(args.amountOut)
          : formatNative(args.amountOut, outLabel),
    });
  }

  logCompositeQuote({
    label: args.label,
    route: `${chainLabel(args.chainId)} V3 swap`,
    inLines,
    outLines,
  });
}
