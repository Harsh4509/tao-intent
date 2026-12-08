/**
 * Uniswap V3 Quoter quote via static call (ethers v6).
 * Quoter/QuoterV2 return the result by reverting; we decode the revert data.
 *
 * If you see "missing revert data" / data=null: many public RPCs do not return revert
 * payloads. Use either (1) an RPC that does (e.g. Alchemy, Infura), or (2) a local fork:
 *   anvil --fork-url $SEPOLIA_RPC_URL
 *   RPC_URL=http://127.0.0.1:8545 node script/js/quote-v3.js
 *
 * Usage:
 *   SEPOLIA_RPC_URL=https://... node script/js/quote-v3.js
 *   Exact out (default): QUOTER=0x... TOKEN_IN=0x... TOKEN_OUT=0x... AMOUNT_OUT=100000000 FEE=3000 node script/js/quote-v3.js
 *   Exact in (e.g. 1 WETH -> tUSDC): AMOUNT_IN=1000000000000000000 CHAIN_ID=11155111 node script/js/quote-v3.js
 *   For scripts: append --amount-in-only to print only required WETH in (wei) on stdout; diagnostics go to stderr.
 *
 * Defaults (Sepolia): QuoterV2, wETH, USDC, 10 USDC (6 decimals) for exact-out when AMOUNT_OUT unset.
 */

import { ethers } from "ethers";
import { loadChainsConfig, requiredAddress, resolveRpcUrl, resolveWethUsdcPool } from "./utils/chain-config.js";

const FACTORY_ABI = [
  "function getPool(address tokenA, address tokenB, uint24 fee) external view returns (address pool)",
];

const POOL_FACTORY_ABI = ["function factory() view returns (address)"];

const QUOTER_V2_ABI = [
  "function quoteExactOutputSingle((address tokenIn, address tokenOut, uint256 amount, uint24 fee, uint160 sqrtPriceLimitX96)) external returns (uint256 amountIn, uint160 sqrtPriceX96After, uint32 initializedTicksCrossed, uint256 gasEstimate)",
  "function quoteExactInputSingle((address tokenIn, address tokenOut, uint256 amountIn, uint24 fee, uint160 sqrtPriceLimitX96)) external returns (uint256 amountOut, uint160 sqrtPriceX96After, uint32 initializedTicksCrossed, uint256 gasEstimate)",
];

// Standard Solidity revert selectors. QuoterV2 also returns via revert, but with
// raw ABI-encoded return values (no selector), so these MUST NOT be decoded as an
// amount — they are genuine failures whose reason we want to surface instead.
const ERROR_STRING_SELECTOR = "0x08c379a0"; // Error(string)
const PANIC_SELECTOR = "0x4e487b71"; // Panic(uint256)

function decodeRevertQuoterV2FirstUint(data) {
  if (!data || typeof data !== "string" || !data.startsWith("0x")) return null;
  // A real Error(string)/Panic(uint256) revert is NOT QuoterV2's return-via-revert
  // encoding. Reject it so the caller falls through to the real-reason path instead
  // of reading the revert selector as a uint256 amount.
  if (data.startsWith(ERROR_STRING_SELECTOR) || data.startsWith(PANIC_SELECTOR)) return null;
  const hex = data.slice(2);
  if (hex.length < 64) return null;
  // QuoterV2 returns via revert; first 32 bytes = first return value (amountIn for exact-out, amountOut for exact-in).
  const amountHex = hex.slice(0, 64);
  return ethers.toBigInt("0x" + amountHex);
}

// Decode a standard Solidity revert payload into a human-readable reason, or null
// if it isn't one of the standard shapes.
function decodeStandardRevertReason(data) {
  if (!data || typeof data !== "string" || !data.startsWith("0x")) return null;
  try {
    if (data.startsWith(ERROR_STRING_SELECTOR)) {
      const [reason] = ethers.AbiCoder.defaultAbiCoder().decode(["string"], "0x" + data.slice(10));
      return `Error(string): ${reason}`;
    }
    if (data.startsWith(PANIC_SELECTOR)) {
      const [code] = ethers.AbiCoder.defaultAbiCoder().decode(["uint256"], "0x" + data.slice(10));
      return `Panic(uint256): 0x${code.toString(16)}`;
    }
  } catch (_) {
    return null;
  }
  return null;
}

/**
 * Check if a Uniswap V3 pool exists for (tokenA, tokenB, fee).
 * Factory.getPool() returns the deterministic pool address; pool exists iff that address has code.
 * Uses raw call so that empty/failed response (e.g. no Factory on chain) returns exists: false instead of throwing.
 */
