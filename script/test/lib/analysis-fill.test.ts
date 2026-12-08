import assert from "node:assert/strict";
import { test } from "node:test";
import { ETH_MAINNET, NATIVE_TOKEN, TAO } from "./constants.js";
import { wethAddress } from "./chains.js";
import { netSwapSpent, type DecodedFillTx } from "./fill-intent-tx.js";
import {
  destUsdcQuotedRaw,
  mergeFillIntoAnalysis,
  type IntentAnalysisRecord,
} from "./intent-analysis.js";
import { formatUniswapFeeTier } from "./quote-log.js";

test("net swap spent is transferred minus refund", () => {
  assert.equal(netSwapSpent(100n, 10n), 90n);
});

test("net swap spent is 0 when refund is at least the transfer", () => {
  assert.equal(netSwapSpent(100n, 100n), 0n);
  assert.equal(netSwapSpent(100n, 200n), 0n);
});

test("Subtensor native output falls back to TAO/USD", () => {
  const raw = destUsdcQuotedRaw(
    {
      originChainId: ETH_MAINNET,
      destinationChainId: TAO,
      outputAssetAddress: NATIVE_TOKEN,
      outputAmount: (10n ** 18n).toString(),
    },
    190,
  );
  assert.equal(raw, "190000000");
});

test("ETH native output is not priced as TAO/USD", () => {
  const raw = destUsdcQuotedRaw(
    {
      originChainId: TAO,
      destinationChainId: ETH_MAINNET,
      outputAssetAddress: NATIVE_TOKEN,
      outputAmount: (10n ** 18n).toString(),
    },
    190,
  );
  assert.equal(raw, undefined);
});

test("fill slippage skips non-USDC swap input", () => {
  const record: IntentAnalysisRecord = {
    phase: "open",
    orderId: "0x01",
    openTxHash: "0x02",
    originChainId: ETH_MAINNET,
    destinationChainId: TAO,
    openedAtMs: 0,
    originEscrowUsdcRaw: "30000000",
  };
  const fill: DecodedFillTx = {
    fillTxHash: "0x03",
    fillBlockNumber: 1,
    solver: "0x1111111111111111111111111111111111111111",
    fillerDataLength: 160,
    swapInputToken: wethAddress(TAO),
    swapUsdcSpentRaw: (18n * 10n ** 16n).toString(),
  };
  const merged = mergeFillIntoAnalysis(record, fill);
  assert.equal(merged.slippageUsdc, undefined);
  assert.equal(merged.slippagePct, undefined);
  assert.equal(merged.destUsdcHuman, undefined);
});

test("Uniswap fee tier 3000 is 0.30% / 30 bps, not 3000 bps", () => {
  assert.equal(formatUniswapFeeTier(3000), "3000 (0.30%, 30 bps)");
  assert.equal(formatUniswapFeeTier(500), "500 (0.05%, 5 bps)");
});
