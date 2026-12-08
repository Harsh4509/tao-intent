#!/usr/bin/env node
/**
 * Compare forge-built settler ABIs between two out/ directories and notify Slack on changes.
 *
 * Env:
 *   BEFORE_OUT_DIR  — forge out/ from pre-merge build (required)
 *   AFTER_OUT_DIR   — forge out/ from post-merge build (required)
 *   SLACK_WEBHOOK_URL — optional; if unset, prints diff to stdout only
 *   GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_EVENT_BEFORE — optional context for Slack
 */

import axios from "axios";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

type AbiInput = { name?: string; type: string; internalType?: string; components?: AbiInput[] };
type AbiEntry = {
  type: string;
  name?: string;
  inputs?: AbiInput[];
  outputs?: AbiInput[];
  stateMutability?: string;
  anonymous?: boolean;
};

type ContractDiff = {
  contract: string;
  added: string[];
  removed: string[];
  changed: string[];
};

const SCRIPT_DIR = fileURLToPath(new URL(".", import.meta.url));
const CONTRACTS: string[] = JSON.parse(
  readFileSync(join(SCRIPT_DIR, "settler-abi-contracts.json"), "utf8"),
).contracts;

const BEFORE_OUT_DIR = requireEnv("BEFORE_OUT_DIR");
const AFTER_OUT_DIR = requireEnv("AFTER_OUT_DIR");
const SLACK_WEBHOOK_URL = process.env.SLACK_WEBHOOK_URL ?? "";
const GITHUB_REPOSITORY = process.env.GITHUB_REPOSITORY ?? "";
const GITHUB_SHA = process.env.GITHUB_SHA ?? "";
const GITHUB_EVENT_BEFORE = process.env.GITHUB_EVENT_BEFORE ?? "";

function requireEnv(name: string): string {
  const value = process.env[name];
  if (!value) {
    console.error(`Missing required env var: ${name}`);
    process.exit(1);
  }
  return value;
}

function inputTypes(inputs: AbiInput[] | undefined): string {
  if (!inputs?.length) return "";
  return inputs.map(formatInputType).join(",");
}

function formatInputType(input: AbiInput): string {
  if (input.type === "tuple" && input.components?.length) {
    return `(${input.components.map(formatInputType).join(",")})`;
  }
  if (input.type.startsWith("tuple") && input.components?.length) {
    const suffix = input.type.slice("tuple".length);
    return `(${input.components.map(formatInputType).join(",")})${suffix}`;
  }
  return input.type;
}

function entryLabel(entry: AbiEntry): string {
  const types = inputTypes(entry.inputs);
  switch (entry.type) {
    case "function":
      return `function ${entry.name}(${types})`;
    case "event":
      return `event ${entry.name}(${types})`;
    case "error":
      return `error ${entry.name}(${types})`;
    case "constructor":
      return `constructor(${types})`;
    case "fallback":
      return "fallback()";
    case "receive":
      return "receive()";
    default:
      return `${entry.type} ${entry.name ?? ""}(${types})`;
  }
}

function entryKey(entry: AbiEntry): string {
  return entryLabel(entry);
}

function entryCanonical(entry: AbiEntry): string {
  return JSON.stringify({
    type: entry.type,
    name: entry.name ?? null,
    inputs: entry.inputs ?? [],
    outputs: entry.outputs ?? [],
    stateMutability: entry.stateMutability ?? null,
    anonymous: entry.anonymous ?? null,
  });
}

function loadAbiMap(outDir: string, contract: string): Map<string, string> {
  const artifactPath = join(outDir, `${contract}.sol`, `${contract}.json`);
  let raw: string;
  try {
    raw = readFileSync(artifactPath, "utf8");
  } catch {
    // Contract may not exist at this commit (added or removed between before/after).
    return new Map();
  }

  const artifact = JSON.parse(raw) as { abi?: AbiEntry[] };
  const map = new Map<string, string>();
  for (const entry of artifact.abi ?? []) {
    map.set(entryKey(entry), entryCanonical(entry));
  }
  return map;
}

