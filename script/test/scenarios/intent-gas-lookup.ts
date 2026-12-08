/**
 * Look up open + fill gas for existing intent transactions.
 *
 * Usage:
 *   npm run intent-gas-lookup -- --cases path/to/cases.json
 *   npm run intent-gas-lookup -- --cases '[{"label":"P35","openTx":"0x…","orderId":"0x…","originChainId":945,"destinationChainId":11155111}]'
 *
 * Each case:
 *   label              — identifier for the row
 *   openTx             — open transaction hash (origin chain)
 *   orderId            — bytes32 order id
 *   originChainId      — chain id where the intent was opened
 *   destinationChainId — chain id where the intent was filled
 */
import fs from "node:fs";
import path from "node:path";
import { getRepoRoot, loadDotEnv } from "../lib/env.js";
import { chainLabel } from "../lib/chains.js";
import {
  findFillReceipt,
  getTxGasUsed,
} from "../lib/gas-report.js";

export type IntentGasCase = {
  label: string;
  openTx: string;
  orderId: string;
  originChainId: number;
  destinationChainId: number;
  fillTx?: string;
};

export type IntentGasResult = IntentGasCase & {
  openGasUsed?: bigint;
  fillGasUsed?: bigint;
  fillTxHash?: string;
  error?: string;
};

function parseCasesArg(raw: string): IntentGasCase[] {
  const trimmed = raw.trim();
  if (trimmed.startsWith("[")) {
    return parseCasesJson(trimmed);
  }
  if (!fs.existsSync(raw)) {
    throw new Error(`Cases file not found: ${raw}`);
  }
  return parseCasesJson(fs.readFileSync(raw, "utf8"));
}

function parseCasesJson(content: string): IntentGasCase[] {
  const parsed = JSON.parse(content) as unknown;
  if (!Array.isArray(parsed) || parsed.length === 0) {
    throw new Error("Cases must be a non-empty JSON array");
  }

  return parsed.map((item, index) => {
    if (typeof item !== "object" || item === null) {
      throw new Error(`Case ${index}: expected an object`);
    }
    const row = item as Record<string, unknown>;
    const label = String(row.label ?? "").trim();
    const openTx = String(row.openTx ?? "").trim();
    const orderId = String(row.orderId ?? "").trim();
    const originChainId = Number(row.originChainId);
    const destinationChainId = Number(row.destinationChainId);
    const fillTx = row.fillTx === undefined ? undefined : String(row.fillTx).trim();

    if (!label) throw new Error(`Case ${index}: missing label`);
    if (!openTx.startsWith("0x")) throw new Error(`Case ${index} (${label}): invalid openTx`);
    if (!orderId.startsWith("0x") || orderId.length !== 66) {
      throw new Error(`Case ${index} (${label}): invalid orderId (expected 32-byte hex)`);
    }
    if (fillTx !== undefined && !fillTx.startsWith("0x")) {
      throw new Error(`Case ${index} (${label}): invalid fillTx`);
    }
    if (!Number.isInteger(originChainId) || originChainId <= 0) {
      throw new Error(`Case ${index} (${label}): invalid originChainId`);
    }
    if (!Number.isInteger(destinationChainId) || destinationChainId <= 0) {
      throw new Error(`Case ${index} (${label}): invalid destinationChainId`);
    }

    return { label, openTx, orderId, originChainId, destinationChainId, fillTx };
  });
}

function parseArgs(argv: string[]): IntentGasCase[] {
  const casesIdx = argv.indexOf("--cases");
  if (casesIdx === -1 || casesIdx === argv.length - 1) {
    throw new Error(
      "Usage: intent-gas-lookup --cases <path-to-cases.json|inline-json>",
    );
  }
  return parseCasesArg(argv[casesIdx + 1]!);
}

function formatGas(gas?: bigint): string {
  return gas === undefined ? "—" : gas.toString();
}

function shortenHash(hash?: string): string {
  if (!hash) return "—";
  return `${hash.slice(0, 10)}…${hash.slice(-6)}`;
}

export function printIntentGasTable(rows: IntentGasResult[]): void {
  const header =
    "Label | Origin → Dest | Open gas | Fill gas | Total gas | Open tx | Fill tx | Error";
  const separator = "-".repeat(header.length);
  console.log(`\n${header}`);
  console.log(separator);

  for (const row of rows) {
    const route = `${chainLabel(row.originChainId)} → ${chainLabel(row.destinationChainId)}`;
    const total =
      row.openGasUsed !== undefined && row.fillGasUsed !== undefined
        ? (row.openGasUsed + row.fillGasUsed).toString()
        : "—";

    console.log(
      [
        row.label,
        route,
        formatGas(row.openGasUsed),
        formatGas(row.fillGasUsed),
        total,
        shortenHash(row.openTx),
        shortenHash(row.fillTxHash),
        row.error ?? "",
      ].join(" | "),
    );
  }
}

function csvEscape(value: string): string {
  if (value.includes(",") || value.includes('"') || value.includes("\n")) {
    return `"${value.replace(/"/g, '""')}"`;
  }
  return value;
}

