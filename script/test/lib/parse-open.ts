import fs from "node:fs";
import path from "node:path";
import { ethers } from "ethers";
import { fullSettlerAddress } from "./chains.js";
import { getRepoRoot } from "./env.js";

const OPEN_EVENT_ABI = [
  "event Open(bytes32 indexed orderId, tuple(address user, uint256 originChainId, uint32 openDeadline, uint32 fillDeadline, bytes32 orderId, tuple(bytes32 token, uint256 amount, bytes32 recipient, uint256 chainId)[] maxSpent, tuple(bytes32 token, uint256 amount, bytes32 recipient, uint256 chainId)[] minReceived, tuple(uint256 destinationChainId, bytes32 destinationSettler, bytes originData)[] fillInstructions) resolvedOrder)",
] as const;

const openEventInterface = new ethers.Interface(OPEN_EVENT_ABI);

type BroadcastRun = {
  transactions?: Array<{ hash?: string; function?: string | null }>;
};

export function requireMatchingOrderIds(
  simulated: string | undefined | null,
  receipt: string,
): void {
  if (simulated && simulated.toLowerCase() !== receipt.toLowerCase()) {
    const message = `Open receipt orderId ${receipt} differs from simulated ${simulated}`;
    // Parallel burst creators advance FullSettler's global orderNonce between simulation and broadcast.
    if (process.env.OPEN_INTENT_ALLOW_ORDER_ID_DRIFT === "1") {
      console.warn(`${message}; using receipt`);
      return;
    }
    throw new Error(message);
  }
}

export function parseTxHashFromOutput(stdout: string, stderr: string): string | null {
  const combined = `${stdout}\n${stderr}`;
  const intentLine = combined.match(/INTENT_OPEN_RESULT txHash=(0x[a-fA-F0-9]{64})/);
  if (intentLine) {
    return intentLine[1];
  }

  const savedTo = parseBroadcastRunPath(stdout, stderr);
  if (savedTo) {
    const fromPath = parseTxHashFromBroadcastFile(savedTo);
    if (fromPath) return fromPath;
  }

  const patterns = [
    /Hash:\s*(0x[a-fA-F0-9]{64})/gi,
    /transaction hash:\s*(0x[a-fA-F0-9]{64})/gi,
    /tx hash:\s*(0x[a-fA-F0-9]{64})/gi,
    /tx:\s*(0x[a-fA-F0-9]{64})/gi,
    /transactionHash[:\s]+(0x[a-fA-F0-9]{64})/gi,
    /"hash"\s*:\s*"(0x[a-fA-F0-9]{64})"/gi,
  ];
  for (const pattern of patterns) {
    const matches = [...combined.matchAll(pattern)];
    if (matches.length > 0) {
      return matches[matches.length - 1][1];
    }
  }
  return null;
}

export function parseBroadcastRunPath(
  stdout: string,
  stderr: string,
): string | null {
  const combined = `${stdout}\n${stderr}`;
  const m = combined.match(
    /Transactions saved to:\s*(\S+OpenIntent\.s\.sol\/\d+\/run[^\s]*\.json)/i,
  );
  return m ? m[1] : null;
}

export function parseFillDeadlineFromOutput(
  stdout: string,
  stderr: string,
): number | null {
  const combined = `${stdout}\n${stderr}`;
  const m = combined.match(/Fill deadline:\s*(\d+)/);
  return m ? Number(m[1]) : null;
}

export function parseOrderIdFromOutput(stdout: string, stderr: string): string | null {
  const combined = `${stdout}\n${stderr}`;
  const m = combined.match(
    /INTENT_OPEN_RESULT txHash=0x[a-fA-F0-9]{64} orderId=(0x[a-fA-F0-9]{64})/,
  );
  if (m) return m[1];
  const orderOnly = combined.match(/INTENT_OPEN_RESULT orderId=(0x[a-fA-F0-9]{64})/);
  return orderOnly ? orderOnly[1] : null;
}

