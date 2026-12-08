#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { ethers } from "ethers";
import {
  rpcUrlForChainId,
  subtensorChainId,
} from "./utils/chain-config.js";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const REPO_ROOT = path.resolve(__dirname, "..", "..");
const CHAINS_CONFIG_PATH = path.join(REPO_ROOT, "script", "config", "chains.json");

const ZERO_ADDRESS = ethers.ZeroAddress;
const NATIVE_TOKEN = "0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE";
const MAX_INTENT_DEADLINE_OFFSET_SECONDS = 5n * 60n;
const DEFAULT_FILL_DEADLINE_OFFSET_SECONDS = MAX_INTENT_DEADLINE_OFFSET_SECONDS;
const DEFAULT_SWAP_DEADLINE_OFFSET_SECONDS = MAX_INTENT_DEADLINE_OFFSET_SECONDS;

const OPEN_EVENT_ABI = [
  "event Open(bytes32 indexed orderId, (address user, uint256 originChainId, uint32 openDeadline, uint32 fillDeadline, bytes32 orderId, (uint256, bytes32, uint256, bytes32, bytes)[] maxSpent, (uint256, bytes32, uint256, bytes32, bytes)[] minReceived, (uint256, bytes32, uint256, bytes32, bytes)[] fillInstructions) resolvedOrder)",
];

const erc20Abi = [
  "function balanceOf(address owner) view returns (uint256)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function approve(address spender, uint256 amount) returns (bool)",
  "function mint(address _to, uint256 _amount) external",
];

const fullSettlerAbi = [
  "function open((uint32 fillDeadline, bytes32 orderDataType, bytes orderData) order) external payable",
  "event Open(bytes32 indexed orderId, (address user, uint256 originChainId, uint32 openDeadline, uint32 fillDeadline, bytes32 orderId, (bytes32 token, uint256 amount, bytes32 recipient, uint256 chainId)[] maxSpent, (bytes32 token, uint256 amount, bytes32 recipient, uint256 chainId)[] minReceived, (uint256 destinationChainId, bytes32 destinationSettler, bytes originData)[] fillInstructions) resolvedOrder)",
  "function ONCHAIN_ORDER_DATA_TYPEHASH() view returns (bytes32)",
  "function chainToDestinationSettler(uint256 chainId) view returns (bytes32)",
  "function setDestinationSettler(uint256 chainId, bytes32 destinationSettler_) external",
  "function router() view returns (address)",
  "function setRouter(address newRouter) external",
];

const factoryGetPoolAbi = ["function getPool(address,address,uint24) view returns (address)"];
const poolFactoryAbi = ["function factory() view returns (address)"];
const npmFactoryAbi = ["function factory() view returns (address)"];

const wethAbi = [
  "function deposit() payable",
  "function balanceOf(address owner) view returns (uint256)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function approve(address spender, uint256 amount) returns (bool)",
];

const STAKING_ADDRESS = "0x0000000000000000000000000000000000000805";
const ADDRESS_MAPPING = "0x000000000000000000000000000000000000080C";
const stakingAbi = [
  "function approve(address spenderAddress, uint256 netuid, uint256 absoluteAmount)",
  "function allowance(address sourceAddress, address spenderAddress, uint256 netuid) view returns (uint256)",
];

function envRequired(name) {
  const value = process.env[name];
  if (!value) throw new Error(`Missing required env var: ${name}`);
  return value;
}

function envBigInt(name, defaultValue) {
  const value = process.env[name];
  if (!value) return defaultValue;
  return BigInt(value);
}

function envOptionalBigInt(name) {
  const value = process.env[name];
  if (!value) return 0n;
  return BigInt(value);
}

function loadChainsConfig() {
  return JSON.parse(fs.readFileSync(CHAINS_CONFIG_PATH, "utf8"));
}

