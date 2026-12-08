import { ethers } from "ethers";
import { FILL_WAIT_MS, FULL_SETTLER_ABI, POLL_INTERVAL_MS } from "./constants.js";
import { CHAIN_NAMES, fullSettlerAddress, rpcUrlForChainId } from "./chains.js";
import { fetchFillTxDetails } from "./fill-intent-tx.js";
import {
  getStoredOpenAnalysis,
  minimalAnalysisFromOpen,
  recordAndLogFillAnalysis,
} from "./intent-analysis.js";
import type { FillOutcome, OpenResult } from "./report.js";

export const ORDER_STATUS_NAMES = [
  "None",
  "Deposited",
  "Claimed",
  "Refunded",
] as const;

export function orderStatusName(status: number): string {
  return ORDER_STATUS_NAMES[status] ?? `Unknown(${status})`;
}

function chainLabel(chainId: number): string {
  const name = CHAIN_NAMES[chainId as keyof typeof CHAIN_NAMES];
  return name ? `${name} (${chainId})` : String(chainId);
}

function wrapSettlerReadError(
  method: "orderStatus" | "fillRecords",
  chainId: number,
  orderId: string,
  err: unknown,
): Error {
  const settler = fullSettlerAddress(chainId);
  const role = method === "orderStatus" ? "origin" : "destination";
  const base =
    `RPC read failed: ${method}(${orderId.slice(0, 10)}…) on ${role} ` +
    `${chainLabel(chainId)} settler ${settler}`;
  const detail = err instanceof Error ? err.message : String(err);
  const hint =
    " Usually a flaky or wrong RPC URL for that chain (not an on-chain revert). " +
    `Check ${method === "orderStatus" ? "origin" : "destination"} RPC env for chain ${chainId}.`;
  return new Error(`${base}: ${detail}.${hint}`);
}

export async function fillRecord(
  destinationChainId: number,
  orderId: string,
): Promise<string> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(destinationChainId));
  const settler = new ethers.Contract(
    fullSettlerAddress(destinationChainId),
    FULL_SETTLER_ABI,
    provider,
  );
  try {
    return String(await settler.fillRecords(orderId));
  } catch (err) {
    throw wrapSettlerReadError("fillRecords", destinationChainId, orderId, err);
  }
}

export type RefundCheckSnapshot = {
  originStatus: number;
  destinationFillRecord: string;
  destinationFilled: boolean;
};

export async function refundCheckSnapshot(
  originChainId: number,
  destinationChainId: number,
  orderId: string,
): Promise<RefundCheckSnapshot> {
  const originStatus = await orderStatus(originChainId, orderId);
  const destinationFillRecord = await fillRecord(destinationChainId, orderId);
  return {
    originStatus,
    destinationFillRecord,
    destinationFilled: destinationFillRecord !== ethers.ZeroHash,
  };
}

export async function isFilled(
  destinationChainId: number,
  orderId: string,
): Promise<boolean> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(destinationChainId));
  const settler = new ethers.Contract(
    fullSettlerAddress(destinationChainId),
    FULL_SETTLER_ABI,
    provider,
  );
  const record = await settler.fillRecords(orderId);
  return record !== ethers.ZeroHash;
}

export async function orderStatus(
  originChainId: number,
  orderId: string,
): Promise<number> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(originChainId));
  const settler = new ethers.Contract(
    fullSettlerAddress(originChainId),
    FULL_SETTLER_ABI,
    provider,
  );
  try {
    return Number(await settler.orderStatus(orderId));
  } catch (err) {
    throw wrapSettlerReadError("orderStatus", originChainId, orderId, err);
  }
}

/** Poll until origin orderStatus is Deposited (1); some RPCs lag right after broadcast. */
export async function waitForDeposited(
  originChainId: number,
  orderId: string,
  timeoutMs: number = 30_000,
  pollMs: number = 2_000,
): Promise<number> {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const status = await orderStatus(originChainId, orderId);
    if (status === 1) return status;
    await sleep(pollMs);
  }
  return orderStatus(originChainId, orderId);
}

