import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { ethers } from "ethers";
import { CHAIN_NAMES, rpcUrlForChainId, usdcAddress } from "../lib/chains.js";
import { requireTestEnv } from "../lib/env.js";
import {
  orderStatusName,
  refundCheckSnapshot,
  type RefundCheckSnapshot,
} from "../lib/monitor-intent.js";
import { failScenario, passScenario } from "../lib/report.js";

const FIXTURE_PATH = path.resolve(
  path.dirname(fileURLToPath(import.meta.url)),
  "../fixtures/s2-refund-intents.json",
);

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
  /** Present on fixtures written by updated s2-refund. */
  refundTo?: string;
  usdcBefore?: string;
  /** Gross USDC expected at refundTo (principal + protocol fee). */
  expectedRefund?: string;
};

type VerifyOutcome =
  | "refunded"
  | "not_refunded"
  | "waiting"
  | "filled_instead"
  | "claimed"
  | "wrong_recipient";

type IntentCheck = {
  rec: RefundRecord;
  outcome: VerifyOutcome;
  snapshot: RefundCheckSnapshot | null;
  secondsPastDeadline: number;
  note: string;
};

function chainLabel(chainId: number): string {
  const name = CHAIN_NAMES[chainId as keyof typeof CHAIN_NAMES];
  return name ? `${name}` : String(chainId);
}

function routeLabel(rec: RefundRecord): string {
  return `${chainLabel(rec.originChainId)} -> ${chainLabel(rec.destinationChainId)}`;
}

/** Plain-language meaning of on-chain orderStatus on the origin settler. */
function explainOriginStatus(status: number): string {
  switch (status) {
    case 0:
      return "None — order does not exist on this chain";
    case 1:
      return "Deposited — user funds are still locked on origin (fill or refund not finished)";
    case 2:
      return "Claimed — settled on origin (not used on standard FullSettler refund path)";
    case 3:
      return "Refunded — deposit returned on origin after deadline";
    default:
      return `Unknown status ${status}`;
  }
}

async function usdcBalance(chainId: number, account: string): Promise<bigint> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(chainId));
  const usdc = new ethers.Contract(usdcAddress(chainId), ERC20_BALANCE_ABI, provider);
  return usdc.balanceOf(account) as Promise<bigint>;
}

async function classifyIntent(
  rec: RefundRecord,
  snapshot: RefundCheckSnapshot,
  now: number,
): Promise<IntentCheck> {
  const secondsPastDeadline = now - rec.fillDeadline;

  if (now < rec.fillDeadline) {
    return {
      rec,
      outcome: "waiting",
      snapshot,
      secondsPastDeadline,
      note: `fill deadline in ${-secondsPastDeadline}s — too early to expect refund`,
    };
  }

  if (snapshot.originStatus === 3) {
    if (rec.refundTo && rec.usdcBefore !== undefined) {
      const before = BigInt(rec.usdcBefore);
      const after = await usdcBalance(rec.originChainId, rec.refundTo);
      const delta = after - before;
      const expected =
        rec.expectedRefund !== undefined ? BigInt(rec.expectedRefund) : 0n;
      if (expected > 0n) {
        if (delta < expected) {
          return {
            rec,
            outcome: "wrong_recipient",
            snapshot,
            secondsPastDeadline,
            note:
              `origin Refunded but USDC delta at refundTo ${rec.refundTo} ` +
              `is ${delta} < expectedRefund ${expected} (before=${before} after=${after})`,
          };
        }
      } else if (after <= before) {
        return {
          rec,
          outcome: "wrong_recipient",
          snapshot,
          secondsPastDeadline,
          note: `origin Refunded but USDC at refundTo ${rec.refundTo} did not increase (before=${before} after=${after})`,
        };
      }
      return {
        rec,
        outcome: "refunded",
        snapshot,
        secondsPastDeadline,
        note:
          `refunded to ${rec.refundTo}; USDC ${before} -> ${after} (delta=${delta}` +
          (expected > 0n ? `, expected>=${expected}` : "") +
          ")" +
          (snapshot.destinationFilled ? " (also filled on destination — unusual for s2)" : ""),
      };
    }
    return {
      rec,
      outcome: "refunded",
      snapshot,
      secondsPastDeadline,
      note: snapshot.destinationFilled
        ? "refunded on origin (was also filled on destination — unusual for s2)"
        : "refunded on origin; was not filled on destination",
    };
  }

  if (snapshot.destinationFilled) {
    return {
      rec,
      outcome: "filled_instead",
      snapshot,
      secondsPastDeadline,
      note: `origin is still ${orderStatusName(snapshot.originStatus)} — solver filled on destination; refund should not happen`,
    };
  }

  if (snapshot.originStatus === 2) {
    return {
      rec,
      outcome: "claimed",
      snapshot,
      secondsPastDeadline,
      note: "origin marked Claimed — not the s2 unfillable-refund path",
    };
  }

  return {
    rec,
    outcome: "not_refunded",
    snapshot,
    secondsPastDeadline,
    note: `${explainOriginStatus(snapshot.originStatus)}; deadline passed ${secondsPastDeadline}s ago — run refund() on origin`,
  };
}

