/**
 * Sepolia/Ethereum ETH and USDC-ERC20 -> wstAlpha on Subtensor.
 *
 * INTENT_ENV=testnet (default): Sepolia -> Subtensor testnet (945)
 * INTENT_ENV=mainnet: Ethereum -> Subtensor (964)
 *
 * The vault address is wstAlphaRegistry.vaultFor(netuid) on the destination chain.
 * Default netuid is 3. Set WST_ALPHA_NETUID to override. A zero vault address throws.
 * subtensorData stays empty — wst fill is a normal ERC-20 transfer.
 */
import { requireBroadcastEnv } from "../lib/env.js";
import { subtensorChainId } from "../lib/intent-env.js";
import { runEthAndUsdcToSubtensorOutput } from "../lib/inbound-eth-usdc.js";
import { wstAlphaNetuid, wstAlphaVaultAddress } from "../lib/wst.js";

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const netuid = wstAlphaNetuid();
  const outputToken = await wstAlphaVaultAddress(subtensorChainId(), netuid);
  console.log(`wstAlpha netuid ${netuid} vault ${outputToken}`);
  await runEthAndUsdcToSubtensorOutput({
    scenarioName: "intent-wst-alpha-in",
    outputToken,
    outputAssetLabel: `wstAlpha(netuid ${netuid})`,
  });
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
