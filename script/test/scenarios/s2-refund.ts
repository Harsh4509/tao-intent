import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { ethers } from "ethers";
import { requireBroadcastEnv } from "../lib/env.js";
import { SMALLEST_OPEN_AMOUNT } from "../lib/constants.js";
import { meshDestinationChains, meshOriginChains } from "../lib/intent-env.js";
import { openIntent } from "../lib/open-intent.js";
import { quoteOutputAmount, doubleAmount } from "../lib/quote.js";
import { rpcUrlForChainId, usdcAddress } from "../lib/chains.js";
import { waitForDeposited } from "../lib/monitor-intent.js";
import { failScenario, passScenario } from "../lib/report.js";

const FIXTURE_PATH = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../fixtures/s2-refund-intents.json",
);

/** Stage SOLVER_2 — default non-user refundTo for s2 / CI. */
const DEFAULT_REFUND_TO = "0x125aaDcC9897e92eb00b82A17757f0A821081aC6";

const ERC20_BALANCE_ABI = [
  "function balanceOf(address account) view returns (uint256)",
] as const;

type RefundRecord = {
  orderId: string;
  originChainId: number;
  destinationChainId: number;
  fillDeadline: number;
  openedAt: string;
  txHash: string;
  refundTo: string;
  usdcBefore: string;
  /** Gross USDC refunded on origin (principal + protocol fee). */
  expectedRefund: string;
};

async function usdcBalance(chainId: number, account: string): Promise<bigint> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(chainId));
  const usdc = new ethers.Contract(usdcAddress(chainId), ERC20_BALANCE_ABI, provider);
  return usdc.balanceOf(account) as Promise<bigint>;
}

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const amount = SMALLEST_OPEN_AMOUNT.toString();
  // refund() pays gross (net escrow + orderFee) back to refundTo.
  const expectedRefund = amount;
  const refundTo = ethers.getAddress(
    process.env.OPEN_INTENT_REFUND_TO?.trim() || DEFAULT_REFUND_TO,
  );
  if (refundTo === ethers.ZeroAddress) {
    failScenario("OPEN_INTENT_REFUND_TO must be a non-zero address");
  }
  console.log(`s2: refundTo=${refundTo} expectedRefund=${expectedRefund}`);

  const records: RefundRecord[] = [];

  let destIndex = 0;
  const destinations = meshDestinationChains();
  for (const origin of meshOriginChains()) {
    const destCandidates = destinations.filter((d) => d !== origin);
    const dest = destCandidates[destIndex % destCandidates.length];
    destIndex += 1;

    const quoted = await quoteOutputAmount({
      originChainId: origin,
      destinationChainId: dest,
      amount,
      inputAssetAddress: usdcAddress(origin),
      outputAssetAddress: usdcAddress(dest),
    });

    const usdcBefore = (await usdcBalance(origin, refundTo)).toString();

    const open = await openIntent({
      originChainId: origin,
      destinationChainId: dest,
      amount,
      outputAmount: doubleAmount(quoted),
      mode: "noSwap",
      extraEnv: {
        label: `s2-unfillable-${origin}`,
        // Must exceed forge broadcast delay (approve + open txs vs simulation block time).
        OPEN_INTENT_FILL_DEADLINE_OFFSET_SECONDS: "120",
        OPEN_INTENT_REFUND_TO: refundTo,
      },
    });

    const status = await waitForDeposited(origin, open.orderId);
    if (status !== 1) {
      failScenario(
        `s2: expected Deposited (1) on chain ${origin}, got ${status}`,
      );
    }

    records.push({
      orderId: open.orderId,
      originChainId: origin,
      destinationChainId: dest,
      fillDeadline: open.fillDeadline,
      openedAt: new Date().toISOString(),
      txHash: open.txHash,
      refundTo,
      usdcBefore,
      expectedRefund,
    });
    console.log(
      `s2: opened unfillable intent on ${origin} orderId=${open.orderId} refundTo=${refundTo}`,
    );
  }

  fs.writeFileSync(FIXTURE_PATH, `${JSON.stringify(records, null, 2)}\n`);
  passScenario(
    `s2-refund: ${records.length} unfillable intents recorded in ${FIXTURE_PATH}`,
  );
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
