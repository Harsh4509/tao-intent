import { ethers } from "ethers";
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import {
  CHAIN_NAMES,
  chainIdsForEnv,
  getIntentEnv,
  loadChainsConfig,
  requiredAddress,
  rpcUrlForChainId,
} from "./utils/chain-config.js";

const ERC20_ABI = [
  "function balanceOf(address owner) view returns (uint256)",
  "function decimals() view returns (uint8)",
  "function symbol() view returns (string)",
] as const;

const POOL_ABI = [
  "function token0() view returns (address)",
  "function token1() view returns (address)",
  "function fee() view returns (uint24)",
  "function liquidity() view returns (uint128)",
] as const;

const FACTORY_ABI = [
  "function getPool(address tokenA, address tokenB, uint24 fee) view returns (address)",
] as const;

const NATIVE_DECIMALS = 18;

type ChainConfig = {
  usdcAddress?: string;
  wETH?: string;
  uniswapV3?: {
    factory?: string;
    defaultFee?: number;
    wethUsdcPool?: string;
    wethUsdcPool3000?: string;
    wethUsdcPool500?: string;
    wethUsdcPool10000?: string;
  };
};

function loadDotEnv() {
  const repoRoot = path.resolve(
    path.dirname(fileURLToPath(import.meta.url)),
    "../..",
  );
  const envPath = path.join(repoRoot, ".env");
  if (!fs.existsSync(envPath)) return;
  const raw = fs.readFileSync(envPath, "utf8");
  for (const line of raw.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed || trimmed.startsWith("#")) continue;
    const eq = trimmed.indexOf("=");
    if (eq <= 0) continue;
    const key = trimmed.slice(0, eq).trim();
    let value = trimmed.slice(eq + 1).trim();
    if (
      (value.startsWith('"') && value.endsWith('"')) ||
      (value.startsWith("'") && value.endsWith("'"))
    ) {
      value = value.slice(1, -1);
    }
    if (process.env[key] === undefined) {
      process.env[key] = value;
    }
  }
}

function parseAddressArg(): string {
  const arg = process.argv[2] || process.env.ADDRESS;
  if (!arg) {
    throw new Error(
      "Usage: npx tsx show-balances-and-liquidity.ts <address>\n  or set ADDRESS=0x...\n  INTENT_ENV=testnet|mainnet (default testnet)",
    );
  }
  return ethers.getAddress(arg);
}

function formatUnits(raw: bigint, decimals: number): string {
  return ethers.formatUnits(raw, decimals);
}

async function erc20Balance(
  provider: ethers.JsonRpcProvider,
  tokenAddress: string,
  owner: string,
): Promise<{ raw: bigint; decimals: number; symbol: string }> {
  const token = new ethers.Contract(tokenAddress, ERC20_ABI, provider);
  const [raw, decimals, symbol] = await Promise.all([
    token.balanceOf(owner),
    token.decimals(),
    token.symbol(),
  ]);
  return { raw, decimals: Number(decimals), symbol };
}

async function resolvePoolAddress(
  provider: ethers.JsonRpcProvider,
  chainConfig: ChainConfig,
  weth: string,
  usdc: string,
): Promise<string | null> {
  const uni = chainConfig.uniswapV3 ?? {};
  const fee = Number(uni.defaultFee ?? 3000);
  const configured =
    fee === 10000
      ? (uni.wethUsdcPool10000 ?? uni.wethUsdcPool)
      : fee === 500
        ? uni.wethUsdcPool500
        : fee === 3000
          ? (uni.wethUsdcPool3000 ?? uni.wethUsdcPool)
          : uni.wethUsdcPool;
  if (configured && configured !== ethers.ZeroAddress) {
    return ethers.getAddress(configured);
  }
  const factoryAddr = uni.factory;
  if (!factoryAddr || factoryAddr === ethers.ZeroAddress) {
    return null;
  }
  try {
    const factory = new ethers.Contract(factoryAddr, FACTORY_ABI, provider);
    const pool = await factory.getPool(weth, usdc, fee);
    if (!pool || pool === ethers.ZeroAddress) {
      return null;
    }
    return ethers.getAddress(pool);
  } catch {
    return null;
  }
}

async function fetchWalletBalances(
  provider: ethers.JsonRpcProvider,
  address: string,
  chainConfig: ChainConfig,
) {
  const usdc = requiredAddress(
    chainConfig.usdcAddress,
    "chains.json usdcAddress",
  );
  const weth = requiredAddress(chainConfig.wETH, "chains.json wETH");

  const [nativeRaw, usdcBal, wethBal] = await Promise.all([
    provider.getBalance(address),
    erc20Balance(provider, usdc, address),
    erc20Balance(provider, weth, address),
  ]);

  return {
    usdc,
    weth,
    nativeRaw,
    usdcBal,
    wethBal,
  };
}

