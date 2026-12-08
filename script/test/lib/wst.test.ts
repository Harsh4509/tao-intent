import assert from "node:assert/strict";
import { test } from "node:test";
import { ethers } from "ethers";
import {
  DEFAULT_WST_ALPHA_NETUID,
  requireConfiguredAddress,
  requireVaultAddress,
  wstAlphaNetuid,
} from "./wst.js";

test("wstAlpha netuid defaults to 288", () => {
  assert.equal(wstAlphaNetuid(undefined), DEFAULT_WST_ALPHA_NETUID);
  assert.equal(wstAlphaNetuid("  "), 288);
});

test("wstAlpha netuid reads WST_ALPHA_NETUID", () => {
  assert.equal(wstAlphaNetuid("7"), 7);
  assert.equal(wstAlphaNetuid("0"), 0);
});

test("invalid WST_ALPHA_NETUID throws", () => {
  assert.throws(() => wstAlphaNetuid("3.5"), /Invalid WST_ALPHA_NETUID/);
  assert.throws(() => wstAlphaNetuid("-1"), /Invalid WST_ALPHA_NETUID/);
  assert.throws(() => wstAlphaNetuid("abc"), /Invalid WST_ALPHA_NETUID/);
});

test("missing or zero configured address throws", () => {
  assert.throws(() => requireConfiguredAddress(undefined, "chains.json wstTao for chain 964"), /is not set/);
  assert.throws(
    () => requireConfiguredAddress(ethers.ZeroAddress, "chains.json wstAlphaRegistry for chain 964"),
    /is not set/,
  );
});

test("vaultFor zero address throws", () => {
  assert.throws(
    () =>
      requireVaultAddress(
        ethers.ZeroAddress,
        3,
        "0x52972A72aCfd194aD3d84f6b1680AEB65AaBE6AD",
        945,
      ),
    /vaultFor\(3\) returned the zero address on chain 945/,
  );
});

test("vaultFor checksums a non-zero vault", () => {
  assert.equal(
    requireVaultAddress("0x956607b5bde3d873c1f1e362a4eb680d45c6a3d6", 3, "0x52972A72aCfd194aD3d84f6b1680AEB65AaBE6AD", 945),
    "0x956607b5bDe3D873C1f1E362A4eB680D45C6a3d6",
  );
});
