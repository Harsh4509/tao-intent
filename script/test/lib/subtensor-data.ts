import { ethers } from "ethers";

export enum SubtensorOperation {
  None = 0,
  AlphaStake = 1,
  TransferTao = 2,
}

export type SubtensorData = {
  operationType: SubtensorOperation;
  netuid: number;
  delegatorHotkey: string;
  recipientColdkey: string;
  amount: bigint;
};

export function decodeSubtensorData(encoded: string): SubtensorData {
  const decoded = ethers.AbiCoder.defaultAbiCoder().decode(
    ["tuple(uint8,uint32,bytes32,bytes32,uint256)"],
    encoded,
  )[0];

  return {
    operationType: Number(decoded[0]) as SubtensorOperation,
    netuid: Number(decoded[1]),
    delegatorHotkey: decoded[2],
    recipientColdkey: decoded[3],
    amount: decoded[4],
  };
}

export function subtensorEnvFromData(data: SubtensorData): Record<string, string> {
  const operation =
    data.operationType === SubtensorOperation.TransferTao ? "transfer_tao" : "alpha_stake";
  const netuid = String(data.netuid);
  const amount = data.amount.toString();
  return {
    OPEN_INTENT_SUBTENSOR_OPERATION: operation,
    OPEN_INTENT_SUBTENSOR_NETUID: netuid,
    OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY: data.delegatorHotkey,
    OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY: data.recipientColdkey,
    OPEN_INTENT_SUBTENSOR_AMOUNT: amount,
    // Legacy aliases — open-intent-direct stake-input reads ALPHA_*; clearOpenEnv strips them from process.env.
    OPEN_INTENT_ALPHA_NETUID: netuid,
    OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY: data.delegatorHotkey,
    OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY: data.recipientColdkey,
    OPEN_INTENT_ALPHA_AMOUNT: amount,
  };
}

function operationFromEnv(): SubtensorOperation {
  const raw =
    process.env.OPEN_INTENT_SUBTENSOR_OPERATION ??
    process.env.OPEN_INTENT_ALPHA_IS_STAKE ??
    "";
  const lower = raw.toLowerCase();
  if (!lower || lower === "none" || lower === "false" || lower === "0") {
    return SubtensorOperation.None;
  }
  if (lower === "alpha_stake" || lower === "stake" || lower === "true" || lower === "1") {
    return SubtensorOperation.AlphaStake;
  }
  if (lower === "transfer_tao" || lower === "2") {
    return SubtensorOperation.TransferTao;
  }
  throw new Error(
    "OPEN_INTENT_SUBTENSOR_OPERATION must be none, alpha_stake, transfer_tao, or 0/1/2",
  );
}

function envOrLegacy(primary: string, legacy: string): string | undefined {
  return process.env[primary] ?? process.env[legacy];
}

export function subtensorDataFromEnv(overrides?: Partial<{
  amount: string | bigint;
  operationType: SubtensorOperation;
}>): string {
  const operationType = overrides?.operationType ?? operationFromEnv();
  if (operationType === SubtensorOperation.None) {
    return "0x";
  }

  const recipientColdkey = envOrLegacy(
    "OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY",
    "OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY",
  );

  if (operationType === SubtensorOperation.TransferTao) {
    if (!recipientColdkey) {
      throw new Error("TransferTao requires OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY");
    }
    return ethers.AbiCoder.defaultAbiCoder().encode(
      ["tuple(uint8,uint32,bytes32,bytes32,uint256)"],
      [[SubtensorOperation.TransferTao, 0, ethers.ZeroHash, recipientColdkey, 0n]],
    );
  }

  const netuid = Number(envOrLegacy("OPEN_INTENT_SUBTENSOR_NETUID", "OPEN_INTENT_ALPHA_NETUID"));
  const delegatorHotkey = envOrLegacy(
    "OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY",
    "OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY",
  );
  const amount = overrides?.amount ?? envOrLegacy("OPEN_INTENT_SUBTENSOR_AMOUNT", "OPEN_INTENT_ALPHA_AMOUNT");

  if (!Number.isInteger(netuid) || !delegatorHotkey || !recipientColdkey || !amount) {
    throw new Error(
      "AlphaStake requires OPEN_INTENT_SUBTENSOR_NETUID, OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY, OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY, OPEN_INTENT_SUBTENSOR_AMOUNT",
    );
  }

  return ethers.AbiCoder.defaultAbiCoder().encode(
    ["tuple(uint8,uint32,bytes32,bytes32,uint256)"],
    [
      [
        SubtensorOperation.AlphaStake,
        netuid,
        delegatorHotkey,
        recipientColdkey,
        BigInt(amount),
      ],
    ],
  );
}

export function subtensorEnv(overrides: Partial<Record<string, string>> = {}): NodeJS.ProcessEnv {
  return {
    OPEN_INTENT_SUBTENSOR_OPERATION: "alpha_stake",
    OPEN_INTENT_SUBTENSOR_NETUID: process.env.OPEN_INTENT_SUBTENSOR_NETUID ?? process.env.OPEN_INTENT_ALPHA_NETUID ?? "",
    OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY:
      process.env.OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY ?? process.env.OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY ?? "",
    OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY:
      process.env.OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY ?? process.env.OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY ?? "",
    OPEN_INTENT_SUBTENSOR_AMOUNT:
      process.env.OPEN_INTENT_SUBTENSOR_AMOUNT ?? process.env.OPEN_INTENT_ALPHA_AMOUNT ?? "",
    ...overrides,
  };
}

/** @deprecated Use subtensorEnv */
export const stakeEnv = subtensorEnv;

/** Alpha stake amounts use 9 decimal places on Subtensor (1 alpha = 1e9 base units). */
export const ALPHA_DECIMALS = 9n;

export function alphaUnitsToRaw(units: bigint): bigint {
  return units * 10n ** ALPHA_DECIMALS;
}
