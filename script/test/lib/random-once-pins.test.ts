import assert from "node:assert/strict";
import { test } from "node:test";
import {
  resolveAmount,
  resolveChainSelection,
  shouldRandomOriginWeth,
  validateDestMode,
} from "../../js/utils/random-once-pins.js";

test("origin and dest pins apply independently", () => {
  const pinnedOrigin = resolveChainSelection({
    fixedOrigin: "11155111",
    randomOrigin: "945",
    randomDest: "421614",
  });
  assert.equal(pinnedOrigin.originId, "11155111");
  assert.equal(pinnedOrigin.destId, "421614");
  assert.equal(pinnedOrigin.originPinned, true);
  assert.equal(pinnedOrigin.destPinned, false);

  const pinnedDest = resolveChainSelection({
    fixedDest: "945",
    randomOrigin: "11155111",
    randomDest: "421614",
  });
  assert.equal(pinnedDest.originId, "11155111");
  assert.equal(pinnedDest.destId, "945");
});

test("fixed amount applies even when chains are not pinned", () => {
  assert.equal(
    resolveAmount({ fixedAmount: "30000000", randomAmount: "5000000" }),
    "30000000",
  );
  assert.equal(resolveAmount({ randomAmount: "5000000" }), "5000000");
});

test("same origin and dest throws", () => {
  assert.throws(
    () =>
      resolveChainSelection({
        fixedOrigin: "945",
        fixedDest: "945",
        randomOrigin: "11155111",
        randomDest: "421614",
      }),
    /must differ/,
  );
});

test("dest mode allowlist rejects typos", () => {
  assert.equal(validateDestMode("usdc", false), "usdc");
  assert.equal(validateDestMode("stake", true), "stake");
  assert.throws(() => validateDestMode("usdcc", false), /usdc\|weth\|stake\|transfer_tao/);
});

test("stake and transfer_tao require a Subtensor dest", () => {
  assert.throws(
    () => validateDestMode("stake", false),
    /Subtensor/,
  );
  assert.throws(
    () => validateDestMode("transfer_tao", false),
    /Subtensor/,
  );
  assert.equal(validateDestMode("transfer_tao", true), "transfer_tao");
});

test("random origin wETH is skipped only when origin is pinned", () => {
  assert.equal(
    shouldRandomOriginWeth({ originPinned: true, eligible: true, roll: 0 }),
    false,
  );
  assert.equal(
    shouldRandomOriginWeth({ originPinned: false, eligible: true, roll: 0 }),
    true,
  );
  assert.equal(
    shouldRandomOriginWeth({ originPinned: false, eligible: true, roll: 1 }),
    false,
  );
});
