import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import {
  ARB_SEPOLIA,
  BASE,
  ETH_MAINNET,
  SEPOLIA,
  SUBTENSOR_MAINNET,
  TAO,
} from "./constants.js";
import { blockTimeSecForChain } from "./block-time.js";

const ENV = "INTENT_CHAIN_BLOCK_TIME_SEC";

afterEach(() => {
  delete process.env[ENV];
});

test("uses 12s for Sepolia, Subtensor, and ETH mainnet", () => {
  assert.equal(blockTimeSecForChain(SEPOLIA), 12);
  assert.equal(blockTimeSecForChain(TAO), 12);
  assert.equal(blockTimeSecForChain(SUBTENSOR_MAINNET), 12);
  assert.equal(blockTimeSecForChain(ETH_MAINNET), 12);
});

test("uses 0.25s for Arb Sepolia and 2s for Base", () => {
  assert.equal(blockTimeSecForChain(ARB_SEPOLIA), 0.25);
  assert.equal(blockTimeSecForChain(BASE), 2);
});

test("unknown chain defaults to 12s", () => {
  assert.equal(blockTimeSecForChain(999999), 12);
});

test("env override wins when positive", () => {
  process.env[ENV] = "1.5";
  assert.equal(blockTimeSecForChain(ARB_SEPOLIA), 1.5);
});

test("non-numeric env throws instead of producing NaN", () => {
  process.env[ENV] = "fast";
  assert.throws(
    () => blockTimeSecForChain(SEPOLIA),
    /INTENT_CHAIN_BLOCK_TIME_SEC/,
  );
});
