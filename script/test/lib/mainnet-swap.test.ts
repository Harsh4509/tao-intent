import assert from "node:assert/strict";
import { test } from "node:test";
import {
  minWtaoOut,
  requireMainnetIntentEnv,
} from "../../js/utils/mainnet-swap.js";

test("USDC→wTAO swap requires INTENT_ENV=mainnet", () => {
  assert.throws(() => requireMainnetIntentEnv("testnet"), /INTENT_ENV=mainnet/);
  assert.throws(() => requireMainnetIntentEnv(undefined), /INTENT_ENV=mainnet/);
  requireMainnetIntentEnv("mainnet");
});

test("minOut uses slippage bps when SWAP_MIN_OUT_ZERO is off", () => {
  assert.equal(minWtaoOut(10_000n, 1500, false), 8500n);
});

test("SWAP_MIN_OUT_ZERO floors minOut at 50% of quote, not 0", () => {
  assert.equal(minWtaoOut(10_000n, 1500, true), 5000n);
});