async function fetchPoolLiquidity(
  provider: ethers.JsonRpcProvider,
  chainConfig: ChainConfig,
  weth: string,
  usdc: string,
) {
  const poolAddress = await resolvePoolAddress(
    provider,
    chainConfig,
    weth,
    usdc,
  );
  if (!poolAddress) {
    return null;
  }

  const pool = new ethers.Contract(poolAddress, POOL_ABI, provider);
  const [token0Addr, token1Addr, fee, liquidity] = await Promise.all([
    pool.token0(),
    pool.token1(),
    pool.fee(),
    pool.liquidity(),
  ]);

  const token0 = new ethers.Contract(token0Addr, ERC20_ABI, provider);
  const token1 = new ethers.Contract(token1Addr, ERC20_ABI, provider);

  const [sym0, sym1, dec0, dec1, bal0, bal1] = await Promise.all([
    token0.symbol(),
    token1.symbol(),
    token0.decimals(),
    token1.decimals(),
    token0.balanceOf(poolAddress),
    token1.balanceOf(poolAddress),
  ]);

  return {
    poolAddress,
    fee: Number(fee),
    liquidity,
    token0: {
      address: token0Addr,
      symbol: sym0,
      decimals: Number(dec0),
      raw: bal0,
    },
    token1: {
      address: token1Addr,
      symbol: sym1,
      decimals: Number(dec1),
      raw: bal1,
    },
  };
}

async function main() {
  loadDotEnv();
  const address = parseAddressArg();
  const intentEnv = getIntentEnv();
  const chainIds = chainIdsForEnv(intentEnv);
  const chains = loadChainsConfig() as Record<string, ChainConfig>;

  console.log(`INTENT_ENV: ${intentEnv}`);
  console.log(`Address: ${address}\n`);

  const poolRows: Array<{
    chainId: number;
    name: string;
    pool: Awaited<ReturnType<typeof fetchPoolLiquidity>>;
    error?: string;
  }> = [];

  for (const chainId of chainIds) {
    const name =
      CHAIN_NAMES[chainId as keyof typeof CHAIN_NAMES] ?? String(chainId);
    const chainConfig = chains[String(chainId)];
    if (!chainConfig) {
      console.log(`=== ${name} (${chainId}) ===`);
      console.log("  (no chains.json entry)\n");
      continue;
    }

    let rpc: string;
    try {
      rpc = rpcUrlForChainId(chainId);
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      console.log(`=== ${name} (${chainId}) ===`);
      console.log(`  error: ${msg}\n`);
      continue;
    }

    const provider = new ethers.JsonRpcProvider(rpc);
    console.log(`=== ${name} (${chainId}) ===`);

    try {
      const balances = await fetchWalletBalances(
        provider,
        address,
        chainConfig,
      );

      console.log(
        `  Native: ${formatUnits(balances.nativeRaw, NATIVE_DECIMALS)}`,
      );
      console.log(
        `  ${balances.usdcBal.symbol}: ${formatUnits(balances.usdcBal.raw, balances.usdcBal.decimals)}`,
      );
      console.log(
        `  ${balances.wethBal.symbol}: ${formatUnits(balances.wethBal.raw, balances.wethBal.decimals)}`,
      );

      let pool: Awaited<ReturnType<typeof fetchPoolLiquidity>> = null;
      let poolError: string | undefined;
      try {
        pool = await fetchPoolLiquidity(
          provider,
          chainConfig,
          balances.weth,
          balances.usdc,
        );
      } catch (err) {
        poolError = err instanceof Error ? err.message : String(err);
      }
      poolRows.push({ chainId, name, pool, error: poolError });
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      console.log(`  error: ${msg}`);
      poolRows.push({ chainId, name, pool: null, error: msg });
    }
    console.log();
  }

  console.log("=== Uniswap V3 WETH/USDC pool liquidity ===\n");

  for (const row of poolRows) {
    console.log(`${row.name} (${row.chainId})`);
    if (row.error) {
      console.log(`  error: ${row.error}\n`);
      continue;
    }
    if (!row.pool) {
      console.log("  (no pool configured or found on factory)\n");
      continue;
    }
    const { poolAddress, fee, liquidity, token0, token1 } = row.pool;
    console.log(`  pool: ${poolAddress} (fee ${fee})`);
    console.log(`  liquidity (L): ${liquidity.toString()}`);
    console.log(
      `  token0 ${token0.symbol}: ${formatUnits(token0.raw, token0.decimals)} (${token0.address})`,
    );
    console.log(
      `  token1 ${token1.symbol}: ${formatUnits(token1.raw, token1.decimals)} (${token1.address})`,
    );
    console.log();
  }
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
