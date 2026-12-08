import { ethers } from "ethers";
import { loadChainsConfig, resolveRpcUrl } from "./utils/chain-config.js";

const DEFAULT_FEE = 3000;
const DEFAULT_ETH_PRICE_USDC = 2500;
const MIN_ETH_PRICE_USDC = 2000;
const MAX_ETH_PRICE_USDC = 3000;
const FEE_TICK_SPACING = {
  100: 1,
  500: 10,
  3000: 60,
  10000: 200,
};

const FACTORY_ABI = [
  "function getPool(address tokenA, address tokenB, uint24 fee) view returns (address)",
];

const FACTORY_IFACE = new ethers.Interface([
  "event PoolCreated(address indexed token0, address indexed token1, uint24 indexed fee, int24 tickSpacing, address pool)",
]);

const ERC20_ABI = [
  "function decimals() view returns (uint8)",
  "function symbol() view returns (string)",
];

const NPM_ABI = [
  "function createAndInitializePoolIfNecessary(address token0,address token1,uint24 fee,uint160 sqrtPriceX96) payable returns (address pool)",
];

function requiredEnv(name) {
  const value = process.env[name];
  if (!value) throw new Error(`Missing required env var: ${name}`);
  return value;
}

function floorToSpacing(value, spacing) {
  const v = BigInt(value);
  const s = BigInt(spacing);
  if (v >= 0n) return Number((v / s) * s);
  return Number(-(((-v + s - 1n) / s) * s));
}

function tickToSqrtPriceX96(tick) {
  const sqrtPrice = Math.pow(1.0001, tick / 2);
  const sqrtPriceX96 = BigInt(Math.floor(sqrtPrice * 2 ** 96));
  if (sqrtPriceX96 <= 0n) {
    throw new Error("Computed invalid sqrtPriceX96");
  }
  return sqrtPriceX96;
}

function poolAddressFromReceipt(receipt, factoryAddress) {
  const want = factoryAddress.toLowerCase();
  for (const log of receipt.logs) {
    if (log.address.toLowerCase() !== want) continue;
    try {
      const parsed = FACTORY_IFACE.parseLog({ topics: log.topics, data: log.data });
      if (parsed?.name === "PoolCreated") {
        return ethers.getAddress(parsed.args.pool);
      }
    } catch {
      /* different event */
    }
  }
  return ethers.ZeroAddress;
}

async function sleep(ms) {
  await new Promise((r) => setTimeout(r, ms));
}

async function readPoolAddress(factory, tokenA, tokenB, fee, receipt, factoryAddress) {
  let pool = poolAddressFromReceipt(receipt, factoryAddress);
  if (pool !== ethers.ZeroAddress) {
    return pool;
  }
  for (let i = 0; i < 12; i += 1) {
    pool = await factory.getPool(tokenA, tokenB, fee);
    if (pool !== ethers.ZeroAddress) {
      return pool;
    }
    await sleep(250);
  }
  return ethers.ZeroAddress;
}

function priceToTick(priceToken1PerToken0, decimals0, decimals1) {
  if (priceToken1PerToken0 <= 0) {
    throw new Error("Price must be positive");
  }
  const decimalAdjust = 10 ** (Number(decimals0) - Number(decimals1));
  const adjusted = priceToken1PerToken0 * decimalAdjust;
  return Math.floor(Math.log(adjusted) / Math.log(1.0001));
}

