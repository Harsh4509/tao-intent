import { ethers } from "ethers";
import { rpcUrlForChainId } from "./chains.js";
import { subtensorChainId } from "./intent-env.js";

const STAKING = "0x0000000000000000000000000000000000000805";
const ADDRESS_MAPPING = "0x000000000000000000000000000000000000080C";
const STAKING_ABI = [
  "function getStake(bytes32 hotkey, bytes32 coldkey, uint256 netuid) view returns (uint256)",
  "function allowance(address sourceAddress, address spenderAddress, uint256 netuid) view returns (uint256)",
  "function approve(address spenderAddress, uint256 netuid, uint256 absoluteAmount)",
];

export async function getMappedColdkey(evmAddress: string): Promise<string> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(subtensorChainId()));
  const mapping = new ethers.Contract(
    ADDRESS_MAPPING,
    ["function addressMapping(address) view returns (bytes32)"],
    provider,
  );
  return mapping.addressMapping(evmAddress);
}

export async function getAlphaStake(params: {
  hotkey: string;
  coldkey: string;
  netuid: number;
}): Promise<bigint> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(subtensorChainId()));
  const staking = new ethers.Contract(STAKING, STAKING_ABI, provider);
  return staking.getStake(params.hotkey, params.coldkey, params.netuid);
}

export async function getStakeAllowance(params: {
  owner: string;
  spender: string;
  netuid: number;
}): Promise<bigint> {
  const provider = new ethers.JsonRpcProvider(rpcUrlForChainId(subtensorChainId()));
  const staking = new ethers.Contract(STAKING, STAKING_ABI, provider);
  return staking.allowance(params.owner, params.spender, params.netuid);
}

export async function ensureStakeAllowance(params: {
  wallet: ethers.Wallet;
  spender: string;
  netuid: number;
  alphaAmount: bigint;
}): Promise<void> {
  if (params.alphaAmount <= 0n) return;

  const staking = new ethers.Contract(STAKING, STAKING_ABI, params.wallet);
  const allowance: bigint = await staking.allowance(
    params.wallet.address,
    params.spender,
    params.netuid,
  );
  if (allowance >= params.alphaAmount) {
    console.log(
      `Stake allowance sufficient: ${allowance.toString()} (netuid ${params.netuid})`,
    );
    return;
  }

  console.log(
    `Approving ${params.spender} for ${params.alphaAmount.toString()} alpha on netuid ${params.netuid}`,
  );
  const tx = await staking.approve(params.spender, params.netuid, params.alphaAmount);
  await tx.wait();
}
