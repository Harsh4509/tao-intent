import fs from "node:fs";
import path from "node:path";
import { ethers } from "ethers";
import { extractQuotedOpenIntentAmounts } from "../../js/quoter-api.js";
import {
  chainLabel,
  defaultPoolFee,
  fullSettlerAddress,
  rpcUrlForChainId,
  usdcAddress,
  wethAddress,
} from "./chains.js";
import {
  FULL_SETTLER_ABI,
  NATIVE_TOKEN,
  SUBTENSOR_MAINNET,
  TAO,
  taoUsdPrice,
} from "./constants.js";
import { getRepoRoot } from "./env.js";
import { quoteV3SwapOutputUsdc } from "./quote.js";
import type { DecodedFillTx } from "./fill-intent-tx.js";
import type { OpenResult } from "./report.js";

const USDC_DECIMALS = 6n;
const ANALYSIS_LOG_PREFIX = "INTENT_ANALYSIS_JSON=";

const openAnalysisByOrderId = new Map<string, IntentAnalysisRecord>();

export type IntentAnalysisRecord = {
  phase: "open" | "fill";
  label?: string;
  orderId: string;
  openTxHash: string;
  fillTxHash?: string;
  originChainId: number;
  destinationChainId: number;
  openedAtMs: number;
  filledAtMs?: number;
  inputAsset?: string;
  outputAsset?: string;
  inputAmountGrossRaw?: string;
  originEscrowUsdcRaw?: string;
  outputAmountRaw?: string;
  destUsdcQuotedRaw?: string;
  destUsdcV3SpotRaw?: string;
  originUsdcHuman?: number;
  destUsdcHuman?: number;
  slippageUsdc?: number;
  slippagePct?: number;
  protocolFeeBps?: number;
  taoUsdUsed?: number;
  fillSolver?: string;
  destSwapInputToken?: string;
  destSwapInputAmountMaxRaw?: string;
  destSwapUsdcSpentRaw?: string;
  destFillMsgValueWei?: string;
};

export type BuildIntentAnalysisParams = {
  label?: string;
  originChainId: number;
  destinationChainId: number;
  inputAssetAddress?: string;
  outputAssetAddress?: string;
  inputAmountGross?: string;
  outputAmount: string;
  quoteResponse?: unknown;
  openIntentAmounts?: {
    amount?: string;
    swapInputAmount?: string;
  } | null;
  originEscrowUsdcRaw?: string;
};

function isSubnetAsset(address: string | undefined): boolean {
  return typeof address === "string" && address.toLowerCase().startsWith("0x00018080");
}

function isNativeAsset(address: string | undefined): boolean {
  return (
    typeof address === "string" &&
    address.toLowerCase() === NATIVE_TOKEN.toLowerCase()
  );
}

function isUsdcAsset(chainId: number, address: string | undefined): boolean {
  if (!address) return false;
  return address.toLowerCase() === usdcAddress(chainId).toLowerCase();
}

function rawToUsdcHuman(raw: string | undefined): number | undefined {
  if (!raw) return undefined;
  return Number(BigInt(raw)) / Number(10n ** USDC_DECIMALS);
}

function usdcRawFromTaoWei(outputWei: string, taoUsd: number): string {
  const wei = BigInt(outputWei);
  const usdMicro = BigInt(Math.round(taoUsd * 1_000_000));
  return ((wei * usdMicro) / 10n ** 18n).toString();
}

async function readProtocolFeeBps(originChainId: number): Promise<number | undefined> {
  try {
    const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(originChainId));
    const settler = new ethers.Contract(
      fullSettlerAddress(originChainId),
      FULL_SETTLER_ABI,
      provider,
    );
    return Number(await settler.protocolFeeBps());
  } catch {
    return undefined;
  }
}

function originEscrowFromQuote(
  params: BuildIntentAnalysisParams,
): string | undefined {
  if (params.originEscrowUsdcRaw) return params.originEscrowUsdcRaw;
  if (params.openIntentAmounts?.amount) return params.openIntentAmounts.amount;
  if (params.quoteResponse) {
    try {
      const extracted = extractQuotedOpenIntentAmounts(params.quoteResponse);
      if (extracted?.amount) return extracted.amount;
    } catch {
      // no swap_on_input
    }
    const preview = (
      params.quoteResponse as { quotes?: Array<{ preview?: unknown }> }
    )?.quotes?.[0]?.preview as
      | { inputs?: Array<{ amount?: string; swap_on_input?: { input_amount?: string } }> }
      | undefined;
    const swap = preview?.inputs?.[0]?.swap_on_input;
    if (swap?.input_amount) return swap.input_amount;
    if (preview?.inputs?.[0]?.amount) return preview.inputs[0].amount;
  }
  if (
    params.inputAmountGross &&
    isUsdcAsset(params.originChainId, params.inputAssetAddress)
  ) {
    return params.inputAmountGross;
  }
  return undefined;
}