async function main() {
  const rpc = resolveRpcUrl();
  const privateKey = requiredEnv("PRIVATE_KEY");
  const provider = new ethers.JsonRpcProvider(rpc);
  const wallet = new ethers.Wallet(privateKey, provider);

  const chains = loadChainsConfig();
  const detectedChainId = Number((await provider.getNetwork()).chainId);
  const chainId = process.env.CHAIN_ID ? Number(process.env.CHAIN_ID) : detectedChainId;
  const chainConfig = chains[String(chainId)];
  if (!chainConfig) {
    throw new Error(`Missing chain config in chains.json for chainId=${chainId}`);
  }
  const uni = chainConfig.uniswapV3 || {};
  if (!uni.factory || !uni.nonfungiblePositionManager) {
    throw new Error(`Missing uniswapV3.factory/nonfungiblePositionManager for chainId=${chainId}`);
  }

  const tokenA = ethers.getAddress(process.env.TOKEN_A || chainConfig.wETH);
  const tokenB = ethers.getAddress(process.env.TOKEN_B || chainConfig.usdcAddress);
  const fee = process.env.FEE ? Number(process.env.FEE) : Number(uni.defaultFee || DEFAULT_FEE);
  const factoryAddress = ethers.getAddress(process.env.FACTORY || uni.factory);
  const npmAddress = ethers.getAddress(process.env.NONFUNGIBLE_POSITION_MANAGER || uni.nonfungiblePositionManager);
  const ethPriceUsdc = process.env.INIT_ETH_PRICE_USDC ? Number(process.env.INIT_ETH_PRICE_USDC) : DEFAULT_ETH_PRICE_USDC;
  const allowOutOfRangePrice = process.env.ALLOW_OUT_OF_RANGE_PRICE === "1";
  if (!allowOutOfRangePrice && (ethPriceUsdc < MIN_ETH_PRICE_USDC || ethPriceUsdc > MAX_ETH_PRICE_USDC)) {
    throw new Error(
      `INIT_ETH_PRICE_USDC must be in [${MIN_ETH_PRICE_USDC}, ${MAX_ETH_PRICE_USDC}] unless ALLOW_OUT_OF_RANGE_PRICE=1`
    );
  }

  const factory = new ethers.Contract(factoryAddress, FACTORY_ABI, provider);
  const existing = await factory.getPool(tokenA, tokenB, fee);
  if (existing !== ethers.ZeroAddress) {
    console.log("Pool already exists:", existing);
    return;
  }

  const token0Address = tokenA.toLowerCase() < tokenB.toLowerCase() ? tokenA : tokenB;
  const token1Address = token0Address === tokenA ? tokenB : tokenA;
  const token0 = new ethers.Contract(token0Address, ERC20_ABI, provider);
  const token1 = new ethers.Contract(token1Address, ERC20_ABI, provider);
  const [symbol0, symbol1, decimals0, decimals1] = await Promise.all([
    token0.symbol(),
    token1.symbol(),
    token0.decimals(),
    token1.decimals(),
  ]);

  const chainWeth = ethers.getAddress(chainConfig.wETH);
  const isToken0Weth = token0Address.toLowerCase() === chainWeth.toLowerCase();
  const priceToken1PerToken0 = isToken0Weth ? ethPriceUsdc : 1 / ethPriceUsdc;
  const rawInitTick = priceToTick(priceToken1PerToken0, decimals0, decimals1);
  const tickSpacing = FEE_TICK_SPACING[fee];
  const initTick = tickSpacing ? floorToSpacing(rawInitTick, tickSpacing) : rawInitTick;
  const sqrtPriceX96 = tickToSqrtPriceX96(initTick);
  if (sqrtPriceX96 <= 0n) {
    throw new Error("Invalid sqrtPriceX96 computed from init tick");
  }

  console.log("wallet:", wallet.address);
  console.log("chainId:", chainId);
  console.log("factory:", factoryAddress);
  console.log("nonfungiblePositionManager:", npmAddress);
  console.log(`token0/token1: ${symbol0}/${symbol1}`);
  console.log("fee:", fee);
  console.log("INIT_ETH_PRICE_USDC:", ethPriceUsdc);
  console.log("init tick (raw):", rawInitTick);
  if (tickSpacing) {
    console.log("tick spacing:", tickSpacing);
    console.log("init tick (aligned):", initTick);
  }
  console.log("sqrtPriceX96:", sqrtPriceX96.toString());

  const npm = new ethers.Contract(npmAddress, NPM_ABI, wallet);
  const tx = await npm.createAndInitializePoolIfNecessary(
    token0Address,
    token1Address,
    fee,
    sqrtPriceX96,
  );
  console.log("create/init tx:", tx.hash);
  const receipt = await tx.wait();
  console.log("confirmed in block:", receipt.blockNumber);

  const created = await readPoolAddress(factory, tokenA, tokenB, fee, receipt, factoryAddress);
  if (created === ethers.ZeroAddress) {
    throw new Error("Pool creation tx succeeded but pool address could not be resolved (logs + getPool retries).");
  }
  console.log("pool:", created);
}

main().catch((err) => {
  console.error(err.message || err);
  process.exit(1);
});
