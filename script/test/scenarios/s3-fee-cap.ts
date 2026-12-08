import { ethers } from "ethers";
import { requireBroadcastEnv } from "../lib/env.js";
import { ethChainId, subtensorChainId } from "../lib/intent-env.js";
import { DEFAULT_OPEN_AMOUNT } from "../lib/constants.js";
import { openIntentExpectFailure } from "../lib/open-intent.js";
import { quoteOutputAmount } from "../lib/quote.js";
import { fullSettlerAddress, rpcUrlForChainId, usdcAddress } from "../lib/chains.js";
import { passScenario } from "../lib/report.js";

async function onChainProtocolFeeBps(chainId: number): Promise<number> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(chainId));
  const settler = new ethers.Contract(
    fullSettlerAddress(chainId),
    ["function protocolFeeBps() view returns (uint16)"],
    provider,
  );
  return Number(await settler.protocolFeeBps());
}

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const amount = DEFAULT_OPEN_AMOUNT.toString();
  const origin = ethChainId();
  const destination = subtensorChainId();

  const protocolFeeBps = await onChainProtocolFeeBps(origin);
  if (protocolFeeBps === 0) {
    passScenario(
      "s3-fee-cap: skipped (origin protocolFeeBps is 0; set a non-zero fee to exercise ProtocolFeeExceedsMax)",
    );
    return;
  }
  const maxProtocolFeeBps = String(protocolFeeBps - 1);
  console.log(`On-chain protocolFeeBps=${protocolFeeBps}, using maxProtocolFeeBps=${maxProtocolFeeBps}`);

  const outputAmount = await quoteOutputAmount({
    originChainId: origin,
    destinationChainId: destination,
    amount,
    inputAssetAddress: usdcAddress(origin),
    outputAssetAddress: usdcAddress(destination),
  });

  await openIntentExpectFailure({
    originChainId: origin,
    destinationChainId: destination,
    amount,
    outputAmount,
    maxProtocolFeeBps,
    mode: "noSwap",
  });

  passScenario("s3-fee-cap: open reverted with ProtocolFeeExceedsMax as expected");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