function resolveWethUsdcPool(uni, fee) {
  if (!uni) return undefined;
  const f = Number(fee);
  if (f === 10000 && uni.wethUsdcPool10000 && uni.wethUsdcPool10000 !== ZERO_ADDRESS) {
    return uni.wethUsdcPool10000;
  }
  if (f === 500 && uni.wethUsdcPool500 && uni.wethUsdcPool500 !== ZERO_ADDRESS) {
    return uni.wethUsdcPool500;
  }
  if (f === 3000 && uni.wethUsdcPool3000 && uni.wethUsdcPool3000 !== ZERO_ADDRESS) {
    return uni.wethUsdcPool3000;
  }
  if (uni.wethUsdcPool && uni.wethUsdcPool !== ZERO_ADDRESS) {
    return uni.wethUsdcPool;
  }
  return undefined;
}

function chainConfig(cfg, chainId) {
  const chain = cfg[String(chainId)];
  if (!chain) throw new Error(`Missing chain config for chain ${chainId}`);
  return chain;
}

function toRecipientBytes32(address) {
  return ethers.zeroPadValue(address, 32);
}

function maxProtocolFeeBpsFromEnv() {
  const raw = process.env.OPEN_INTENT_MAX_PROTOCOL_FEE_BPS;
  if (!raw) return 65535;
  const n = Number(raw);
  if (!Number.isInteger(n) || n < 0 || n > 65535) {
    throw new Error("OPEN_INTENT_MAX_PROTOCOL_FEE_BPS must be 0..65535");
  }
  return n;
}

/** USDC refund recipient; defaults to opener when OPEN_INTENT_REFUND_TO is unset/empty. */
function refundToFromEnv(user) {
  const raw = process.env.OPEN_INTENT_REFUND_TO?.trim();
  const refundTo = raw ? ethers.getAddress(raw) : ethers.getAddress(user);
  if (refundTo === ethers.ZeroAddress) {
    throw new Error("OPEN_INTENT_REFUND_TO must be a non-zero address");
  }
  return refundTo;
}

function envOrLegacy(primary, legacy) {
  return process.env[primary] ?? process.env[legacy];
}

function operationFromEnv() {
  const raw = envOrLegacy("OPEN_INTENT_SUBTENSOR_OPERATION", "OPEN_INTENT_ALPHA_IS_STAKE") ?? "";
  const lower = raw.toLowerCase();
  if (!lower || lower === "none" || lower === "false" || lower === "0") return 0;
  if (lower === "alpha_stake" || lower === "stake" || lower === "true" || lower === "1") return 1;
  if (lower === "transfer_tao" || lower === "2") return 2;
  throw new Error("OPEN_INTENT_SUBTENSOR_OPERATION must be none, alpha_stake, transfer_tao, or 0/1/2");
}

function destinationSettlerAddress(chain) {
  if (!chain.fullSettler || chain.fullSettler === ZERO_ADDRESS) {
    throw new Error("Destination chain must have a fullSettler (settlement-only chains are not valid destinations)");
  }
  return ethers.getAddress(chain.fullSettler);
}

async function mappedColdkeyFor(evmAddress) {
  const rpcUrl = rpcUrlForChainId(subtensorChainId());
  const provider = new ethers.JsonRpcProvider(rpcUrl);
  const mapping = new ethers.Contract(
    ADDRESS_MAPPING,
    ["function addressMapping(address) view returns (bytes32)"],
    provider,
  );
  return mapping.addressMapping(evmAddress);
}

