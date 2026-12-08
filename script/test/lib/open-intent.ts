import { spawnSync } from "node:child_process";
import { ethers } from "ethers";
import path from "node:path";
import { getRepoRoot } from "./env.js";
import { rpcUrlForChainId } from "./chains.js";
import { SEPOLIA } from "./constants.js";
import { isSubtensorChain } from "./intent-env.js";
import { resolveOpenResult } from "./parse-open.js";
import type { OpenResult } from "./report.js";

export type OpenMode = "noSwap" | "withSwap" | "nativeSwap" | "stakeInput";

export type OpenIntentParams = {
  originChainId: number;
  destinationChainId: number;
  amount?: string;
  outputAmount?: string;
  outputToken?: string;
  swapInputAmount?: string;
  inputToken?: string;
  poolFee?: string;
  maxProtocolFeeBps?: string;
  extraEnv?: Record<string, string>;
  mode?: OpenMode;
  expectFailure?: boolean;
};

const OPEN_ENV_KEYS = [
  "OPEN_INTENT_DESTINATION_CHAIN_ID",
  "OPEN_INTENT_ORIGIN_CHAIN_ID",
  "OPEN_INTENT_AMOUNT",
  "OPEN_INTENT_OUTPUT_AMOUNT",
  "OPEN_INTENT_OUTPUT_TOKEN",
  "OPEN_INTENT_SWAP_INPUT_AMOUNT",
  "OPEN_INTENT_INPUT_TOKEN",
  "OPEN_INTENT_POOL_FEE",
  "OPEN_INTENT_MAX_PROTOCOL_FEE_BPS",
  "OPEN_INTENT_USE_NATIVE_INPUT",
  "OPEN_INTENT_STAKE_INPUT",
  "OPEN_INTENT_ALPHA_IS_STAKE",
  "OPEN_INTENT_ALPHA_NETUID",
  "OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY",
  "OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY",
  "OPEN_INTENT_ALPHA_AMOUNT",
  "OPEN_INTENT_SUBTENSOR_OPERATION",
  "OPEN_INTENT_SUBTENSOR_NETUID",
  "OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY",
  "OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY",
  "OPEN_INTENT_SUBTENSOR_AMOUNT",
  "OPEN_INTENT_FILL_DEADLINE_OFFSET_SECONDS",
  "OPEN_INTENT_REFUND_TO",
] as const;

function clearOpenEnv(base: NodeJS.ProcessEnv): NodeJS.ProcessEnv {
  const env = { ...base };
  for (const key of OPEN_ENV_KEYS) {
    delete env[key];
  }
  return env;
}

function buildOpenEnv(params: OpenIntentParams): NodeJS.ProcessEnv {
  const env = clearOpenEnv(process.env);
  env.OPEN_INTENT_DESTINATION_CHAIN_ID = String(params.destinationChainId);
  env.OPEN_INTENT_ORIGIN_CHAIN_ID = String(params.originChainId);
  if (params.amount) env.OPEN_INTENT_AMOUNT = params.amount;
  if (params.outputAmount) env.OPEN_INTENT_OUTPUT_AMOUNT = params.outputAmount;
  if (params.outputToken) env.OPEN_INTENT_OUTPUT_TOKEN = params.outputToken;
  if (params.swapInputAmount) env.OPEN_INTENT_SWAP_INPUT_AMOUNT = params.swapInputAmount;
  if (params.inputToken) env.OPEN_INTENT_INPUT_TOKEN = params.inputToken;
  if (params.poolFee) env.OPEN_INTENT_POOL_FEE = params.poolFee;
  if (params.maxProtocolFeeBps) {
    env.OPEN_INTENT_MAX_PROTOCOL_FEE_BPS = params.maxProtocolFeeBps;
  }
  if (params.mode === "nativeSwap") {
    env.OPEN_INTENT_USE_NATIVE_INPUT = "1";
  }
  if (params.mode === "stakeInput") {
    env.OPEN_INTENT_STAKE_INPUT = "1";
    env.OPEN_INTENT_ALPHA_IS_STAKE = "true";
  }
  if (params.extraEnv) {
    Object.assign(env, params.extraEnv);
  }
  return env;
}