function parseTxHashFromBroadcastFile(filePath: string): string | null {
  if (!fs.existsSync(filePath)) return null;
  const data = JSON.parse(fs.readFileSync(filePath, "utf8")) as BroadcastRun;
  const txs = data.transactions ?? [];
  const openTx = [...txs].reverse().find((tx) => {
    const fn = tx.function ?? "";
    return fn.includes("open(") || fn.includes("open((uint32");
  });
  const hash = openTx?.hash ?? txs[txs.length - 1]?.hash;
  if (hash && /^0x[a-fA-F0-9]{64}$/.test(hash)) return hash;
  return null;
}

export async function parseFillDeadlineFromReceipt(
  provider: ethers.JsonRpcProvider,
  txHash: string,
  originChainId: number,
): Promise<number> {
  const receipt = await provider.getTransactionReceipt(txHash);
  if (!receipt) {
    throw new Error(`No receipt for tx ${txHash}`);
  }
  const settler = fullSettlerAddress(originChainId).toLowerCase();

  for (const log of receipt.logs) {
    if (log.address.toLowerCase() !== settler) continue;
    try {
      const parsed = openEventInterface.parseLog({
        topics: log.topics as string[],
        data: log.data,
      });
      if (parsed?.name === "Open") {
        const resolved = parsed.args.resolvedOrder;
        return Number(resolved.fillDeadline);
      }
    } catch {
      // not an Open log on this emitter
    }
  }
  throw new Error(`Open event not found in receipt ${txHash} on settler ${settler}`);
}

export async function parseOrderIdFromReceipt(
  provider: ethers.JsonRpcProvider,
  txHash: string,
  originChainId: number,
): Promise<string> {
  const receipt = await provider.getTransactionReceipt(txHash);
  if (!receipt) {
    throw new Error(`No receipt for tx ${txHash}`);
  }
  const settler = fullSettlerAddress(originChainId).toLowerCase();

  for (const log of receipt.logs) {
    if (log.address.toLowerCase() !== settler) continue;
    if (log.topics.length >= 2) {
      return log.topics[1];
    }
  }
  throw new Error(`Open event not found in receipt ${txHash} on settler ${settler}`);
}

export async function resolveOpenResult(
  provider: ethers.JsonRpcProvider,
  originChainId: number,
  stdout: string,
  stderr: string,
): Promise<{
  txHash: string;
  orderId: string;
  fillDeadline: number;
  openedAtMs: number;
  openBlock: number;
}> {
  const orderIdFromOutput = parseOrderIdFromOutput(stdout, stderr);
  let txHash = parseTxHashFromOutput(stdout, stderr);

  if (!txHash) {
    const runPath = parseBroadcastRunPath(stdout, stderr);
    if (runPath) {
      const resolved = path.isAbsolute(runPath)
        ? runPath
        : path.join(getRepoRoot(), runPath);
      txHash = parseTxHashFromBroadcastFile(resolved);
    }
  }

  if (!txHash) {
    throw new Error(
      "Could not parse transaction hash from open output (expected INTENT_OPEN_RESULT or Transactions saved to: .../run*.json from this run)",
    );
  }

  const receipt = await provider.getTransactionReceipt(txHash);
  if (!receipt) {
    throw new Error(`No receipt for open tx ${txHash}`);
  }
  if (receipt.status !== 1) {
    throw new Error(
      `Open tx ${txHash} reverted on chain (fillDeadline may have passed before broadcast; increase OPEN_INTENT_FILL_DEADLINE_OFFSET_SECONDS)`,
    );
  }

  const orderId = await parseOrderIdFromReceipt(provider, txHash, originChainId);
  requireMatchingOrderIds(orderIdFromOutput, orderId);

  let fillDeadline = parseFillDeadlineFromOutput(stdout, stderr);
  if (fillDeadline === null) {
    fillDeadline = await parseFillDeadlineFromReceipt(
      provider,
      txHash,
      originChainId,
    );
  }

  const block = await provider.getBlock(receipt.blockNumber);
  if (!block) {
    throw new Error(`Block ${receipt.blockNumber} not found for open tx ${txHash}`);
  }

  return {
    txHash,
    orderId,
    fillDeadline,
    openedAtMs: block.timestamp * 1000,
    openBlock: receipt.blockNumber,
  };
}