async function subtensorDataFromEnv(evmAddress) {
  const operationType = operationFromEnv();
  if (operationType === 0) return "0x";

  if (operationType === 2) {
    let recipientColdkey = envOrLegacy(
      "OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY",
      "OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY",
    );
    if (!recipientColdkey) {
      recipientColdkey = await mappedColdkeyFor(evmAddress);
    }
    if (!recipientColdkey || recipientColdkey === ethers.ZeroHash) {
      throw new Error("TransferTao requires OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY");
    }
    return ethers.AbiCoder.defaultAbiCoder().encode(
      ["tuple(uint8,uint32,bytes32,bytes32,uint256)"],
      [[2, 0, ethers.ZeroHash, recipientColdkey, 0n]],
    );
  }

  const netuid = Number(envOrLegacy("OPEN_INTENT_SUBTENSOR_NETUID", "OPEN_INTENT_ALPHA_NETUID"));
  const delegatorHotkey = envOrLegacy(
    "OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY",
    "OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY",
  );
  const amount = envOrLegacy("OPEN_INTENT_SUBTENSOR_AMOUNT", "OPEN_INTENT_ALPHA_AMOUNT");
  if (!Number.isInteger(netuid) || !delegatorHotkey || !amount) {
    throw new Error(
      "AlphaStake requires OPEN_INTENT_SUBTENSOR_NETUID, OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY, OPEN_INTENT_SUBTENSOR_AMOUNT",
    );
  }
  let recipientColdkey = envOrLegacy(
    "OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY",
    "OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY",
  );
  if (!recipientColdkey) {
    recipientColdkey = await mappedColdkeyFor(evmAddress);
  }
  return ethers.AbiCoder.defaultAbiCoder().encode(
    ["tuple(uint8,uint32,bytes32,bytes32,uint256)"],
    [[1, netuid, delegatorHotkey, recipientColdkey, BigInt(amount)]],
  );
}

function alphaAmountFromSubtensorData(subtensorData) {
  if (subtensorData === "0x" || subtensorData.length <= 2) return 0n;
  const decoded = ethers.AbiCoder.defaultAbiCoder().decode(
    ["tuple(uint8,uint32,bytes32,bytes32,uint256)"],
    subtensorData
  )[0];
  return decoded[4];
}

async function ensureStakeAllowance(wallet, settlerAddress, netuid, alphaAmount) {
  if (alphaAmount <= 0n) return;
  const staking = new ethers.Contract(STAKING_ADDRESS, stakingAbi, wallet);
  const allowance = await staking.allowance(wallet.address, settlerAddress, netuid);
  if (allowance >= alphaAmount) {
    console.log(`Stake allowance sufficient: ${allowance.toString()} (netuid ${netuid})`);
    return;
  }
  console.log(
    `Approving TaoFullSettler for ${alphaAmount.toString()} alpha on netuid ${netuid}...`
  );
  const tx = await staking.approve(settlerAddress, netuid, alphaAmount);
  await tx.wait();
  console.log(`Stake approve tx: ${tx.hash}`);
}

function parseOrderIdFromReceipt(receipt, settlerAddress) {
  const iface = new ethers.Interface(OPEN_EVENT_ABI);
  const settler = settlerAddress.toLowerCase();
  for (const log of receipt.logs) {
    if (log.address.toLowerCase() !== settler) continue;
    try {
      const parsed = iface.parseLog({ topics: log.topics, data: log.data });
      if (parsed?.name === "Open") return parsed.args.orderId;
    } catch {
      /* try topics */
    }
    if (log.topics.length >= 2) return log.topics[1];
  }
  throw new Error("Open event not found in transaction receipt");
}

