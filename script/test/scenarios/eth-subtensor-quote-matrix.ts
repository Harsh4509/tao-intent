/**
 * Quote matrix: ETH ↔ Subtensor cross-chain paths starting from USDC.
 *
 * ETH → Subtensor: USDC, wETH/Native, Alpha Stake, Tao Substrate
 * Subtensor → ETH: USDC, wETH/Native
 *
 * Dest USDC for fee table:
 * - USDC destination: quoter outputAmount (6 dp)
 * - TAO/wTAO/Alpha/Substrate: outputAmount (18 dp wei) × OPEN_INTENT_TAO_USD (default 190)
 * - WETH on Ethereum (9.B): V3 WETH→USDC on outputAmount
 *   Alpha uses quote.outputAmount (native TAO wei), not subtensorData alpha rao.
 *   cd script/js && npm run quote:eth-subtensor-matrix
 */
import fs from "node:fs";
import path from "node:path";
import { ethers } from "ethers";
import { requireStakeEnv, requireTestEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId, getIntentEnv } from "../lib/intent-env.js";
import { usdcAddress, wethAddress, rpcUrlForChainId, chainLabel } from "../lib/chains.js";
import {
  quoteOpenIntent,
  quoteStakeOutput,
  quoteTransferTaoOutput,
  quoteV3SwapOutputUsdc,
} from "../lib/quote.js";
import { getMappedColdkey } from "../lib/stake-onchain.js";
import { getRepoRoot } from "../lib/env.js";
import { taoUsdPrice } from "../lib/constants.js";

const USDC_AMOUNTS = [10, 50, 100, 1000, 10000] as const;
const QUOTE_SLEEP_MS = 1_000;
const USDC_DECIMALS = 6n;
const WTAO_DECIMALS = 18n;

type Direction = "eth-to-subtensor" | "subtensor-to-eth";

type QuoteRow = {
  direction: Direction;
  originUsdc: number;
  destination: string;
  path: string;
  outputRaw: string;
  outputHuman: string;
  destinationUsdc: string | null;
  destinationUsdcHuman: string | null;
  effectiveRatePct: string | null;
  error?: string;
};

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

function usdcToRaw(amount: number): string {
  return (BigInt(amount) * 10n ** USDC_DECIMALS).toString();
}

function formatUsdc(raw: string): string {
  const value = Number(raw) / Number(10n ** USDC_DECIMALS);
  return value.toLocaleString("en-US", {
    minimumFractionDigits: 2,
    maximumFractionDigits: 6,
  });
}

function formatNativeWei(raw: string): string {
  const value = Number(raw) / Number(10n ** WTAO_DECIMALS);
  return value.toLocaleString("en-US", {
    minimumFractionDigits: 6,
    maximumFractionDigits: 8,
  });
}

/** Quoter outputAmount for TAO/native (18 dp wei) → USDC 6 dp raw at OPEN_INTENT_TAO_USD. */
function usdcRawFromTaoWei(outputWei: string): string {
  const wei = BigInt(outputWei);
  const usdMicro = BigInt(Math.round(taoUsdPrice() * 1_000_000));
  return ((wei * usdMicro) / 10n ** 18n).toString();
}

function rowFromQuote(params: {
  direction: Direction;
  originUsdc: number;
  destination: string;
  path: string;
  outputRaw: string;
  outputHuman: string;
  destinationUsdcRaw: string;
}): QuoteRow {
  return {
    direction: params.direction,
    originUsdc: params.originUsdc,
    destination: params.destination,
    path: params.path,
    outputRaw: params.outputRaw,
    outputHuman: params.outputHuman,
    destinationUsdc: params.destinationUsdcRaw,
    destinationUsdcHuman: formatUsdc(params.destinationUsdcRaw),
    effectiveRatePct: effectiveRatePct(params.originUsdc, params.destinationUsdcRaw),
  };
}