function forgeSig(mode: OpenMode): string {
  switch (mode) {
    case "nativeSwap":
      return "runWithNativeSwap()";
    case "withSwap":
      return "runWithSwap()";
    default:
      return "runNoSwap()";
  }
}

export async function openIntent(params: OpenIntentParams): Promise<OpenResult> {
  const repoRoot = getRepoRoot();
  const mode = params.mode ?? "noSwap";
  const env = buildOpenEnv(params);
  const originChainId = params.originChainId;

  let result: ReturnType<typeof spawnSync>;

  if (isSubtensorChain(originChainId)) {
    result = spawnSync("node", ["script/js/open-intent-direct.js"], {
      cwd: repoRoot,
      env,
      encoding: "utf8",
    });
  } else {
    const rpcUrl = rpcUrlForChainId(originChainId);
    const privateKey = process.env.PRIVATE_KEY;
    if (!privateKey) throw new Error("PRIVATE_KEY is required");

    result = spawnSync(
      "forge",
      [
        "script",
        "script/OpenIntent.s.sol:OpenIntent",
        "--sig",
        forgeSig(mode),
        "--rpc-url",
        rpcUrl,
        "--broadcast",
        "--private-key",
        privateKey,
        // Same Glamsterdam gas margin as open-intent-random-once.sh.
        ...(originChainId === SEPOLIA
          ? ["--evm-version", "amsterdam", "--gas-estimate-multiplier", "300"]
          : []),
      ],
      { cwd: repoRoot, env, encoding: "utf8" },
    );
  }

  const stdout = String(result.stdout ?? "");
  const stderr = String(result.stderr ?? "");
  const combined = `${stdout}\n${stderr}`;
  if (params.expectFailure) {
    if (result.status === 0) {
      throw new Error("Expected open to fail but command succeeded");
    }
    return {
      originChainId,
      destinationChainId: params.destinationChainId,
      orderId: ethers.ZeroHash,
      txHash: ethers.ZeroHash,
      fillDeadline: 0,
      openedAtMs: 0,
      label: params.extraEnv?.label,
    };
  }

  if (result.status !== 0) {
    throw new Error(`Open intent failed (exit ${result.status}):\n${combined}`);
  }

  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(originChainId));
  const { txHash, orderId, fillDeadline, openedAtMs, openBlock } =
    await resolveOpenResult(provider, originChainId, stdout, stderr);

  console.log(
    `Opened intent ${originChainId} -> ${params.destinationChainId}: orderId=${orderId} fillDeadline=${fillDeadline} tx=${txHash}`,
  );

  return {
    originChainId,
    destinationChainId: params.destinationChainId,
    orderId,
    txHash,
    fillDeadline,
    openedAtMs,
    openBlock,
    label: params.extraEnv?.label,
  };
}

export function assertOpenFailedWithFeeCap(stdout: string, stderr: string): void {
  const combined = `${stdout}\n${stderr}`.toLowerCase();
  if (
    combined.includes("protocolfeeexceedsmax") ||
    combined.includes("protocol fee exceeds max")
  ) {
    return;
  }
  throw new Error(
    "Expected ProtocolFeeExceedsMax revert in output but did not find it",
  );
}

export async function openIntentExpectFailure(
  params: OpenIntentParams,
): Promise<void> {
  const repoRoot = getRepoRoot();
  const env = buildOpenEnv({ ...params, expectFailure: true });
  const rpcUrl = rpcUrlForChainId(params.originChainId);
  const privateKey = process.env.PRIVATE_KEY;
  if (!privateKey) throw new Error("PRIVATE_KEY is required");

  const result = spawnSync(
    "forge",
    [
      "script",
      "script/OpenIntent.s.sol:OpenIntent",
      "--sig",
      "runNoSwap()",
      "--rpc-url",
      rpcUrl,
      "--private-key",
      privateKey,
    ],
    { cwd: repoRoot, env, encoding: "utf8" },
  );

  if (result.status === 0) {
    throw new Error("Expected open to fail in simulation but forge succeeded");
  }
  assertOpenFailedWithFeeCap(String(result.stdout ?? ""), String(result.stderr ?? ""));
}