async function assertSwapPathReady(provider, origin, poolFee) {
  const uni = origin.uniswapV3 || {};
  const factoryAddress = ethers.getAddress(uni.factory);
  const fc = await provider.getCode(factoryAddress);
  if (!fc || fc === "0x") {
    throw new Error(`No contract code at chains.json uniswapV3.factory (${factoryAddress}).`);
  }
  const npm = uni.nonfungiblePositionManager;
  if (npm && ethers.getAddress(npm) !== ethers.ZeroAddress) {
    const npmC = new ethers.Contract(npm, npmFactoryAbi, provider);
    const npmFactory = await npmC.factory();
    if (ethers.getAddress(npmFactory) !== factoryAddress) {
      throw new Error(
        `chains.json: nonfungiblePositionManager (${npm}) factory()=${npmFactory} does not match uniswapV3.factory=${factoryAddress}. Deploy NPM for this factory and update chains.json.`
      );
    }
  }
  const weth = ethers.getAddress(origin.wETH);
  const usdc = ethers.getAddress(origin.usdcAddress);
  const factory = new ethers.Contract(factoryAddress, factoryGetPoolAbi, provider);
  let poolAddr = await factory.getPool(weth, usdc, poolFee);
  if (poolAddr === ethers.ZeroAddress) {
    poolAddr = await factory.getPool(usdc, weth, poolFee);
  }
  const poolCode = poolAddr === ethers.ZeroAddress ? "0x" : await provider.getCode(poolAddr);
  if (!poolCode || poolCode === "0x") {
    throw new Error(
      `No WETH/USDC Uniswap V3 pool at fee ${poolFee} on factory ${factoryAddress}. Create the pool (create-pool-v3.js), add liquidity, set uniswapV3.wethUsdcPool / wethUsdcPool${poolFee} in chains.json, deploy a matching quoterV2, then retry.`
    );
  }
  const configured = resolveWethUsdcPool(uni, poolFee);
  if (configured && ethers.getAddress(configured) !== ethers.ZeroAddress) {
    const configuredAddr = ethers.getAddress(configured);
    if (ethers.getAddress(poolAddr) !== configuredAddr) {
      throw new Error(
        `chains.json pool for fee ${poolFee} (${configuredAddr}) does not match factory.getPool (${poolAddr}). Update uniswapV3.wethUsdcPool / wethUsdcPool${poolFee}.`
      );
    }
    const poolFac = new ethers.Contract(configuredAddr, poolFactoryAbi, provider);
    const onChainFactory = await poolFac.factory();
    if (ethers.getAddress(onChainFactory) !== factoryAddress) {
      throw new Error(
        `chains.json pool (${configuredAddr}) belongs to factory ${onChainFactory}, not uniswapV3.factory ${factoryAddress}.`
      );
    }
  }
}