function effectiveRatePct(originUsdc: number, destUsdcRaw: string): string {
  const dest = Number(destUsdcRaw) / Number(10n ** USDC_DECIMALS);
  if (originUsdc <= 0) return "n/a";
  const pct = (dest / originUsdc) * 100;
  return `${pct.toFixed(2)}%`;
}

function summarizePath(quoteResponse: unknown, fallback: string): string {
  const preview = (quoteResponse as { quotes?: Array<{ preview?: unknown }> })?.quotes?.[0]
    ?.preview as
    | {
        inputs?: Array<{ swap_on_input?: unknown; amount?: string }>;
        outputs?: Array<{ amount?: string }>;
      }
    | undefined;

  if (!preview) return fallback;

  const parts: string[] = [fallback];
  if (preview.inputs?.[0]?.swap_on_input) {
    parts.push("swap_on_input");
  }
  if (preview.inputs?.[0]?.amount) {
    parts.push(`in=${preview.inputs[0].amount}`);
  }
  if (preview.outputs?.[0]?.amount) {
    parts.push(`out=${preview.outputs[0].amount}`);
  }
  return parts.join(" | ");
}

async function afterQuote<T>(quoteFn: () => Promise<T>): Promise<T> {
  const result = await quoteFn();
  await sleep(QUOTE_SLEEP_MS);
  return result;
}

async function quoteEthToSubtensorUsdc(
  eth: number,
  subtensor: number,
  amountRaw: string,
): Promise<QuoteRow> {
  const originUsdc = Number(amountRaw) / Number(10n ** USDC_DECIMALS);
  try {
    const { outputAmount, quoteResponse } = await afterQuote(() =>
      quoteOpenIntent({
        originChainId: eth,
        destinationChainId: subtensor,
        amount: amountRaw,
        inputAssetAddress: usdcAddress(eth),
        outputAssetAddress: usdcAddress(subtensor),
      }),
    );
    return {
      direction: "eth-to-subtensor",
      originUsdc,
      destination: "USDC",
      path: summarizePath(quoteResponse, "P47: USDC(ETH)->USDC(Subtensor)"),
      outputRaw: outputAmount,
      outputHuman: `${formatUsdc(outputAmount)} USDC`,
      destinationUsdc: outputAmount,
      destinationUsdcHuman: formatUsdc(outputAmount),
      effectiveRatePct: effectiveRatePct(originUsdc, outputAmount),
    };
  } catch (err) {
    return {
      direction: "eth-to-subtensor",
      originUsdc,
      destination: "USDC",
      path: "P47",
      outputRaw: "",
      outputHuman: "",
      destinationUsdc: null,
      destinationUsdcHuman: null,
      effectiveRatePct: null,
      error: err instanceof Error ? err.message : String(err),
    };
  }
}

async function quoteEthToSubtensorWeth(
  eth: number,
  subtensor: number,
  amountRaw: string,
): Promise<QuoteRow> {
  const originUsdc = Number(amountRaw) / Number(10n ** USDC_DECIMALS);
  try {
    const { outputAmount, quoteResponse } = await afterQuote(() =>
      quoteOpenIntent({
        originChainId: eth,
        destinationChainId: subtensor,
        amount: amountRaw,
        inputAssetAddress: usdcAddress(eth),
        outputAssetAddress: wethAddress(subtensor),
      }),
    );
    const destUsdc = usdcRawFromTaoWei(outputAmount);
    return rowFromQuote({
      direction: "eth-to-subtensor",
      originUsdc,
      destination: "wETH/Native",
      path: summarizePath(quoteResponse, "P46: USDC(ETH)->wTAO(Subtensor)"),
      outputRaw: outputAmount,
      outputHuman: `${formatNativeWei(outputAmount)} wTAO`,
      destinationUsdcRaw: destUsdc,
    });
  } catch (err) {
    return {
      direction: "eth-to-subtensor",
      originUsdc,
      destination: "wETH/Native",
      path: "P46",
      outputRaw: "",
      outputHuman: "",
      destinationUsdc: null,
      destinationUsdcHuman: null,
      effectiveRatePct: null,
      error: err instanceof Error ? err.message : String(err),
    };
  }
}

