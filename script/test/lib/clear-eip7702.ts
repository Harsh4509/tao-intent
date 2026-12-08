import { ethers, ZeroAddress } from "ethers";
import { chainsForEnv } from "./intent-env.js";
import { chainLabel, rpcUrlForChainId } from "./chains.js";

/** EIP-7702 designator prefix: 0xef0100 || address */
export function isEip7702DelegatedCode(code: string): boolean {
  const normalized = code.trim().toLowerCase();
  return normalized.startsWith("0xef01");
}

/**
 * Clear EIP-7702 delegation on the test wallet for each chain that has one.
 * Sends a type-4 self-tx authorizing address(0). No-ops when code is empty.
 *
 * Auth nonce is txNonce+1 because the sender nonce is incremented before
 * authorization processing when the authority is also the tx sender.
 */
export async function clearEip7702Delegations(
  chainIds: readonly number[] = chainsForEnv(),
): Promise<void> {
  const privateKey = process.env.PRIVATE_KEY?.trim();
  if (!privateKey) {
    throw new Error("PRIVATE_KEY is required to clear EIP-7702 delegations");
  }

  for (const chainId of chainIds) {
    const rpcUrl = rpcUrlForChainId(chainId);
    const provider = new ethers.JsonRpcProvider(rpcUrl);
    const wallet = new ethers.Wallet(privateKey, provider);
    const code = await provider.getCode(wallet.address);

    if (!isEip7702DelegatedCode(code)) {
      continue;
    }

    const label = chainLabel(chainId);
    console.log(
      `Clearing EIP-7702 delegation on ${label} (${chainId}) for ${wallet.address}`,
    );

    const txNonce = await provider.getTransactionCount(wallet.address, "pending");
    const authorization = await wallet.authorize({
      address: ZeroAddress,
      nonce: txNonce + 1,
    });

    const tx = await wallet.sendTransaction({
      to: wallet.address,
      value: 0n,
      type: 4,
      nonce: txNonce,
      authorizationList: [authorization],
    });
    await tx.wait();

    const after = await provider.getCode(wallet.address);
    if (isEip7702DelegatedCode(after)) {
      throw new Error(
        `Failed to clear EIP-7702 delegation on ${label} (${chainId}): code still ${after}`,
      );
    }
    console.log(`Cleared EIP-7702 delegation on ${label} (${chainId}), tx=${tx.hash}`);
  }
}
