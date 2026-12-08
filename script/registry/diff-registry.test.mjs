import assert from "node:assert/strict";
import { execFileSync } from "node:child_process";
import { readFileSync, writeFileSync } from "node:fs";
import { test } from "node:test";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const root = join(dirname(fileURLToPath(import.meta.url)), "../..");
const events = join(root, "registry/contracts/events-v2.json");

test("a changed events-v2 IntentFilled topic0 is a critical release", () => {
  const original = readFileSync(events, "utf8");
  const next = original.replace(
    /("IntentFilled"[\s\S]*?"topic0": ")0x[0-9a-fA-F]+(")/,
    `$10x${"11".repeat(32)}$2`,
  );
  assert.notEqual(next, original);
  try {
    writeFileSync(events, next);
    const diff = JSON.parse(
      execFileSync("node", ["script/registry/diff-registry.mjs", "--from", "HEAD"], {
        cwd: root,
        encoding: "utf8",
      }),
    );
    assert.equal(diff.critical, true);
    const topic = diff.changes.find(
      (change) => change.file === "contracts/events-v2.json" && change.path === "IntentFilled.topic0",
    );
    assert.equal(topic?.critical, true);
  } finally {
    writeFileSync(events, original);
  }
});