async function quoteEthToSubtensorAlpha(
  eth: number,
  subtensor: number,
  amountRaw: string,
  netuid: number,
  hotkey: string,
  recipientColdkey: string,
): Promise<QuoteRow> {
  const originUsdc = Number(amountRaw) / Number(10n ** USDC_DECIMALS);
  try {
    const quote = await afterQuote(() =>
      quoteStakeOutput({
        originChainId: eth,
        destinationChainId: subtensor,
        amount: amountRaw,
        netuid,
        delegatorHotkey: hotkey,
        inputAssetAddress: usdcAddress(eth),
        recipientColdkey,
      }),
    );
    const taoWei = quote.outputAmount;
    const destUsdc = usdcRawFromTaoWei(taoWei);
    return rowFromQuote({
      direction: "eth-to-subtensor",
      originUsdc,
      destination: "Alpha Stake",
      path: `P44: USDC(ETH)->Alpha(netuid=${netuid}) | out=${taoWei}`,
      outputRaw: taoWei,
      outputHuman: `${formatNativeWei(taoWei)} TAO (quote outputAmount)`,
      destinationUsdcRaw: destUsdc,
    });
  } catch (err) {
    return {
      direction: "eth-to-subtensor",
      originUsdc,
      destination: "Alpha Stake",
      path: "P44",
      outputRaw: "",
      outputHuman: "",
      destinationUsdc: null,
      destinationUsdcHuman: null,
      effectiveRatePct: null,
      error: err instanceof Error ? err.message : String(err),
    };
  }
}

async function quoteEthToSubtensorTaoSubstrate(
  eth: number,
  subtensor: number,
  amountRaw: string,
  recipientColdkey: string,
): Promise<QuoteRow> {
  const originUsdc = Number(amountRaw) / Number(10n ** USDC_DECIMALS);
  try {
    const quote = await afterQuote(() =>
      quoteTransferTaoOutput({
        originChainId: eth,
        destinationChainId: subtensor,
        amount: amountRaw,
        recipientColdkey,
        inputAssetAddress: usdcAddress(eth),
      }),
    );
    const taoRaw = quote.outputAmount;
    const destUsdc = usdcRawFromTaoWei(taoRaw);
    return rowFromQuote({
      direction: "eth-to-subtensor",
      originUsdc,
      destination: "Tao Substrate",
      path: `P43: USDC(ETH)->TAO(Substrate) | out=${taoRaw}`,
      outputRaw: taoRaw,
      outputHuman: `${formatNativeWei(taoRaw)} TAO (substrate)`,
      destinationUsdcRaw: destUsdc,
    });
  } catch (err) {
    return {
      direction: "eth-to-subtensor",
      originUsdc,
      destination: "Tao Substrate",
      path: "P43",
      outputRaw: "",
      outputHuman: "",
      destinationUsdc: null,
      destinationUsdcHuman: null,
      effectiveRatePct: null,
      error: err instanceof Error ? err.message : String(err),
    };
  }
}