export function writeIntentGasCsv(rows: IntentGasResult[], outPath: string): void {
  fs.mkdirSync(path.dirname(outPath), { recursive: true });
  const headers = [
    "label",
    "originChainId",
    "destinationChainId",
    "route",
    "openGasUsed",
    "fillGasUsed",
    "totalGasUsed",
    "openTx",
    "fillTx",
    "orderId",
    "error",
  ];
  const lines = [headers.join(",")];

  for (const row of rows) {
    const route = `${chainLabel(row.originChainId)} → ${chainLabel(row.destinationChainId)}`;
    const total =
      row.openGasUsed !== undefined && row.fillGasUsed !== undefined
        ? (row.openGasUsed + row.fillGasUsed).toString()
        : "";
    lines.push(
      [
        csvEscape(row.label),
        row.originChainId,
        row.destinationChainId,
        csvEscape(route),
        row.openGasUsed?.toString() ?? "",
        row.fillGasUsed?.toString() ?? "",
        total,
        row.openTx,
        row.fillTxHash ?? "",
        row.orderId,
        csvEscape(row.error ?? ""),
      ].join(","),
    );
  }

  fs.writeFileSync(outPath, lines.join("\n") + "\n", "utf8");
  console.log(`\nWrote ${outPath}`);
}

export function printIntentGasMarkdown(rows: IntentGasResult[]): void {
  console.log("\n| Label | Origin → Dest | Open gas | Fill gas | Total gas | Open tx | Fill tx | Error |");
  console.log("|-------|---------------|----------|----------|-----------|---------|---------|-------|");
  for (const row of rows) {
    const route = `${chainLabel(row.originChainId)} → ${chainLabel(row.destinationChainId)}`;
    const total =
      row.openGasUsed !== undefined && row.fillGasUsed !== undefined
        ? (row.openGasUsed + row.fillGasUsed).toString()
        : "—";
    console.log(
      `| ${row.label} | ${route} | ${formatGas(row.openGasUsed)} | ${formatGas(row.fillGasUsed)} | ${total} | ${row.openTx} | ${row.fillTxHash ?? "—"} | ${row.error ?? ""} |`,
    );
  }
}

export async function lookupIntentGas(caseDef: IntentGasCase): Promise<IntentGasResult> {
  const result: IntentGasResult = { ...caseDef };

  try {
    const open = await getTxGasUsed(caseDef.originChainId, caseDef.openTx);
    result.openGasUsed = open.gasUsed;

    if (caseDef.fillTx) {
      const fill = await getTxGasUsed(caseDef.destinationChainId, caseDef.fillTx);
      result.fillGasUsed = fill.gasUsed;
      result.fillTxHash = caseDef.fillTx;
    } else {
      const fill = await findFillReceipt(caseDef.destinationChainId, {
        orderId: caseDef.orderId,
        originChainId: caseDef.originChainId,
      });
      result.fillGasUsed = fill.gasUsed;
      result.fillTxHash = fill.txHash;
    }
  } catch (err) {
    result.error = err instanceof Error ? err.message : String(err);
  }

  return result;
}

export async function lookupIntentGasCases(cases: IntentGasCase[]): Promise<IntentGasResult[]> {
  const results: IntentGasResult[] = [];
  for (const caseDef of cases) {
    console.log(`Looking up ${caseDef.label}…`);
    results.push(await lookupIntentGas(caseDef));
  }
  return results;
}

export function resolveIntentGasCsvPath(
  argv: string[],
  repoRoot: string,
  now: Date = new Date(),
): string | undefined {
  const csvIdx = argv.indexOf("--csv");
  if (csvIdx === -1) return undefined;
  let out: string;
  if (csvIdx < argv.length - 1 && !argv[csvIdx + 1]!.startsWith("--")) {
    out = argv[csvIdx + 1]!;
  } else {
    const date = now.toISOString().slice(0, 10);
    out = path.join("script/testing/output", `intent-gas-lookup-${date}.csv`);
  }
  return path.isAbsolute(out) ? out : path.join(repoRoot, out);
}

async function main(): Promise<void> {
  loadDotEnv();
  const argv = process.argv.slice(2);
  const cases = parseArgs(argv);
  const markdown = argv.includes("--markdown");
  const csvPath = resolveIntentGasCsvPath(argv, getRepoRoot());

  const rows = await lookupIntentGasCases(cases);
  if (markdown) {
    printIntentGasMarkdown(rows);
  } else {
    printIntentGasTable(rows);
  }

  if (csvPath) {
    writeIntentGasCsv(rows, csvPath);
  }

  const failed = rows.filter((r) => r.error);
  if (failed.length > 0) {
    process.exitCode = 1;
  }
}

const invokedDirectly = process.argv[1]?.includes("intent-gas-lookup");
if (invokedDirectly) {
  main().catch((err) => {
    console.error(err instanceof Error ? err.message : err);
    process.exit(1);
  });
}
