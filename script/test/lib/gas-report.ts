import fs from "node:fs";
import path from "node:path";
import { ethers } from "ethers";
import { chainLabel, rpcUrlForChainId } from "./chains.js";
import { getRepoRoot } from "./env.js";
import { findIntentFilledLog } from "./fill-intent-tx.js";

export type GasBenchmarkRow = {
  case: string;
  scenario: string;
  originChainId: number;
  destinationChainId: number;
  originInput: string;
  swapOnOpen: boolean;
  swapOnFill: boolean;
  openGasUsed?: bigint;
  openTxHash?: string;
  fillGasUsed?: bigint;
  fillTxHash?: string;
  filled: boolean;
  error?: string;
};

export type FillMatchCriteria = {
  orderId: string;
  hintTimestampSec?: number;
  openBlock?: number;
  originChainId?: number;
};

export async function getTxGasUsed(
  chainId: number,
  txHash: string,
): Promise<{ gasUsed: bigint; blockNumber: number }> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(chainId));
  const receipt = await provider.getTransactionReceipt(txHash);
  if (!receipt) {
    throw new Error(`No receipt for tx ${txHash} on chain ${chainId}`);
  }
  if (receipt.status !== 1) {
    throw new Error(`Tx ${txHash} reverted on chain ${chainId}`);
  }
  return { gasUsed: receipt.gasUsed, blockNumber: receipt.blockNumber };
}

export async function findFillReceipt(
  destinationChainId: number,
  criteria: FillMatchCriteria,
): Promise<{ txHash: string; gasUsed: bigint; blockNumber: number }> {
  const sameChainOpen =
    criteria.originChainId !== undefined &&
    criteria.originChainId === destinationChainId;
  const found = await findIntentFilledLog(destinationChainId, criteria.orderId, {
    hintTimestampSec: criteria.hintTimestampSec,
    openBlock: criteria.openBlock,
    sameChainOpen,
  });
  if (!found) {
    throw new Error(
      `IntentFilled log not found for orderId ${criteria.orderId} on ${chainLabel(destinationChainId)}`,
    );
  }

  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(destinationChainId));
  const receipt = await provider.getTransactionReceipt(found.txHash);
  if (!receipt || receipt.status !== 1) {
    throw new Error(`Fill tx ${found.txHash} reverted`);
  }
  return {
    txHash: found.txHash,
    gasUsed: receipt.gasUsed,
    blockNumber: receipt.blockNumber,
  };
}

function formatGas(gas?: bigint): string {
  return gas === undefined ? "—" : gas.toString();
}

function formatBool(value: boolean): string {
  return value ? "Yes" : "No";
}

function shortenHash(hash?: string): string {
  if (!hash) return "—";
  return `${hash.slice(0, 10)}…`;
}

export function printGasReportTables(rows: GasBenchmarkRow[]): void {
  console.log("\n=== Open gas ===");
  console.log(
    "Case | Scenario | Origin → Dest | Origin input | Swap on open | Open gas | Open tx",
  );
  for (const row of rows) {
    const pair = `${row.originChainId}→${row.destinationChainId}`;
    console.log(
      `${row.case} | ${row.scenario} | ${pair} | ${row.originInput} | ${formatBool(row.swapOnOpen)} | ${formatGas(row.openGasUsed)} | ${shortenHash(row.openTxHash)}`,
    );
  }

  console.log("\n=== Fill gas ===");
  console.log("Case | Scenario | Dest chain | Swap on fill | Fill gas | Fill tx");
  for (const row of rows) {
    console.log(
      `${row.case} | ${row.scenario} | ${row.destinationChainId} | ${formatBool(row.swapOnFill)} | ${formatGas(row.fillGasUsed)} | ${shortenHash(row.fillTxHash)}`,
    );
  }

  const failed = rows.filter((r) => !r.filled || r.error);
  if (failed.length > 0) {
    console.log(`\n${failed.length} case(s) incomplete or failed:`);
    for (const row of failed) {
      console.log(`  ${row.case}: ${row.error ?? "not filled"}`);
    }
  }
}

export function writeGasReportMarkdown(rows: GasBenchmarkRow[]): string {
  const date = new Date().toISOString().slice(0, 10);
  const lines: string[] = [
    `# Scenario gas results — ${date}`,
    "",
    "Live testnet benchmark: open and fill gas from transaction receipts.",
    "",
    "## Open gas",
    "",
    "| Case | Scenario | Origin → Dest | Origin input | Swap on open | Open gas | Open tx |",
    "|------|----------|---------------|--------------|--------------|----------|---------|",
  ];

  for (const row of rows) {
    const pair = `${row.originChainId}→${row.destinationChainId}`;
    lines.push(
      `| ${row.case} | ${row.scenario} | ${pair} | ${row.originInput} | ${formatBool(row.swapOnOpen)} | ${formatGas(row.openGasUsed)} | ${row.openTxHash ?? "—"} |`,
    );
  }

  lines.push("", "## Fill gas", "");
  lines.push(
    "| Case | Scenario | Dest chain | Swap on fill | Fill gas | Fill tx |",
    "|------|----------|------------|--------------|----------|---------|",
  );

  for (const row of rows) {
    lines.push(
      `| ${row.case} | ${row.scenario} | ${row.destinationChainId} | ${formatBool(row.swapOnFill)} | ${formatGas(row.fillGasUsed)} | ${row.fillTxHash ?? "—"} |`,
    );
  }

  const failed = rows.filter((r) => !r.filled || r.error);
  if (failed.length > 0) {
    lines.push("", "## Failures", "");
    for (const row of failed) {
      lines.push(`- **${row.case}**: ${row.error ?? "not filled"}`);
    }
  }

  const content = lines.join("\n") + "\n";
  const outDir = path.join(getRepoRoot(), "script/testing/output");
  fs.mkdirSync(outDir, { recursive: true });
  const outPath = path.join(outDir, `scenario-gas-results-${date}.md`);
  fs.writeFileSync(outPath, content, "utf8");
  console.log(`\nWrote ${outPath}`);
  return outPath;
}