async function quoteSubtensorToEthUsdc(
  eth: number,
  subtensor: number,
  amountRaw: string,
): Promise<QuoteRow> {
  const originUsdc = Number(amountRaw) / Number(10n ** USDC_DECIMALS);
  try {
    const { outputAmount, quoteResponse } = await afterQuote(() =>
      quoteOpenIntent({
        originChainId: subtensor,
        destinationChainId: eth,
        amount: amountRaw,
        inputAssetAddress: usdcAddress(subtensor),
        outputAssetAddress: usdcAddress(eth),
      }),
    );
    return {
      direction: "subtensor-to-eth",
      originUsdc,
      destination: "USDC",
      path: summarizePath(quoteResponse, "P35: USDC(Subtensor)->USDC(ETH)"),
      outputRaw: outputAmount,
      outputHuman: `${formatUsdc(outputAmount)} USDC`,
      destinationUsdc: outputAmount,
      destinationUsdcHuman: formatUsdc(outputAmount),
      effectiveRatePct: effectiveRatePct(originUsdc, outputAmount),
    };
  } catch (err) {
    return {
      direction: "subtensor-to-eth",
      originUsdc,
      destination: "USDC",
      path: "P35",
      outputRaw: "",
      outputHuman: "",
      destinationUsdc: null,
      destinationUsdcHuman: null,
      effectiveRatePct: null,
      error: err instanceof Error ? err.message : String(err),
    };
  }
}

async function quoteSubtensorToEthWeth(
  eth: number,
  subtensor: number,
  amountRaw: string,
): Promise<QuoteRow> {
  const originUsdc = Number(amountRaw) / Number(10n ** USDC_DECIMALS);
  try {
    const { outputAmount, quoteResponse } = await afterQuote(() =>
      quoteOpenIntent({
        originChainId: subtensor,
        destinationChainId: eth,
        amount: amountRaw,
        inputAssetAddress: usdcAddress(subtensor),
        outputAssetAddress: wethAddress(eth),
      }),
    );
    const destUsdc = quoteV3SwapOutputUsdc({
      chainId: eth,
      rpcUrl: rpcUrlForChainId(eth),
      amountInWei: outputAmount,
    });
    await sleep(QUOTE_SLEEP_MS);
    return {
      direction: "subtensor-to-eth",
      originUsdc,
      destination: "wETH/Native",
      path: summarizePath(quoteResponse, "P35-variant: USDC(Subtensor)->WETH(ETH)"),
      outputRaw: outputAmount,
      outputHuman: `${formatNativeWei(outputAmount)} WETH`,
      destinationUsdc: destUsdc,
      destinationUsdcHuman: formatUsdc(destUsdc),
      effectiveRatePct: effectiveRatePct(originUsdc, destUsdc),
    };
  } catch (err) {
    return {
      direction: "subtensor-to-eth",
      originUsdc,
      destination: "wETH/Native",
      path: "P35-variant",
      outputRaw: "",
      outputHuman: "",
      destinationUsdc: null,
      destinationUsdcHuman: null,
      effectiveRatePct: null,
      error: err instanceof Error ? err.message : String(err),
    };
  }
}

const ETH_TO_SUBTENSOR_DESTINATIONS = [
  "USDC",
  "wETH/Native",
  "Alpha Stake",
  "Tao Substrate",
] as const;

const SUBTENSOR_TO_ETH_DESTINATIONS = ["USDC", "wETH/Native"] as const;

function destUsdcDollars(row: QuoteRow): number | null {
  if (row.error && !row.destinationUsdc) return null;
  if (!row.destinationUsdc) return null;
  return Number(row.destinationUsdc) / Number(10n ** USDC_DECIMALS);
}

/** Per-intent total cost for user: origin USDC notional minus destination USDC equivalent. */
function userCostDollars(row: QuoteRow): number | null {
  const dest = destUsdcDollars(row);
  if (dest === null) return null;
  return row.originUsdc - dest;
}

function formatFeeCell(cost: number | null): string {
  if (cost === null) return "n/a";
  return `$${cost.toFixed(3)}`;
}

