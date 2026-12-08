import { ethers } from "ethers";
import { fullSettlerAddress, rpcUrlForChainId } from "./chains.js";
import { blockTimeSecForChain } from "./block-time.js";
import { FULL_SETTLER_FILL_ABI } from "./constants.js";

const ORDER_DATA_TYPE =
  "tuple(address user,uint32 fillDeadline,address inputToken,uint256 inputAmount,address outputToken,uint256 outputAmount,uint256 originChainId,uint256 destinationChainId,bytes32 recipient,bytes32 destinationSettler,bytes subtensorData,uint256 nonce,address refundTo)";

const SWAP_DATA_TYPE =
  "tuple(uint24 poolFee,address inputToken,uint256 inputAmount,uint32 swapDeadline,address refundAddress)";

const fillInterface = new ethers.Interface(FULL_SETTLER_FILL_ABI);

/** Max inclusive block span per `eth_getLogs` (Alchemy free tier = 10). */
const DEFAULT_GET_LOGS_BLOCK_RANGE = 10;

function getLogsBlockRange(): number {
  const raw = process.env.INTENT_GET_LOGS_BLOCK_RANGE?.trim();
  if (!raw) return DEFAULT_GET_LOGS_BLOCK_RANGE;
  const n = Number(raw);
  if (!Number.isFinite(n) || n < 1) return DEFAULT_GET_LOGS_BLOCK_RANGE;
  return Math.floor(n);
}

const DEFAULT_FILL_LOG_SCAN_BLOCKS = 5_000;

function fillLogScanBlocks(): number {
  const raw = process.env.INTENT_FILL_LOG_SCAN_BLOCKS?.trim();
  if (!raw) return DEFAULT_FILL_LOG_SCAN_BLOCKS;
  const n = Number(raw);
  if (!Number.isFinite(n) || n < 1) return DEFAULT_FILL_LOG_SCAN_BLOCKS;
  return Math.floor(n);
}

/** Estimate a from-block on this chain for a wall-clock open time (one `getBlock` call). */
async function estimateFromBlockFromTimestamp(
  provider: ethers.JsonRpcProvider,
  hintTimestampSec: number,
  blockTimeSec: number,
): Promise<number> {
  const latest = await provider.getBlock("latest");
  if (!latest) throw new Error("Could not fetch latest block");
  if (hintTimestampSec >= latest.timestamp) return latest.number;

  const ageSec = latest.timestamp - hintTimestampSec;
  const marginBlocks = 50;
  const estimatedBack = Math.ceil(ageSec / blockTimeSec) + marginBlocks;
  return Math.max(0, latest.number - estimatedBack);
}

async function resolveFromBlock(
  provider: ethers.JsonRpcProvider,
  chainId: number,
  options?: {
    fromBlock?: number;
    hintTimestampSec?: number;
    /** Origin-chain open block; only use when scanning the same chain as the open tx. */
    openBlock?: number;
    sameChainOpen?: boolean;
  },
): Promise<number> {
  if (options?.fromBlock !== undefined) return options.fromBlock;
  if (options?.sameChainOpen && options?.openBlock !== undefined) {
    return Math.max(0, options.openBlock);
  }

  const hintSec = options?.hintTimestampSec;
  if (hintSec !== undefined) {
    const blockTimeSec = blockTimeSecForChain(chainId);
    try {
      return await estimateFromBlockFromTimestamp(
        provider,
        hintSec,
        blockTimeSec,
      );
    } catch {
      // fall through to recent-window scan
    }
  }

  const latest = await provider.getBlockNumber();
  return Math.max(0, latest - fillLogScanBlocks());
}

async function findIntentFilledInRange(
  provider: ethers.JsonRpcProvider,
  settler: string,
  orderId: string,
  fromBlock: number,
  toBlock: number,
): Promise<{ txHash: string; blockNumber: number; solver: string } | null> {
  const target = orderId.toLowerCase();
  const topic = fillInterface.getEvent("IntentFilled")!.topicHash;
  const range = getLogsBlockRange();
  let start = fromBlock;

  while (start <= toBlock) {
    const end = Math.min(start + range - 1, toBlock);
    const batch = await provider.getLogs({
      address: settler,
      topics: [topic],
      fromBlock: start,
      toBlock: end,
    });

    for (const log of batch) {
      const parsed = fillInterface.parseLog(log);
      if (!parsed) continue;
      const eventOrderId = orderIdFromEventOrder(parsed.args.order);
      if (eventOrderId.toLowerCase() === target) {
        return {
          txHash: log.transactionHash,
          blockNumber: log.blockNumber,
          solver: String(parsed.args.solver),
        };
      }
    }

    start = end + 1;
  }

  return null;
}

export type DecodedFillTx = {
  fillTxHash: string;
  fillBlockNumber: number;
  solver: string;
  fillerDataLength: number;
  swapPoolFee?: number;
  swapInputToken?: string;
  swapInputAmountMaxRaw?: string;
  swapRefundAddress?: string;
  /** USDC (or swap input token) net sent from solver to settler for the swap. */
  swapInputTransferredRaw?: string;
  /** Estimated USDC consumed by swap (max minus refund to refundAddress). */
  swapUsdcSpentRaw?: string;
  msgValueWei?: string;
};

function orderIdFromEventOrder(order: ethers.Result): string {
  const tuple = [
    order.user,
    order.fillDeadline,
    order.inputToken,
    order.inputAmount,
    order.outputToken,
    order.outputAmount,
    order.originChainId,
    order.destinationChainId,
    order.recipient,
    order.destinationSettler,
    order.subtensorData,
    order.nonce,
    order.refundTo,
  ];
  return ethers.keccak256(
    ethers.AbiCoder.defaultAbiCoder().encode([ORDER_DATA_TYPE], [tuple]),
  );
}