const OUTCOME_LABEL: Record<VerifyOutcome, string> = {
  refunded: "REFUNDED",
  not_refunded: "NOT REFUNDED",
  waiting: "WAITING",
  filled_instead: "FILLED (not refund)",
  claimed: "CLAIMED",
  wrong_recipient: "WRONG RECIPIENT",
};

function printSummary(checks: IntentCheck[]): void {
  console.log("\n=== s2 refund verify ===");
  console.log(
    "route                      | result           | origin on-chain      | dest filled | note",
  );
  for (const c of checks) {
    const route = routeLabel(c.rec).padEnd(26);
    const result = OUTCOME_LABEL[c.outcome].padEnd(16);
    const origin =
      c.snapshot === null
        ? "—"
        : orderStatusName(c.snapshot.originStatus).padEnd(20);
    const filled =
      c.snapshot === null ? "—" : c.snapshot.destinationFilled ? "yes" : "no ";
    const id = c.rec.orderId.slice(0, 10) + "…";
    console.log(`${route} | ${result} | ${origin} | ${filled}        | ${c.note}`);
    console.log(
      `  orderId ${id}  open tx ${c.rec.txHash.slice(0, 12)}…` +
        (c.rec.refundTo ? `  refundTo ${c.rec.refundTo}` : ""),
    );
  }

  const refunded = checks.filter((c) => c.outcome === "refunded");
  const notRefunded = checks.filter((c) => c.outcome === "not_refunded");
  const waiting = checks.filter((c) => c.outcome === "waiting");
  const other = checks.filter(
    (c) =>
      c.outcome !== "refunded" &&
      c.outcome !== "not_refunded" &&
      c.outcome !== "waiting",
  );

  console.log(
    `\n${refunded.length} refunded, ${notRefunded.length} not refunded, ${waiting.length} waiting for deadline` +
      (other.length > 0 ? `, ${other.length} other` : ""),
  );
}

async function main(): Promise<void> {
  requireTestEnv();
  if (!fs.existsSync(FIXTURE_PATH)) {
    failScenario(`Missing fixture ${FIXTURE_PATH}; run s2-refund first`);
  }

  const records = JSON.parse(fs.readFileSync(FIXTURE_PATH, "utf8")) as RefundRecord[];
  if (records.length === 0) {
    failScenario("s2 fixture is empty");
  }

  const now = Math.floor(Date.now() / 1000);
  const checks: IntentCheck[] = [];

  for (const rec of records) {
    const snapshot = await refundCheckSnapshot(
      rec.originChainId,
      rec.destinationChainId,
      rec.orderId,
    );
    checks.push(await classifyIntent(rec, snapshot, now));
  }

  printSummary(checks);

  const due = checks.filter((c) => c.outcome !== "waiting");
  const failures = due.filter((c) => c.outcome !== "refunded");

  if (failures.length > 0) {
    const lines = failures.map(
      (c) =>
        `  ${routeLabel(c.rec)}: ${OUTCOME_LABEL[c.outcome]} — ${c.note}`,
    );
    failScenario(
      `${failures.length} of ${due.length} intent(s) past deadline are not refunded:\n${lines.join("\n")}`,
    );
  }

  if (checks.some((c) => c.outcome === "waiting")) {
    const n = checks.filter((c) => c.outcome === "waiting").length;
    console.log(`${n} intent(s) not yet past fillDeadline — re-run later for those`);
  }

  passScenario(
    `s2-refund-verify: all ${due.length} intent(s) past deadline are refunded`,
  );
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