function pivotFeeUsdcTable(
  title: string,
  rows: QuoteRow[],
  destinations: readonly string[],
  taoUsdPrice: number,
): string {
  const byKey = new Map<string, QuoteRow>();
  for (const row of rows) {
    byKey.set(`${row.destination}:${row.originUsdc}`, row);
  }

  const lines = [
    title,
    "",
    `Total fee (USDC) = origin USDC - dest USDC equivalent (TAO/USD=${taoUsdPrice})`,
    "",
    ["Destination Token\\Origin Value", ...USDC_AMOUNTS.map((a) => `$${a}`)].join("\t"),
  ];

  for (const dest of destinations) {
    const cells = [dest];
    for (const amount of USDC_AMOUNTS) {
      const row = byKey.get(`${dest}:${amount}`);
      cells.push(row ? formatFeeCell(userCostDollars(row)) : "n/a");
    }
    lines.push(cells.join("\t"));
  }

  lines.push("");
  return lines.join("\n");
}

function writeFeeCsvFiles(
  outDir: string,
  envLabel: string,
  stamp: string,
  taoUsdPrice: number,
  ethToSubtensor: QuoteRow[],
  subtensorToEth: QuoteRow[],
): { path9a: string; path9b: string } {
  const path9a = path.join(
    outDir,
    `eth-subtensor-slippage-usdc-9a-eth-to-subtensor-${envLabel}-${stamp}.tsv`,
  );
  const path9b = path.join(
    outDir,
    `eth-subtensor-slippage-usdc-9b-subtensor-to-eth-${envLabel}-${stamp}.tsv`,
  );

  fs.writeFileSync(
    path9a,
    pivotFeeUsdcTable(
      `9.A TOTAL FEE (USDC) ETH->Subtensor (${envLabel})`,
      ethToSubtensor,
      ETH_TO_SUBTENSOR_DESTINATIONS,
      taoUsdPrice,
    ),
  );
  fs.writeFileSync(
    path9b,
    pivotFeeUsdcTable(
      `9.B TOTAL FEE (USDC) Subtensor->Eth (${envLabel})`,
      subtensorToEth,
      SUBTENSOR_TO_ETH_DESTINATIONS,
      taoUsdPrice,
    ),
  );

  return { path9a, path9b };
}

function renderMarkdownTable(title: string, rows: QuoteRow[]): string {
  const lines = [
    `## ${title}`,
    "",
    "| Origin USDC | Destination | Path | Output | Dest USDC | Rate |",
    "|---:|---|---|---|---:|---:|",
  ];
  for (const row of rows) {
    if (row.error) {
      const detail = row.outputHuman
        ? `${row.outputHuman}; ${row.error.replace(/\|/g, "/")}`
        : row.error.replace(/\|/g, "/");
      lines.push(
        `| $${row.originUsdc} | ${row.destination} | ${row.path} | PARTIAL | — | — |`,
      );
      lines.push(`| | | | ${detail} | | |`);
      continue;
    }
    lines.push(
      `| $${row.originUsdc} | ${row.destination} | ${row.path.replace(/\|/g, "/")} | ${row.outputHuman} | ${row.destinationUsdcHuman ?? "n/a"} | ${row.effectiveRatePct ?? "n/a"} |`,
    );
  }
  return lines.join("\n");
}

function printTable(title: string, rows: QuoteRow[]): void {
  console.log(`\n${renderMarkdownTable(title, rows)}\n`);
}

