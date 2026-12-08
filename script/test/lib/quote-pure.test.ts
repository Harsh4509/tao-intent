import assert from "node:assert/strict";
import { afterEach, test } from "node:test";
import { DEFAULT_TAO_USD, taoUsdPrice } from "./constants.js";
import { quotedSwapInputWeiFromStdout } from "./quote.js";
import { bumpSwapInputForOpen } from "../../js/utils/swap-input.js";

const ENV = "OPEN_INTENT_TAO_USD";

afterEach(() => {
  delete process.env[ENV];
});

test("TAO/USD defaults to 190", () => {
  assert.equal(DEFAULT_TAO_USD, 190);
  assert.equal(taoUsdPrice(), 190);
});

test("OPEN_INTENT_TAO_USD override wins", () => {
  process.env[ENV] = "200";
  assert.equal(taoUsdPrice(), 200);
});

test("invalid OPEN_INTENT_TAO_USD throws", () => {
  process.env[ENV] = "nope";
  assert.throws(() => taoUsdPrice(), /OPEN_INTENT_TAO_USD/);
});

test("V3 swap-input quote is not bumped", () => {
  assert.equal(quotedSwapInputWeiFromStdout("1000000"), "1000000");
});

test("open-site bump is +1%", () => {
  assert.equal(bumpSwapInputForOpen("1000000"), "1010000");
});
