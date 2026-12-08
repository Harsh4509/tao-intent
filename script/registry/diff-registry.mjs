#!/usr/bin/env node
/**
 * Machine-readable diff of the working-tree registry/ against a previous git ref
 * (normally the last registry-v* tag). Attached to every registry release so
 * consumers can see exactly which values changed, not just "new version".
 *
 * Usage: node script/registry/diff-registry.mjs [--from <gitRef>] > diff.json
 * Without --from (or with an unknown ref) this reports an initial release.
 */
import { execFileSync } from "node:child_process";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";

const args = process.argv.slice(2);
const fromRef = args[args.indexOf("--from") + 1] && args.includes("--from") ? args[args.indexOf("--from") + 1] : null;

// index.json is a derivative manifest and package.json's version is reported separately.
const EXCLUDED = new Set(["index.json", "package.json"]);

// A change in these files, or to these chain-file sections, can break or misroute
// user transactions — releases containing one get alarm formatting downstream.
const CRITICAL_FILES = new Set(["contracts/typehashes.json", "contracts/structs.json", "contracts/enums.json"]);
const CRITICAL_CHAIN_SECTIONS = /^(contracts|tokens|settlement)\./;

const git = (...a) => execFileSync("git", a, { encoding: "utf8" });

function listWorkingTree() {
  const files = [];
  const walk = (dir) => {
    for (const entry of readdirSync(join("registry", dir || "."), { withFileTypes: true })) {
      const rel = dir ? `${dir}/${entry.name}` : entry.name;
      if (entry.isDirectory()) walk(rel);
      else files.push(rel);
    }
  };
  walk("");
  return files.filter((f) => !EXCLUDED.has(f));
}

function listRef(ref) {
  try {
    return git("ls-tree", "-r", "--name-only", ref, "--", "registry/")
      .split("\n")
      .filter(Boolean)
      .map((p) => p.replace(/^registry\//, ""))
      .filter((f) => !EXCLUDED.has(f));
  } catch {
    return null;
  }
}

const readNow = (f) => readFileSync(join("registry", f), "utf8");
const readAt = (ref, f) => git("show", `${ref}:registry/${f}`);

/** Deep JSON diff → [{path, kind, old, new}]; arrays compared wholesale. */
function jsonDiff(oldVal, newVal, path = "") {
  if (JSON.stringify(oldVal) === JSON.stringify(newVal)) return [];
  const bothObjects =
    oldVal && newVal && typeof oldVal === "object" && typeof newVal === "object" &&
    !Array.isArray(oldVal) && !Array.isArray(newVal);
  if (!bothObjects) return [{ path, kind: "changed", old: oldVal, new: newVal }];
  const out = [];
  for (const key of new Set([...Object.keys(oldVal), ...Object.keys(newVal)])) {
    const sub = path ? `${path}.${key}` : key;
    if (!(key in oldVal)) out.push({ path: sub, kind: "added", old: null, new: newVal[key] });
    else if (!(key in newVal)) out.push({ path: sub, kind: "removed", old: oldVal[key], new: null });
    else out.push(...jsonDiff(oldVal[key], newVal[key], sub));
  }
  return out;
}

function isCritical(file, path) {
  if (CRITICAL_FILES.has(file)) return true;
  if (file.startsWith("chains/") && CRITICAL_CHAIN_SECTIONS.test(path)) return true;
  if (/^contracts\/events(-v2)?\.json$/.test(file) && /\.topic0$/.test(path)) return true;
  return false;
}

const consumers = JSON.parse(readNow("consumers.json")).consumers ?? [];
// The globs come from consumers.json in this repo, not from user input.
// nosemgrep: javascript.lang.security.audit.detect-non-literal-regexp.detect-non-literal-regexp
const globToRegex = (glob) => new RegExp(`^${glob.replace(/[.+^${}()|[\]\\]/g, "\\$&").replace(/\*/g, ".*")}$`);
const affectedBy = (file) =>
  consumers.filter((c) => c.paths.some((p) => globToRegex(p).test(file))).map((c) => c.repo).sort();

const toVersion = JSON.parse(readNow("package.json")).version;
const oldFiles = fromRef ? listRef(fromRef) : null;

let changes = [];
if (oldFiles === null) {
  changes = listWorkingTree().map((file) => ({
    file, path: "", kind: "added", old: null, new: null, critical: false, affects: affectedBy(file),
  }));
} else {
  for (const file of new Set([...oldFiles, ...listWorkingTree()])) {
    const before = oldFiles.includes(file) ? readAt(fromRef, file) : null;
    const after = listWorkingTree().includes(file) ? readNow(file) : null;
    if (before === after) continue;
    if (file.endsWith(".json") && before !== null && after !== null) {
      for (const d of jsonDiff(JSON.parse(before), JSON.parse(after))) {
        changes.push({ file, ...d, critical: isCritical(file, d.path), affects: affectedBy(file) });
      }
    } else {
      const kind = before === null ? "added" : after === null ? "removed" : "changed";
      changes.push({ file, path: "", kind, old: null, new: null, critical: isCritical(file, ""), affects: affectedBy(file) });
    }
  }
}

let fromVersion = null;
if (oldFiles !== null) {
  try { fromVersion = JSON.parse(readAt(fromRef, "package.json")).version; } catch { /* pre-registry ref */ }
}

process.stdout.write(
  JSON.stringify(
    {
      from: fromRef ? { ref: fromRef, version: fromVersion } : null,
      to: { version: toVersion },
      initial: oldFiles === null,
      critical: changes.some((c) => c.critical),
      changes,
    },
    null,
    2,
  ) + "\n",
);