function diffContract(contract: string, before: Map<string, string>, after: Map<string, string>): ContractDiff | null {
  const added: string[] = [];
  const removed: string[] = [];
  const changed: string[] = [];

  for (const [key, canonical] of after) {
    if (!before.has(key)) {
      added.push(key);
    } else if (before.get(key) !== canonical) {
      changed.push(key);
    }
  }

  for (const key of before.keys()) {
    if (!after.has(key)) {
      removed.push(key);
    }
  }

  if (!added.length && !removed.length && !changed.length) {
    return null;
  }

  added.sort();
  removed.sort();
  changed.sort();
  return { contract, added, removed, changed };
}

function formatDiffLines(diff: ContractDiff): string {
  const lines: string[] = [`*${diff.contract}*`];
  for (const line of diff.added) {
    lines.push(`  + ${line}`);
  }
  for (const line of diff.removed) {
    lines.push(`  - ${line}`);
  }
  for (const line of diff.changed) {
    lines.push(`  ~ ${line}`);
  }
  return lines.join("\n");
}

function truncate(text: string, maxLen: number): string {
  if (text.length <= maxLen) return text;
  return `${text.slice(0, maxLen - 20)}\n… _(truncated)_`;
}

function compareUrl(): string {
  if (!GITHUB_REPOSITORY || !GITHUB_SHA || !GITHUB_EVENT_BEFORE) return "";
  return `https://github.com/${GITHUB_REPOSITORY}/compare/${GITHUB_EVENT_BEFORE}...${GITHUB_SHA}`;
}

async function sendSlack(diffs: ContractDiff[]): Promise<void> {
  const compare = compareUrl();
  const summary = diffs.map((d) => formatDiffLines(d)).join("\n\n");
  const body = truncate(summary, 2800);

  const blocks: object[] = [
    {
      type: "header",
      text: {
        type: "plain_text",
        text: "Settler ABI changed on main",
        emoji: true,
      },
    },
    {
      type: "section",
      text: {
        type: "mrkdwn",
        text: [
          GITHUB_REPOSITORY ? `*Repository:* \`${GITHUB_REPOSITORY}\`` : null,
          GITHUB_SHA ? `*Commit:* \`${GITHUB_SHA.slice(0, 12)}\`` : null,
          compare ? `*Compare:* <${compare}|View diff on GitHub>` : null,
          "_Child contract ABIs include inherited entries from parent settlers._",
        ]
          .filter(Boolean)
          .join("\n"),
      },
    },
    {
      type: "section",
      text: {
        type: "mrkdwn",
        text: body,
      },
    },
    {
      type: "context",
      elements: [
        {
          type: "mrkdwn",
          text: "Integrators and solver teams: review before the next deploy.",
        },
      ],
    },
    { type: "divider" },
  ];

  await axios.post(SLACK_WEBHOOK_URL, { blocks });
  console.log("Slack notification sent.");
}

async function main(): Promise<void> {
  const diffs: ContractDiff[] = [];

  for (const contract of CONTRACTS) {
    const before = loadAbiMap(BEFORE_OUT_DIR, contract);
    const after = loadAbiMap(AFTER_OUT_DIR, contract);
    const diff = diffContract(contract, before, after);
    if (diff) {
      diffs.push(diff);
    }
  }

  if (!diffs.length) {
    console.log("No settler ABI changes detected.");
    return;
  }

  console.log("Settler ABI changes detected:\n");
  for (const diff of diffs) {
    console.log(formatDiffLines(diff));
    console.log("");
  }

  if (SLACK_WEBHOOK_URL) {
    await sendSlack(diffs);
  } else {
    console.log("SLACK_WEBHOOK_URL not set; skipping Slack notification.");
  }
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
