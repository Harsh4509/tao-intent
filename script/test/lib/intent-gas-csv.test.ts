import assert from "node:assert/strict";
import path from "node:path";
import { test } from "node:test";
import { resolveIntentGasCsvPath } from "../scenarios/intent-gas-lookup.js";

test("default --csv path is under repo-root script/testing/output", () => {
  const out = resolveIntentGasCsvPath(["--csv"], "/repo", new Date("2026-08-28T00:00:00Z"));
  assert.equal(
    out,
    path.join("/repo", "script/testing/output", "intent-gas-lookup-2026-08-28.csv"),
  );
});

test("relative --csv path is resolved from repo root", () => {
  assert.equal(
    resolveIntentGasCsvPath(["--csv", "foo.csv"], "/repo"),
    path.join("/repo", "foo.csv"),
  );
});

test("absolute --csv path is unchanged", () => {
  assert.equal(
    resolveIntentGasCsvPath(["--csv", "/tmp/out.csv"], "/repo"),
    "/tmp/out.csv",
  );
});

test("no --csv means no file", () => {
  assert.equal(resolveIntentGasCsvPath([], "/repo"), undefined);
});