async function enrichFillOutcome(open: OpenResult, base: FillOutcome): Promise<FillOutcome> {
  if (!base.filled) return base;

  try {
    const hintSec = Math.floor(open.openedAtMs / 1000);
    const fillDetails = await fetchFillTxDetails(
      open.destinationChainId,
      open.orderId,
      {
        hintTimestampSec: hintSec,
        openBlock: open.openBlock,
        originChainId: open.originChainId,
      },
    );
    if (!fillDetails) return base;

    const stored = getStoredOpenAnalysis(open.orderId);
    const openRecord = stored ?? minimalAnalysisFromOpen(open);
    const filledRecord = await recordAndLogFillAnalysis(openRecord, fillDetails);

    return {
      ...base,
      fillTxHash: filledRecord.fillTxHash,
      fillSolver: filledRecord.fillSolver,
      destSwapUsdcSpentRaw: filledRecord.destSwapUsdcSpentRaw,
      slippageUsdc: filledRecord.slippageUsdc,
      slippagePct: filledRecord.slippagePct,
    };
  } catch (err) {
    const msg = err instanceof Error ? err.message : String(err);
    console.warn(
      `[intent-analysis] fill enrichment failed for orderId=${open.orderId.slice(0, 10)}…: ${msg}`,
    );
    return base;
  }
}

export async function waitForFill(
  open: OpenResult,
  timeoutMs: number = FILL_WAIT_MS,
): Promise<FillOutcome> {
  const start = Date.now();
  while (Date.now() - start < timeoutMs) {
    const filled = await isFilled(open.destinationChainId, open.orderId);
    const status = await orderStatus(open.originChainId, open.orderId);
    if (filled) {
      return enrichFillOutcome(open, {
        ...open,
        filled: true,
        elapsedMs: Date.now() - start,
        orderStatus: status,
      });
    }
    await sleep(POLL_INTERVAL_MS);
  }
  const status = await orderStatus(open.originChainId, open.orderId);
  return {
    ...open,
    filled: false,
    elapsedMs: Date.now() - start,
    orderStatus: status,
  };
}

function fillWaitDeadlineMs(opens: OpenResult[], timeoutMs: number): number {
  const lastOpenedAtMs = Math.max(...opens.map((open) => open.openedAtMs));
  return lastOpenedAtMs + timeoutMs;
}

export async function waitForFills(
  opens: OpenResult[],
  timeoutMs: number = FILL_WAIT_MS,
): Promise<FillOutcome[]> {
  if (opens.length === 0) return [];

  const deadlineMs = fillWaitDeadlineMs(opens, timeoutMs);
  const pending = new Map(
    opens.map((open) => [`${open.originChainId}:${open.orderId}`, open] as const),
  );
  const results = new Map<string, FillOutcome>();

  console.log(
    `Waiting for ${opens.length} fill(s) until ${new Date(deadlineMs).toISOString()} (${timeoutMs / 1000}s after last open)`,
  );
  for (const open of opens) {
    console.log(
      `  ${open.originChainId} -> ${open.destinationChainId} orderId=${open.orderId.slice(0, 10)}…`,
    );
  }

  while (pending.size > 0 && Date.now() < deadlineMs) {
    await Promise.all(
      [...pending.entries()].map(async ([key, open]) => {
        const filled = await isFilled(open.destinationChainId, open.orderId);
        if (!filled) return;
        const status = await orderStatus(open.originChainId, open.orderId);
        const outcome = await enrichFillOutcome(open, {
          ...open,
          filled: true,
          elapsedMs: Date.now() - open.openedAtMs,
          orderStatus: status,
        });
        results.set(key, outcome);
        pending.delete(key);
      }),
    );
    if (pending.size > 0) {
      await sleep(POLL_INTERVAL_MS);
    }
  }

  await Promise.all(
    [...pending.entries()].map(async ([key, open]) => {
      const status = await orderStatus(open.originChainId, open.orderId);
      results.set(key, {
        ...open,
        filled: false,
        elapsedMs: Date.now() - open.openedAtMs,
        orderStatus: status,
      });
    }),
  );

  return opens.map((open) => results.get(`${open.originChainId}:${open.orderId}`)!);
}

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}