function isSubtensorChain(chainId: number): boolean {
  return chainId === TAO || chainId === SUBTENSOR_MAINNET;
}

function isWethAsset(chainId: number, address: string | undefined): boolean {
  if (!address) return false;
  try {
    return address.toLowerCase() === wethAddress(chainId).toLowerCase();
  } catch {
    return false;
  }
}

export function destUsdcQuotedRaw(
  params: BuildIntentAnalysisParams,
  taoUsd: number,
): string | undefined {
  const outAsset = params.outputAssetAddress;
  const outAmount = params.outputAmount;
  if (isUsdcAsset(params.destinationChainId, outAsset)) {
    return outAmount;
  }
  if (isNativeAsset(outAsset) || isWethAsset(params.destinationChainId, outAsset)) {
    if (!isSubtensorChain(params.destinationChainId)) return undefined;
    return usdcRawFromTaoWei(outAmount, taoUsd);
  }
  if (isSubnetAsset(outAsset)) {
    return usdcRawFromTaoWei(outAmount, taoUsd);
  }
  return undefined;
}

function destUsdcV3SpotRaw(params: BuildIntentAnalysisParams): string | undefined {
  const outAsset = params.outputAssetAddress;
  const outAmount = params.outputAmount;
  const dest = params.destinationChainId;

  if (isUsdcAsset(dest, outAsset)) return outAmount;

  const isWethOrNative =
    isNativeAsset(outAsset) || isWethAsset(dest, outAsset);
  if (!isWethOrNative) return undefined;

  try {
    return quoteV3SwapOutputUsdc({
      chainId: dest,
      rpcUrl: rpcUrlForChainId(dest),
      amountInWei: outAmount,
      poolFee: defaultPoolFee(dest),
      quiet: true,
    });
  } catch {
    return undefined;
  }
}

function computeSlippage(
  originRaw: string | undefined,
  destRaw: string | undefined,
): { slippageUsdc?: number; slippagePct?: number } {
  const origin = rawToUsdcHuman(originRaw);
  const dest = rawToUsdcHuman(destRaw);
  if (origin === undefined || dest === undefined) return {};
  const slippageUsdc = origin - dest;
  const slippagePct = origin > 0 ? (slippageUsdc / origin) * 100 : undefined;
  return { slippageUsdc, slippagePct };
}

export async function buildIntentAnalysisRecord(
  params: BuildIntentAnalysisParams,
  phase: "open" | "fill" = "open",
): Promise<IntentAnalysisRecord> {
  const taoUsd = taoUsdPrice();
  const originEscrowUsdcRaw = originEscrowFromQuote(params);
  const destQuoted = destUsdcQuotedRaw(params, taoUsd);
  const destV3 = destUsdcV3SpotRaw(params);
  const destUsdcRaw =
    destV3 ??
    destQuoted ??
    (isUsdcAsset(params.destinationChainId, params.outputAssetAddress)
      ? params.outputAmount
      : undefined);

  const originBasis =
    originEscrowUsdcRaw ??
    (isUsdcAsset(params.originChainId, params.inputAssetAddress)
      ? params.inputAmountGross
      : undefined);

  const { slippageUsdc, slippagePct } = computeSlippage(originBasis, destUsdcRaw);
  const protocolFeeBps = await readProtocolFeeBps(params.originChainId);

  return {
    phase,
    label: params.label,
    orderId: "",
    openTxHash: "",
    originChainId: params.originChainId,
    destinationChainId: params.destinationChainId,
    openedAtMs: 0,
    inputAsset: params.inputAssetAddress,
    outputAsset: params.outputAssetAddress,
    inputAmountGrossRaw: params.inputAmountGross,
    originEscrowUsdcRaw: originBasis,
    outputAmountRaw: params.outputAmount,
    destUsdcQuotedRaw: destQuoted,
    destUsdcV3SpotRaw: destV3,
    originUsdcHuman: rawToUsdcHuman(originBasis),
    destUsdcHuman: rawToUsdcHuman(destUsdcRaw),
    slippageUsdc,
    slippagePct,
    protocolFeeBps,
    taoUsdUsed: taoUsd,
  };
}

export function mergeOpenIntoAnalysis(
  record: IntentAnalysisRecord,
  open: OpenResult,
): IntentAnalysisRecord {
  return {
    ...record,
    label: record.label ?? open.label,
    orderId: open.orderId,
    openTxHash: open.txHash,
    openedAtMs: open.openedAtMs,
    originChainId: open.originChainId,
    destinationChainId: open.destinationChainId,
  };
}