async function poolExists(provider, tokenA, tokenB, fee, factoryAddress) {
  const iface = new ethers.Interface(FACTORY_ABI);
  const data = iface.encodeFunctionData("getPool", [tokenA, tokenB, fee]);
  const result = await provider.call({ to: factoryAddress, data });
  if (!result || result === "0x" || result.length < 66) {
    return { exists: false, poolAddress: null };
  }
  const poolAddress = ethers.getAddress("0x" + result.slice(-40));
  if (poolAddress === ethers.ZeroAddress) return { exists: false, poolAddress };
  const code = await provider.getCode(poolAddress);
  const exists = code && code.length > 2;
  return { exists, poolAddress };
}

async function main() {
  const amountInOnly = process.argv.includes("--amount-in-only");
  const logInfo = (...args) => {
    if (amountInOnly) console.error(...args);
    else console.log(...args);
  };

  let rpc;
  try {
    rpc = resolveRpcUrl();
  } catch (err) {
    console.error(err.message || err);
    process.exit(1);
  }

  const provider = new ethers.JsonRpcProvider(rpc);
  const chains = loadChainsConfig();
  const detectedChainId = Number((await provider.getNetwork()).chainId);
  const chainId = process.env.CHAIN_ID ? Number(process.env.CHAIN_ID) : detectedChainId;
  const chainConfig = chains[String(chainId)];
  if (!chainConfig) {
    throw new Error(`Missing chain config in chains.json for chainId=${chainId}`);
  }
  const uni = chainConfig.uniswapV3 || {};

  let quoterAddress;
  let factoryAddress;
  let tokenIn;
  let tokenOut;
  try {
    quoterAddress = requiredAddress(process.env.QUOTER || uni.quoterV2, "QUOTER or chains.json uniswapV3.quoterV2");
    factoryAddress = requiredAddress(process.env.FACTORY || uni.factory, "FACTORY or chains.json uniswapV3.factory");
    tokenIn = requiredAddress(process.env.TOKEN_IN || chainConfig.wETH, "TOKEN_IN or chains.json wETH");
    tokenOut = requiredAddress(process.env.TOKEN_OUT || chainConfig.usdcAddress, "TOKEN_OUT or chains.json usdcAddress");
  } catch (err) {
    console.error(err.message || err);
    process.exit(1);
  }
  const fee = process.env.FEE ? parseInt(process.env.FEE, 10) : Number(uni.defaultFee || 3000);
  const sqrtPriceLimitX96 = 0n;

  const quoter = new ethers.Contract(quoterAddress, QUOTER_V2_ABI, provider);
  const tokenOutDecimals = await new ethers.Contract(tokenOut, ["function decimals() view returns (uint8)"], provider).decimals();

  const { exists: poolExistsForFee, poolAddress } = await poolExists(provider, tokenIn, tokenOut, fee, factoryAddress);
  const configuredPoolRaw = process.env.POOL || resolveWethUsdcPool(uni, fee);
  let configuredPoolAddr = null;
  try {
    if (configuredPoolRaw) {
      const a = ethers.getAddress(configuredPoolRaw);
      if (a !== ethers.ZeroAddress) configuredPoolAddr = a;
    }
  } catch {
    configuredPoolAddr = null;
  }
  const hasConfiguredPool = Boolean(configuredPoolAddr);
  logInfo("chainId:", chainId);
  logInfo("factory:", factoryAddress);
  logInfo("quoter:", quoterAddress);
  logInfo("Pool exists:", poolExistsForFee, "| pool:", poolAddress);
  if (hasConfiguredPool) {
    logInfo("Configured pool (chains.json/env):", configuredPoolAddr);
    try {
      const cfg = configuredPoolAddr;
      const pCode = await provider.getCode(cfg);
      if (pCode && pCode !== "0x") {
        const poolFac = new ethers.Contract(cfg, POOL_FACTORY_ABI, provider);
        const onChainFactory = await poolFac.factory();
        if (ethers.getAddress(onChainFactory) !== ethers.getAddress(factoryAddress)) {
          console.error(
            `wethUsdcPool3000 (${cfg}) belongs to factory ${onChainFactory}, but chains.json uniswapV3.factory is ${factoryAddress}. ` +
              `Update wethUsdcPool3000 to the pool from getPool(wETH, USDC, fee) on this factory (or create the pool first).`
          );
          process.exit(1);
        }
        if (poolExistsForFee && poolAddress && ethers.getAddress(poolAddress) !== cfg) {
          console.error(
            `wethUsdcPool3000 (${cfg}) does not match factory.getPool(...) (${poolAddress}) for this pair/fee. Update chains.json.`
          );
          process.exit(1);
        }
      }
    } catch (e) {
      console.error("Failed to validate configured pool vs factory:", e?.message || e);
      process.exit(1);
    }
  }

  if (!poolExistsForFee) {
    console.error("");
    console.error(
      `No Uniswap V3 pool for tokenIn/tokenOut/fee on factory ${factoryAddress} (getPool returned empty or no bytecode).`
    );
    console.error("Fix: create WTAO/USDC pool on this factory, add liquidity, then set chains.json uniswapV3.wethUsdcPool3000 to that pool.");
    console.error(
      "Example: CHAIN_ID=945 PRIVATE_KEY=... node script/js/create-pool-v3.js   # uses FACTORY / NPM from chains.json (must match the same factory)"
    );
    console.error("Also ensure uniswapV3.quoterV2 is deployed for this factory so quotes match what your swap router uses.");
    process.exit(1);
  }

  if (process.env.AMOUNT_IN) {
    const amountInBig = BigInt(process.env.AMOUNT_IN);
    logInfo("mode:", "quoteExactInputSingle (AMOUNT_IN = tokenIn smallest units)");
    logInfo("amountIn (raw):", amountInBig.toString());
    logInfo("amountIn (WETH if 18dp tokenIn):", ethers.formatEther(amountInBig));
    const paramsIn = {
      tokenIn,
      tokenOut,
      amountIn: amountInBig,
      fee,
      sqrtPriceLimitX96,
    };
    try {
      const result = await quoter.quoteExactInputSingle.staticCall(paramsIn);
      const outAmt = result[0];
      if (amountInOnly) {
        process.stdout.write(`${outAmt.toString()}\n`);
      } else {
        console.log("amountOut (raw):", outAmt.toString());
        console.log("amountOut (tokenOut):", ethers.formatUnits(outAmt, tokenOutDecimals));
        if (result[3] != null) console.log("gasEstimate:", result[3].toString());
      }
    } catch (e) {
      const data = e.data ?? e.error?.data;
      const outAmt = decodeRevertQuoterV2FirstUint(data);
      if (outAmt != null) {
        if (amountInOnly) {
          process.stdout.write(`${outAmt.toString()}\n`);
        } else {
          console.log("amountOut (raw, from revert):", outAmt.toString());
          console.log("amountOut (tokenOut):", ethers.formatUnits(outAmt, tokenOutDecimals));
        }
        return;
      }
      const reason = decodeStandardRevertReason(data) ?? e.reason;
      if (reason) console.error("Quote failed:", reason);
      console.error("Revert data length:", data?.length ?? 0);
      console.error("Revert data:", data ?? "none");
      if (e.message) console.error("Message:", e.message);
      process.exit(1);
    }
    return;
  }

  const amountOut = process.env.AMOUNT_OUT ? BigInt(process.env.AMOUNT_OUT) : 10n * 10n ** 6n; // 10 USDC
  // QuoterV2: quoteExactOutputSingle(struct params) with .amount = desired output
  const params = {
    tokenIn,
    tokenOut,
    amount: amountOut,
    fee,
    sqrtPriceLimitX96,
  };

  try {
    const result = await quoter.quoteExactOutputSingle.staticCall(params);
    const amountIn = result[0];
    if (amountInOnly) {
      process.stdout.write(`${amountIn.toString()}\n`);
    } else {
      console.log("amountIn (wei):", amountIn.toString());
      console.log("amountIn (wETH):", ethers.formatEther(amountIn));
      if (result[3] != null) console.log("gasEstimate:", result[3].toString());
    }
  } catch (e) {
    const data = e.data ?? e.error?.data;
    const amountIn = decodeRevertQuoterV2FirstUint(data);
    if (amountIn != null) {
      if (amountInOnly) {
        process.stdout.write(`${amountIn.toString()}\n`);
      } else {
        console.log("amountIn (wei, from revert):", amountIn.toString());
        console.log("amountIn (wETH):", ethers.formatEther(amountIn));
      }
      return;
    }
    // Not a QuoterV2 return-via-revert: this is a genuine failure. Surface the reason.
    const reason = decodeStandardRevertReason(data) ?? e.reason;
    if (reason) console.error("Quote failed:", reason);
    console.error("Revert data length:", data?.length ?? 0);
    console.error("Revert data:", data ?? "none");
    if (e.message) console.error("Message:", e.message);
    if (!data || data === "null" || data === null) {
      console.error("");
      console.error("Your RPC did not return revert data. Try:");
      console.error("  1. A different RPC (e.g. Alchemy, Infura) that returns revert payloads.");
      console.error("  2. A local fork: anvil --fork-url $SEPOLIA_RPC_URL");
      console.error("     Then: RPC_URL=http://127.0.0.1:8545 node script/js/quote-v3.js");
    }
    process.exit(1);
  }
}

main();
