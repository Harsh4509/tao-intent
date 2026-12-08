/**
 * Sepolia/Ethereum ETH and USDC-ERC20 -> wstTao on Subtensor.
 *
 * INTENT_ENV=testnet (default): Sepolia -> Subtensor testnet (945)
 * INTENT_ENV=mainnet: Ethereum -> Subtensor (964)
 *
 * outputToken is chains.json `wstTao` on the destination chain.
 * subtensorData stays empty — wst fill is a normal ERC-20 transfer.
 */
import { requireBroadcastEnv } from "../lib/env.js";
import { subtensorChainId } from "../lib/intent-env.js";
import { runEthAndUsdcToSubtensorOutput } from "../lib/inbound-eth-usdc.js";
import { wstTaoAddress } from "../lib/wst.js";

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const outputToken = wstTaoAddress(subtensorChainId());
  await runEthAndUsdcToSubtensorOutput({
    scenarioName: "intent-wst-tao-in",
    outputToken,
    outputAssetLabel: "wstTao",
  });
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