export function mergeFillIntoAnalysis(
  record: IntentAnalysisRecord,
  fill: DecodedFillTx,
  filledAtMs?: number,
): IntentAnalysisRecord {
  const merged: IntentAnalysisRecord = {
    ...record,
    phase: "fill",
    fillTxHash: fill.fillTxHash,
    filledAtMs,
    fillSolver: fill.solver,
    destSwapInputToken: fill.swapInputToken,
    destSwapInputAmountMaxRaw: fill.swapInputAmountMaxRaw,
    destSwapUsdcSpentRaw: fill.swapUsdcSpentRaw,
    destFillMsgValueWei: fill.msgValueWei,
  };

  if (
    fill.swapUsdcSpentRaw &&
    record.originEscrowUsdcRaw &&
    isUsdcAsset(record.destinationChainId, fill.swapInputToken)
  ) {
    const { slippageUsdc, slippagePct } = computeSlippage(
      record.originEscrowUsdcRaw,
      fill.swapUsdcSpentRaw,
    );
    merged.slippageUsdc = slippageUsdc;
    merged.slippagePct = slippagePct;
    merged.destUsdcHuman = rawToUsdcHuman(fill.swapUsdcSpentRaw);
  }

  return merged;
}

export function isIntentAnalysisLoggingEnabled(): boolean {
  const v = process.env.INTENT_ANALYSIS_LOG?.trim().toLowerCase();
  if (v === "0" || v === "false" || v === "off") return false;
  return true;
}

export function logIntentAnalysis(record: IntentAnalysisRecord): void {
  if (!isIntentAnalysisLoggingEnabled()) return;
  const line = JSON.stringify(record);
  console.log(`${ANALYSIS_LOG_PREFIX}${line}`);
}

export function appendIntentAnalysisJsonl(record: IntentAnalysisRecord): void {
  if (!isIntentAnalysisLoggingEnabled()) return;
  const outDir = path.join(getRepoRoot(), "script/testing/output");
  fs.mkdirSync(outDir, { recursive: true });
  const file = path.join(outDir, "intent-analysis.jsonl");
  fs.appendFileSync(file, `${JSON.stringify(record)}\n`, "utf8");
}

export function printIntentAnalysisSummary(record: IntentAnalysisRecord): void {
  if (!isIntentAnalysisLoggingEnabled()) return;
  const route = `${chainLabel(record.originChainId)} → ${chainLabel(record.destinationChainId)}`;
  const slip =
    record.slippageUsdc != null && record.slippagePct != null
      ? `${record.slippageUsdc.toFixed(2)} USDC (${record.slippagePct.toFixed(2)}%)`
      : "n/a";
  console.log(
    `[intent-analysis] ${record.phase} ${record.label ?? ""} ${route} orderId=${record.orderId.slice(0, 10)}… ` +
      `origin=${record.originUsdcHuman?.toFixed(2) ?? "?"} dest=${record.destUsdcHuman?.toFixed(2) ?? "?"} USDC slip=${slip}`,
  );
  if (record.fillTxHash) {
    const swap =
      record.destSwapUsdcSpentRaw != null
        ? ` swapSpent=${rawToUsdcHuman(record.destSwapUsdcSpentRaw)?.toFixed(2)} USDC`
        : "";
    console.log(
      `  fillTx=${record.fillTxHash.slice(0, 10)}… solver=${record.fillSolver?.slice(0, 10) ?? "?"}…${swap}`,
    );
  }
}

export async function recordAndLogOpenAnalysis(
  params: BuildIntentAnalysisParams,
  open: OpenResult,
): Promise<IntentAnalysisRecord> {
  const base = await buildIntentAnalysisRecord(params, "open");
  const record = mergeOpenIntoAnalysis(base, open);
  openAnalysisByOrderId.set(record.orderId.toLowerCase(), record);
  logIntentAnalysis(record);
  appendIntentAnalysisJsonl(record);
  printIntentAnalysisSummary(record);
  return record;
}

export function getStoredOpenAnalysis(orderId: string): IntentAnalysisRecord | undefined {
  return openAnalysisByOrderId.get(orderId.toLowerCase());
}

export function minimalAnalysisFromOpen(open: OpenResult): IntentAnalysisRecord {
  return {
    phase: "open",
    label: open.label,
    orderId: open.orderId,
    openTxHash: open.txHash,
    originChainId: open.originChainId,
    destinationChainId: open.destinationChainId,
    openedAtMs: open.openedAtMs,
  };
}

export async function recordAndLogFillAnalysis(
  openRecord: IntentAnalysisRecord,
  fill: DecodedFillTx,
): Promise<IntentAnalysisRecord> {
  const record = mergeFillIntoAnalysis(openRecord, fill, Date.now());
  logIntentAnalysis(record);
  appendIntentAnalysisJsonl(record);
  printIntentAnalysisSummary(record);
  return record;
}