async function main(): Promise<void> {
  requireTestEnv();
  requireStakeEnv();

  const eth = ethChainId();
  const subtensor = subtensorChainId();
  const netuid = Number(process.env.OPEN_INTENT_ALPHA_NETUID!);
  const hotkey = process.env.OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY!;
  const recipientColdkey = process.env.OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY!;
  const transferColdkey = await getMappedColdkey(
    new ethers.Wallet(process.env.PRIVATE_KEY!).address,
  );

  const envLabel = getIntentEnv();
  const taoUsdPriceValue = taoUsdPrice();
  console.log(
    `ETH↔Subtensor quote matrix (${chainLabel(eth)} ↔ ${chainLabel(subtensor)}) [${envLabel}]`,
  );
  console.log(`Quoter: ${process.env.QUOTER_API_BASE_URL}`);
  console.log(`Amounts (USDC): ${USDC_AMOUNTS.join(", ")}`);
  console.log(`TAO/USD (OPEN_INTENT_TAO_USD): ${taoUsdPriceValue}`);
  console.log(
    `Dest USDC equiv: USDC=outputAmount; native TAO=outputAmount x TAO/USD; WETH on ETH=V3`,
  );
  console.log(`Sleep between quotes: ${QUOTE_SLEEP_MS}ms`);

  const ethToSubtensor: QuoteRow[] = [];
  const subtensorToEth: QuoteRow[] = [];

  for (const amount of USDC_AMOUNTS) {
    const amountRaw = usdcToRaw(amount);
    console.log(`\nQuoting ETH→Subtensor @ $${amount} USDC...`);
    ethToSubtensor.push(await quoteEthToSubtensorUsdc(eth, subtensor, amountRaw));
    ethToSubtensor.push(await quoteEthToSubtensorWeth(eth, subtensor, amountRaw));
    ethToSubtensor.push(
      await quoteEthToSubtensorAlpha(eth, subtensor, amountRaw, netuid, hotkey, recipientColdkey),
    );
    ethToSubtensor.push(
      await quoteEthToSubtensorTaoSubstrate(eth, subtensor, amountRaw, transferColdkey),
    );
  }

  for (const amount of USDC_AMOUNTS) {
    const amountRaw = usdcToRaw(amount);
    console.log(`\nQuoting Subtensor→ETH @ $${amount} USDC...`);
    subtensorToEth.push(await quoteSubtensorToEthUsdc(eth, subtensor, amountRaw));
    subtensorToEth.push(await quoteSubtensorToEthWeth(eth, subtensor, amountRaw));
  }

  printTable(`${chainLabel(eth)} → ${chainLabel(subtensor)}`, ethToSubtensor);
  printTable(`${chainLabel(subtensor)} → ${chainLabel(eth)}`, subtensorToEth);

  const outDir = path.join(getRepoRoot(), "script/testing/output");
  fs.mkdirSync(outDir, { recursive: true });
  const stamp = new Date().toISOString().replace(/[:.]/g, "-");
  const outPath = path.join(outDir, `eth-subtensor-quote-matrix-${envLabel}-${stamp}.md`);
  const body = [
    `# ETH ↔ Subtensor quote matrix`,
    ``,
    `Generated: ${new Date().toISOString()}`,
    `Environment: ${envLabel}`,
    `Quoter: ${process.env.QUOTER_API_BASE_URL}`,
    `Chains: ${chainLabel(eth)} ↔ ${chainLabel(subtensor)}`,
    `TAO/USD (OPEN_INTENT_TAO_USD): ${taoUsdPriceValue}`,
    `Dest USDC equiv: USDC=outputAmount; native TAO=outputAmount x TAO/USD; WETH on ETH=V3`,
    ``,
    renderMarkdownTable(`${chainLabel(eth)} → ${chainLabel(subtensor)}`, ethToSubtensor),
    ``,
    renderMarkdownTable(`${chainLabel(subtensor)} → ${chainLabel(eth)}`, subtensorToEth),
  ].join("\n");
  fs.writeFileSync(outPath, body);
  console.log(`\nWrote ${outPath}`);

  const { path9a, path9b } = writeFeeCsvFiles(
    outDir,
    envLabel,
    stamp,
    taoUsdPriceValue,
    ethToSubtensor,
    subtensorToEth,
  );
  console.log(`Wrote ${path9a}`);
  console.log(`Wrote ${path9b}`);

  const errors = [...ethToSubtensor, ...subtensorToEth].filter((r) => r.error);
  const partial = errors.filter((r) => r.outputHuman);
  const failed = errors.filter((r) => !r.outputHuman);
  console.log(
    `\nDone: ${ethToSubtensor.length + subtensorToEth.length} quotes, ${failed.length} failed, ${partial.length} partial.`,
  );
  if (failed.length > 0) {
    process.exitCode = 1;
  }
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