async function main() {
  const cfg = loadChainsConfig();
  const subtensorId = BigInt(subtensorChainId());

  const originChainId = envBigInt("OPEN_INTENT_ORIGIN_CHAIN_ID", subtensorId);
  if (originChainId !== subtensorId) {
    throw new Error(
      `open-intent-direct only supports Subtensor origin chain ${subtensorId}, got ${originChainId}`,
    );
  }

  const destinationChainId = envBigInt("OPEN_INTENT_DESTINATION_CHAIN_ID");
  if (!destinationChainId) {
    throw new Error("OPEN_INTENT_DESTINATION_CHAIN_ID is required");
  }
  if (destinationChainId === originChainId) {
    throw new Error("Destination chain must differ from origin chain");
  }

  const inputAmount = envBigInt("OPEN_INTENT_AMOUNT");
  if (!inputAmount || inputAmount <= 0n) {
    throw new Error("OPEN_INTENT_AMOUNT must be a positive integer");
  }

  const origin = chainConfig(cfg, originChainId);
  const destination = chainConfig(cfg, destinationChainId);

  const swapInputAmount = envOptionalBigInt("OPEN_INTENT_SWAP_INPUT_AMOUNT");
  const useNativeInput = process.env.OPEN_INTENT_USE_NATIVE_INPUT === "1";
  const stakeInputMode = process.env.OPEN_INTENT_STAKE_INPUT === "1";
  const swapMode = swapInputAmount > 0n || stakeInputMode;
  const maxProtocolFeeBps = maxProtocolFeeBpsFromEnv();

  const inputToken = process.env.OPEN_INTENT_INPUT_TOKEN || origin.usdcAddress;
  const outputToken = process.env.OPEN_INTENT_OUTPUT_TOKEN || destination.usdcAddress;

  const defaultOutputAmount = (inputAmount * 9700n) / 10000n;
  const outputAmount = envBigInt("OPEN_INTENT_OUTPUT_AMOUNT", defaultOutputAmount);
  if (outputAmount <= 0n) {
    throw new Error("OPEN_INTENT_OUTPUT_AMOUNT must be a positive integer");
  }

  const rpcUrl = rpcUrlForChainId(subtensorChainId());
  const privateKey = envRequired("PRIVATE_KEY");

  if (!origin.fullSettler || origin.fullSettler === ZERO_ADDRESS) {
    throw new Error(`Missing fullSettler in chain ${originChainId} config`);
  }
  if (!origin.usdcAddress) throw new Error(`Missing usdcAddress in chain ${originChainId} config`);
  const destSettler = destinationSettlerAddress(destination);

  const provider = new ethers.JsonRpcProvider(rpcUrl);
  const wallet = new ethers.Wallet(privateKey, provider);
  const user = wallet.address;

  const subtensorData = await subtensorDataFromEnv(user);
  if (stakeInputMode && subtensorData === "0x") {
    throw new Error("OPEN_INTENT_STAKE_INPUT=1 requires OPEN_INTENT_ALPHA_IS_STAKE=true and stake env vars");
  }

  const token = new ethers.Contract(origin.usdcAddress, erc20Abi, wallet);
  const settler = new ethers.Contract(origin.fullSettler, fullSettlerAbi, wallet);

  console.log(`Origin chain: ${originChainId.toString()} (Subtensor)`);
  console.log(`Destination chain: ${destinationChainId.toString()}`);
  console.log(`User: ${user}`);
  console.log(
    `Mode: ${stakeInputMode ? "stake input (unstake -> swap -> open)" : swapMode ? "swap (WTAO -> USDC then open)" : "no swap (USDC)"}`
  );
  console.log(`Target USDC after swap (inputAmount): ${inputAmount.toString()}`);
  console.log(`Output token: ${outputToken}`);
  console.log(`Output amount: ${outputAmount.toString()}`);
  console.log(`FullSettler: ${origin.fullSettler}`);

  const latestBlock = await provider.getBlock("latest");
  if (!latestBlock) {
    throw new Error("Failed to get latest block for fill deadline");
  }
  const fillDeadlineOffset = envBigInt(
    "OPEN_INTENT_FILL_DEADLINE_OFFSET_SECONDS",
    DEFAULT_FILL_DEADLINE_OFFSET_SECONDS,
  );
  if (fillDeadlineOffset > MAX_INTENT_DEADLINE_OFFSET_SECONDS) {
    throw new Error(
      `OPEN_INTENT_FILL_DEADLINE_OFFSET_SECONDS must be at most ${MAX_INTENT_DEADLINE_OFFSET_SECONDS} (5 minutes), got ${fillDeadlineOffset}`,
    );
  }
  const fillDeadline = Number(BigInt(latestBlock.timestamp) + fillDeadlineOffset);
  const swapDeadlineOffset = envBigInt(
    "OPEN_INTENT_SWAP_DEADLINE_OFFSET_SECONDS",
    DEFAULT_SWAP_DEADLINE_OFFSET_SECONDS,
  );
  const swapDeadline = Number(BigInt(latestBlock.timestamp) + swapDeadlineOffset);

  const destSlot = await settler.chainToDestinationSettler(destinationChainId);
  if (destSlot === ethers.ZeroHash) {
    const destBytes32 = toRecipientBytes32(destSettler);
    console.log("Setting destination settler mapping...");
    const setDestTx = await settler.setDestinationSettler(destinationChainId, destBytes32);
    await setDestTx.wait();
    console.log(`setDestinationSettler tx: ${setDestTx.hash}`);
  }

  let inputOrderData;

  if (stakeInputMode) {
    const uni = origin.uniswapV3 || {};
    const poolFee = Number(process.env.OPEN_INTENT_POOL_FEE || uni.defaultFee || 3000);
    const minTaoFromUnstake = swapInputAmount;
    if (minTaoFromUnstake <= 0n) {
      throw new Error(
        "Stake input requires OPEN_INTENT_SWAP_INPUT_AMOUNT (minimum TAO from unstake, in wei)"
      );
    }
    const alphaToUnstake = alphaAmountFromSubtensorData(subtensorData);
    if (alphaToUnstake <= 0n) {
      throw new Error(
        "Stake input requires OPEN_INTENT_ALPHA_AMOUNT (alpha to unstake, in raw subnet units)"
      );
    }
    const netuid = Number(
      envOrLegacy("OPEN_INTENT_SUBTENSOR_NETUID", "OPEN_INTENT_ALPHA_NETUID"),
    );
    if (!Number.isInteger(netuid)) {
      throw new Error(
        "OPEN_INTENT_SUBTENSOR_NETUID (or OPEN_INTENT_ALPHA_NETUID) must be set for stake input",
      );
    }
    await ensureStakeAllowance(wallet, origin.fullSettler, netuid, alphaToUnstake);
    await assertSwapPathReady(provider, origin, poolFee);
    const routerAddr = uni.swapRouter ? ethers.getAddress(uni.swapRouter) : null;
    const currentRouter = await settler.router();
    if (currentRouter === ethers.ZeroAddress && routerAddr) {
      const setRouterTx = await settler.setRouter(routerAddr);
      await setRouterTx.wait();
    }

    inputOrderData = {
      user,
      inputTokenToSwapFrom: ZERO_ADDRESS,
      poolFee,
      inputAmountToSwapFrom: minTaoFromUnstake,
      swapDeadline,
      inputToken: origin.usdcAddress,
      inputAmount,
      outputToken,
      outputAmount,
      destinationChainId,
      recipient: toRecipientBytes32(user),
      maxProtocolFeeBps,
      subtensorData,
      refundTo: refundToFromEnv(user),
    };
    console.log(`Stake input: unstake ${alphaToUnstake.toString()} alpha, min TAO ${minTaoFromUnstake.toString()} wei, poolFee ${poolFee}`);
  } else if (swapMode) {
    if (!origin.wETH && !useNativeInput) {
      throw new Error("chains.json origin wETH is required for swap-from-wrapped-native path");
    }
    const wethAddress = origin.wETH ? ethers.getAddress(origin.wETH) : null;
    const inputTokenToSwapFrom = useNativeInput
      ? NATIVE_TOKEN
      : ethers.getAddress(process.env.OPEN_INTENT_INPUT_TOKEN || origin.wETH);
    const uni = origin.uniswapV3 || {};
    const poolFee = Number(process.env.OPEN_INTENT_POOL_FEE || uni.defaultFee || 3000);
    if (!Number.isFinite(poolFee) || poolFee <= 0 || poolFee > 0xffffff) {
      throw new Error("OPEN_INTENT_POOL_FEE must be a valid uint24 (e.g. 3000)");
    }
    await assertSwapPathReady(provider, origin, poolFee);
    const routerAddr = uni.swapRouter ? ethers.getAddress(uni.swapRouter) : null;
    const currentRouter = await settler.router();
    if (currentRouter === ethers.ZeroAddress && routerAddr) {
      console.log("Setting swap router on settler...");
      const setRouterTx = await settler.setRouter(routerAddr);
      await setRouterTx.wait();
      console.log(`setRouter tx: ${setRouterTx.hash}`);
    } else if (currentRouter === ethers.ZeroAddress) {
      throw new Error(
        "Settler router is unset and chains.json uniswapV3.swapRouter is missing; set router on-chain or in config"
      );
    }

    if (!useNativeInput && wethAddress && inputTokenToSwapFrom === wethAddress) {
      const weth = new ethers.Contract(wethAddress, wethAbi, wallet);
      const wBal = await weth.balanceOf(user);
      if (wBal < swapInputAmount) {
        const wrapAmount = swapInputAmount - wBal;
        const nativeBal = await provider.getBalance(user);
        if (nativeBal < wrapAmount) {
          throw new Error(
            `Need ${wrapAmount.toString()} more native (wei) to wrap to WTAO; have ${nativeBal.toString()}`
          );
        }
        console.log(`Wrapping native TAO: deposit ${wrapAmount.toString()} wei to WTAO...`);
        const wrapTx = await weth.deposit({ value: wrapAmount });
        await wrapTx.wait();
        console.log(`deposit tx: ${wrapTx.hash}`);
      }
    }

    if (!useNativeInput) {
      const swapToken = new ethers.Contract(inputTokenToSwapFrom, erc20Abi, wallet);
      const swapAllowance = await swapToken.allowance(user, origin.fullSettler);
      if (swapAllowance < swapInputAmount) {
        console.log(`Approving settler for swap token ${inputTokenToSwapFrom}...`);
        const approveTx = await swapToken.approve(origin.fullSettler, swapInputAmount);
        await approveTx.wait();
        console.log(`Approve tx: ${approveTx.hash}`);
      }
    }

    inputOrderData = {
      user,
      inputTokenToSwapFrom,
      poolFee,
      inputAmountToSwapFrom: swapInputAmount,
      swapDeadline,
      inputToken: origin.usdcAddress,
      inputAmount,
      outputToken,
      outputAmount,
      destinationChainId,
      recipient: toRecipientBytes32(user),
      maxProtocolFeeBps,
      subtensorData,
      refundTo: refundToFromEnv(user),
    };
    console.log(
      `Swap from: ${inputTokenToSwapFrom} amount ${swapInputAmount.toString()} poolFee ${poolFee}${useNativeInput ? " (native value)" : ""}`
    );
  } else {
    console.log(`Input token: ${inputToken}`);
    console.log(`Input amount: ${inputAmount.toString()}`);
    console.log(`USDC token (mint/approve): ${origin.usdcAddress}`);

    const balance = await token.balanceOf(user);
    if (balance < inputAmount) {
      const deficit = inputAmount - balance;
      console.log(`Balance ${balance.toString()} is below required; minting deficit ${deficit.toString()}...`);
      const mintTx = await token.mint(user, deficit);
      await mintTx.wait();
      console.log(`Mint tx: ${mintTx.hash}`);
    } else {
      console.log(`Balance is sufficient: ${balance.toString()}`);
    }

    const allowance = await token.allowance(user, origin.fullSettler);
    if (allowance < inputAmount) {
      console.log(`Allowance ${allowance.toString()} is below required; approving ${inputAmount.toString()}...`);
      const approveTx = await token.approve(origin.fullSettler, inputAmount);
      await approveTx.wait();
      console.log(`Approve tx: ${approveTx.hash}`);
    } else {
      console.log(`Allowance is sufficient: ${allowance.toString()}`);
    }

    inputOrderData = {
      user,
      inputTokenToSwapFrom: ZERO_ADDRESS,
      poolFee: 0,
      inputAmountToSwapFrom: 0n,
      swapDeadline: 0,
      inputToken,
      inputAmount,
      outputToken,
      outputAmount,
      destinationChainId,
      recipient: toRecipientBytes32(user),
      maxProtocolFeeBps,
      subtensorData,
      refundTo: refundToFromEnv(user),
    };
  }

  console.log(`refundTo: ${inputOrderData.refundTo}`);

  const orderData = ethers.AbiCoder.defaultAbiCoder().encode(
    [
      "tuple(address user,address inputTokenToSwapFrom,uint24 poolFee,uint256 inputAmountToSwapFrom,uint32 swapDeadline,address inputToken,uint256 inputAmount,address outputToken,uint256 outputAmount,uint256 destinationChainId,bytes32 recipient,uint16 maxProtocolFeeBps,bytes subtensorData,address refundTo)",
    ],
    [inputOrderData]
  );
  const orderDataType = await settler.ONCHAIN_ORDER_DATA_TYPEHASH();
  const order = {
    fillDeadline,
    orderDataType,
    orderData,
  };

  console.log("Opening intent...");
  const openValue =
    swapMode && useNativeInput && !stakeInputMode ? swapInputAmount : 0n;
  const openTx = await settler.open(order, { value: openValue });
  const receipt = await openTx.wait();
  if (!receipt) {
    throw new Error("Open transaction receipt missing");
  }
  const orderId = parseOrderIdFromReceipt(receipt, origin.fullSettler);
  console.log(`Open tx: ${openTx.hash}`);
  console.log(`Mined in block: ${receipt.blockNumber}`);
  console.log(`INTENT_OPEN_RESULT txHash=${openTx.hash} orderId=${orderId}`);
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
