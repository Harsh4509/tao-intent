/**
 * Gas benchmark — six destination-focused intent legs (open + fill gas).
 *
 * Cases 1–2: Subtensor → Sepolia (P35, P35-variant WETH)
 * Cases 3–6: Sepolia → Subtensor (P47, P46, P44, P43)
 */
import { ethers } from "ethers";
import { requireBroadcastEnv, requireStakeEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { DEFAULT_OPEN_AMOUNT, NATIVE_TOKEN } from "../lib/constants.js";
import { openIntent } from "../lib/open-intent.js";
import {
  quoteOutputAmount,
  quoteStakeOutput,
  quoteTransferTaoOutput,
} from "../lib/quote.js";
import { usdcAddress, wethAddress } from "../lib/chains.js";
import { tryQuoteAndOpen, waitForOpenFill } from "../lib/pair-run.js";
import { getMappedColdkey } from "../lib/stake-onchain.js";
import { subtensorEnvFromData } from "../lib/subtensor-data.js";
import {
  findFillReceipt,
  getTxGasUsed,
  printGasReportTables,
  writeGasReportMarkdown,
  type GasBenchmarkRow,
} from "../lib/gas-report.js";
import { failScenario, passScenario } from "../lib/report.js";
import type { OpenResult } from "../lib/report.js";

type CaseDef = {
  case: string;
  scenario: string;
  originInput: string;
  swapOnOpen: boolean;
  swapOnFill: boolean;
  run: () => Promise<OpenResult>;
};

async function recordOpenGas(
  open: OpenResult,
  originChainId: number,
): Promise<{ openGasUsed: bigint; openBlock: number }> {
  const { gasUsed, blockNumber } = await getTxGasUsed(originChainId, open.txHash);
  return { openGasUsed: gasUsed, openBlock: blockNumber };
}

async function runCase(def: CaseDef): Promise<GasBenchmarkRow> {
  const base: GasBenchmarkRow = {
    case: def.case,
    scenario: def.scenario,
    originChainId: 0,
    destinationChainId: 0,
    originInput: def.originInput,
    swapOnOpen: def.swapOnOpen,
    swapOnFill: def.swapOnFill,
    filled: false,
  };

  try {
    console.log(`\n--- ${def.case} (${def.scenario}) ---`);
    const open = await def.run();
    base.originChainId = open.originChainId;
    base.destinationChainId = open.destinationChainId;
    base.openTxHash = open.txHash;

    const { openGasUsed } = await recordOpenGas(open, open.originChainId);
    base.openGasUsed = openGasUsed;

    const fillOutcome = await waitForOpenFill(open);
    if (!fillOutcome.fillOk) {
      base.error = fillOutcome.error ?? "fill timeout";
      return base;
    }

    base.filled = true;
    const fillReceipt = await findFillReceipt(open.destinationChainId, {
      orderId: open.orderId,
      hintTimestampSec: Math.floor(open.openedAtMs / 1000),
      openBlock: open.openBlock,
      originChainId: open.originChainId,
    });
    base.fillTxHash = fillReceipt.txHash;
    base.fillGasUsed = fillReceipt.gasUsed;
    return base;
  } catch (err) {
    base.error = err instanceof Error ? err.message : String(err);
    return base;
  }
}

async function main(): Promise<void> {
  await requireBroadcastEnv();
  requireStakeEnv();

  const amount = DEFAULT_OPEN_AMOUNT.toString();
  const subtensor = subtensorChainId();
  const sepolia = ethChainId();

  const netuid = Number(process.env.OPEN_INTENT_ALPHA_NETUID!);
  const hotkey = process.env.OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY!;
  const recipientColdkey = process.env.OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY!;
  const transferColdkey = await getMappedColdkey(
    new ethers.Wallet(process.env.PRIVATE_KEY!).address,
  );

  const cases: CaseDef[] = [
    {
      case: "USD fill on Sepolia",
      scenario: "P35",
      originInput: "USDC (Subtensor)",
      swapOnOpen: false,
      swapOnFill: false,
      run: async () => {
        const outcome = await tryQuoteAndOpen({
          originChainId: subtensor,
          destinationChainId: sepolia,
          amount,
          outputAssetAddress: usdcAddress(sepolia),
          mode: "noSwap",
          extraEnv: { label: "P35: USDC(subtensor)->USDC(Sepolia)" },
        });
        if (!outcome.openOk || !outcome.orderId || !outcome.txHash) {
          throw new Error(outcome.error ?? "open failed");
        }
        return {
          originChainId: subtensor,
          destinationChainId: sepolia,
          orderId: outcome.orderId,
          txHash: outcome.txHash,
          fillDeadline: outcome.fillDeadline!,
          openedAtMs: outcome.openedAtMs!,
          label: outcome.label,
        };
      },
    },
    {
      case: "WETH fill on Sepolia",
      scenario: "P35-variant",
      originInput: "USDC (Subtensor)",
      swapOnOpen: false,
      swapOnFill: true,
      run: async () => {
        const outputToken = wethAddress(sepolia);
        const outcome = await tryQuoteAndOpen({
          originChainId: subtensor,
          destinationChainId: sepolia,
          amount,
          inputAssetAddress: usdcAddress(subtensor),
          outputAssetAddress: outputToken,
          outputToken,
          mode: "noSwap",
          extraEnv: { label: "P35-variant: USDC(subtensor)->WETH(Sepolia)" },
        });
        if (!outcome.openOk || !outcome.orderId || !outcome.txHash) {
          throw new Error(outcome.error ?? "open failed");
        }
        return {
          originChainId: subtensor,
          destinationChainId: sepolia,
          orderId: outcome.orderId,
          txHash: outcome.txHash,
          fillDeadline: outcome.fillDeadline!,
          openedAtMs: outcome.openedAtMs!,
          label: outcome.label,
        };
      },
    },
    {
      case: "USD fill on Subtensor",
      scenario: "P47",
      originInput: "USDC (Sepolia)",
      swapOnOpen: false,
      swapOnFill: false,
      run: async () => {
        const outputToken = usdcAddress(subtensor);
        const outputAmount = await quoteOutputAmount({
          originChainId: sepolia,
          destinationChainId: subtensor,
          amount,
          inputAssetAddress: usdcAddress(sepolia),
          outputAssetAddress: outputToken,
        });
        return openIntent({
          originChainId: sepolia,
          destinationChainId: subtensor,
          amount,
          outputAmount,
          outputToken,
          mode: "noSwap",
          extraEnv: { label: "P47: USDC(Sepolia)->USDC(subtensor)" },
        });
      },
    },
    {
      case: "wTAO fill on Subtensor",
      scenario: "P46",
      originInput: "USDC (Sepolia)",
      swapOnOpen: false,
      swapOnFill: true,
      run: async () => {
        const outputToken = wethAddress(subtensor);
        const outputAmount = await quoteOutputAmount({
          originChainId: sepolia,
          destinationChainId: subtensor,
          amount,
          inputAssetAddress: usdcAddress(sepolia),
          outputAssetAddress: outputToken,
        });
        return openIntent({
          originChainId: sepolia,
          destinationChainId: subtensor,
          amount,
          outputAmount,
          outputToken,
          mode: "noSwap",
          extraEnv: { label: "P46: USDC(Sepolia)->wTAO(subtensor)" },
        });
      },
    },
    {
      case: "Alpha stake on Subtensor",
      scenario: "P44",
      originInput: "USDC (Sepolia)",
      swapOnOpen: false,
      swapOnFill: true,
      run: async () => {
        const quote = await quoteStakeOutput({
          originChainId: sepolia,
          destinationChainId: subtensor,
          amount: amount,
          netuid,
          delegatorHotkey: hotkey,
          inputAssetAddress: usdcAddress(sepolia),
          recipientColdkey,
        });
        return openIntent({
          originChainId: sepolia,
          destinationChainId: subtensor,
          amount: amount,
          outputAmount: quote.outputAmount,
          outputToken: NATIVE_TOKEN,
          mode: "noSwap",
          extraEnv: {
            label: "P44: USDC(Sepolia)->Subnets",
            ...subtensorEnvFromData(quote.subtensorData),
          },
        });
      },
    },
    {
      case: "Transfer stake on Subtensor",
      scenario: "P43",
      originInput: "USDC (Sepolia)",
      swapOnOpen: false,
      swapOnFill: true,
      run: async () => {
        const quote = await quoteTransferTaoOutput({
          originChainId: sepolia,
          destinationChainId: subtensor,
          amount: amount,
          recipientColdkey: transferColdkey,
          inputAssetAddress: usdcAddress(sepolia),
        });
        return openIntent({
          originChainId: sepolia,
          destinationChainId: subtensor,
          amount: amount,
          outputAmount: quote.outputAmount,
          outputToken: NATIVE_TOKEN,
          mode: "noSwap",
          extraEnv: {
            label: "P43: USDC(Sepolia)->substrate TAO",
            ...subtensorEnvFromData(quote.subtensorData),
          },
        });
      },
    },
  ];

  const rows: GasBenchmarkRow[] = [];
  for (const def of cases) {
    rows.push(await runCase(def));
  }

  printGasReportTables(rows);
  writeGasReportMarkdown(rows);

  const failed = rows.filter((r) => !r.filled || r.fillGasUsed === undefined);
  if (failed.length > 0) {
    failScenario(`${failed.length} of ${rows.length} gas benchmark case(s) failed`);
  }
  passScenario("gas-destination-fills: all 6 cases opened, filled, and gas recorded");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