/**
 * Find the IntentFilled log for `orderId` on the destination settler.
 * Scans from open block / hint timestamp through latest in small `eth_getLogs` batches.
 */
export async function findIntentFilledLog(
  destinationChainId: number,
  orderId: string,
  options?: {
    fromBlock?: number;
    hintTimestampSec?: number;
    openBlock?: number;
    sameChainOpen?: boolean;
  },
): Promise<{ txHash: string; blockNumber: number; solver: string } | null> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(destinationChainId));
  const settler = fullSettlerAddress(destinationChainId);

  const fromBlock = await resolveFromBlock(provider, destinationChainId, options);
  const toBlock = await provider.getBlockNumber();
  if (fromBlock > toBlock) return null;

  return findIntentFilledInRange(provider, settler, orderId, fromBlock, toBlock);
}

function sumTransfersTo(
  receipt: ethers.TransactionReceipt,
  token: string,
  to: string,
): bigint {
  const iface = new ethers.Interface([
    "event Transfer(address indexed from, address indexed to, uint256 value)",
  ]);
  const target = to.toLowerCase();
  let total = 0n;
  for (const log of receipt.logs) {
    if (log.address.toLowerCase() !== token.toLowerCase()) continue;
    try {
      const parsed = iface.parseLog(log);
      if (!parsed || parsed.name !== "Transfer") continue;
      if (String(parsed.args.to).toLowerCase() === target) {
        total += BigInt(parsed.args.value);
      }
    } catch {
      // not a Transfer event
    }
  }
  return total;
}

function sumTransfersFromTo(
  receipt: ethers.TransactionReceipt,
  token: string,
  from: string,
  to: string,
): bigint {
  const iface = new ethers.Interface([
    "event Transfer(address indexed from, address indexed to, uint256 value)",
  ]);
  const source = from.toLowerCase();
  const dest = to.toLowerCase();
  let total = 0n;
  for (const log of receipt.logs) {
    if (log.address.toLowerCase() !== token.toLowerCase()) continue;
    try {
      const parsed = iface.parseLog(log);
      if (!parsed || parsed.name !== "Transfer") continue;
      if (
        String(parsed.args.from).toLowerCase() === source &&
        String(parsed.args.to).toLowerCase() === dest
      ) {
        total += BigInt(parsed.args.value);
      }
    } catch {
      // not a Transfer event
    }
  }
  return total;
}

/** Net swap input consumed: transferred to settler minus refund. Zero if fully refunded. */
export function netSwapSpent(transferred: bigint, refund: bigint): bigint {
  return transferred > refund ? transferred - refund : 0n;
}

/** Decode fill transaction input and estimate swap USDC spend from token transfers. */
export async function decodeFillTransaction(
  destinationChainId: number,
  fillTxHash: string,
): Promise<DecodedFillTx> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(destinationChainId));
  const settler = fullSettlerAddress(destinationChainId);
  const tx = await provider.getTransaction(fillTxHash);
  const receipt = await provider.getTransactionReceipt(fillTxHash);
  if (!tx || !receipt) {
    throw new Error(`Missing tx or receipt for fill ${fillTxHash}`);
  }

  const parsed = fillInterface.parseTransaction({
    data: tx.data,
    value: tx.value,
  });
  if (!parsed || parsed.name !== "fill") {
    throw new Error(`Tx ${fillTxHash} is not a fill() call`);
  }

  const fillerData = parsed.args.fillerData as string;
  const fillerBytes = ethers.getBytes(fillerData);
  const result: DecodedFillTx = {
    fillTxHash,
    fillBlockNumber: receipt.blockNumber,
    solver: String(tx.from),
    fillerDataLength: fillerBytes.length,
    msgValueWei: tx.value.toString(),
  };

  if (fillerBytes.length === 0) return result;

  const swapData = ethers.AbiCoder.defaultAbiCoder().decode(
    [SWAP_DATA_TYPE],
    fillerData,
  )[0] as {
    poolFee: number;
    inputToken: string;
    inputAmount: bigint;
    swapDeadline: number;
    refundAddress: string;
  };

  result.swapPoolFee = Number(swapData.poolFee);
  result.swapInputToken = ethers.getAddress(swapData.inputToken);
  result.swapInputAmountMaxRaw = swapData.inputAmount.toString();
  result.swapRefundAddress = ethers.getAddress(swapData.refundAddress);

  const toSettler = sumTransfersTo(receipt, swapData.inputToken, settler);
  result.swapInputTransferredRaw = toSettler.toString();

  const refundFromSettler = sumTransfersFromTo(
    receipt,
    swapData.inputToken,
    settler,
    swapData.refundAddress,
  );
  const spent = netSwapSpent(toSettler, refundFromSettler);
  result.swapUsdcSpentRaw = spent.toString();

  return result;
}

export async function fetchFillTxDetails(
  destinationChainId: number,
  orderId: string,
  options?: {
    hintTimestampSec?: number;
    openBlock?: number;
    originChainId?: number;
  },
): Promise<DecodedFillTx | null> {
  const sameChainOpen =
    options?.originChainId !== undefined &&
    options.originChainId === destinationChainId;
  const found = await findIntentFilledLog(destinationChainId, orderId, {
    hintTimestampSec: options?.hintTimestampSec,
    openBlock: options?.openBlock,
    sameChainOpen,
  });
  if (!found) return null;
  return decodeFillTransaction(destinationChainId, found.txHash);
}
