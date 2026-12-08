import assert from "node:assert/strict";
import { test } from "node:test";
import { MIN_ALPHA_FOR_UNSTAKE_INTENT, alphaSplitMeetsUnstakeMin } from "./aswap.js";
import { requireMatchingOrderIds } from "./parse-open.js";

test("orderId mismatch throws instead of continuing", () => {
  assert.throws(
    () =>
      requireMatchingOrderIds(
        "0xAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA",
        "0xBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB",
      ),
    /differs from simulated/,
  );
});

test("orderId mismatch is allowed when drift is opted in", () => {
  process.env.OPEN_INTENT_ALLOW_ORDER_ID_DRIFT = "1";
  try {
    requireMatchingOrderIds("0xaa", "0xbb");
  } finally {
    delete process.env.OPEN_INTENT_ALLOW_ORDER_ID_DRIFT;
  }
});

test("matching orderIds (case-insensitive) are allowed", () => {
  requireMatchingOrderIds(
    "0xAa",
    "0xaa",
  );
});

test("missing simulated orderId is allowed", () => {
  requireMatchingOrderIds(undefined, "0xaa");
});

test("2 alpha total cannot split into two min unstakes", () => {
  const total = MIN_ALPHA_FOR_UNSTAKE_INTENT;
  const half = total / 2n;
  const remaining = total - half;
  assert.equal(alphaSplitMeetsUnstakeMin(half, remaining), false);
});

test("each half must meet the unstake minimum", () => {
  const half = MIN_ALPHA_FOR_UNSTAKE_INTENT;
  assert.equal(alphaSplitMeetsUnstakeMin(half, half), true);
});
