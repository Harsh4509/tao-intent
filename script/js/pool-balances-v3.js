import { ethers } from "ethers";
import { loadChainsConfig, requiredAddress, resolveRpcUrl, resolveWethUsdcPool } from "./utils/chain-config.js";

const ERC20_ABI = [
  "function balanceOf(address owner) view returns (uint256)",
  "function decimals() view returns (uint8)",
  "function symbol() view returns (string)",
];

const POOL_ABI = [
  "function token0() view returns (address)",
  "function token1() view returns (address)",
  "function fee() view returns (uint24)",
  "function liquidity() view returns (uint128)",
  "function slot0() view returns (uint160 sqrtPriceX96, int24 tick, uint16 observationIndex, uint16 observationCardinality, uint16 observationCardinalityNext, uint8 feeProtocol, bool unlocked)",
];

const FACTORY_ABI = [
  "function getPool(address tokenA, address tokenB, uint24 fee) view returns (address)",
];

function formatAmount(raw, decimals) {
  return ethers.formatUnits(raw, decimals);
}

async function main() {
  const rpc = resolveRpcUrl();
  const provider = new ethers.JsonRpcProvider(rpc);
  const chains = loadChainsConfig();
  const detectedChainId = Number((await provider.getNetwork()).chainId);
  const chainId = process.env.CHAIN_ID ? Number(process.env.CHAIN_ID) : detectedChainId;
  const chainConfig = chains[String(chainId)];
  if (!chainConfig) {
    throw new Error(`Missing chain config in chains.json for chainId=${chainId}`);
  }
  const uni = chainConfig.uniswapV3 || {};

  const tokenA = requiredAddress(process.env.TOKEN_A || chainConfig.wETH, "TOKEN_A or chains.json wETH");
  const tokenB = requiredAddress(process.env.TOKEN_B || chainConfig.usdcAddress, "TOKEN_B or chains.json usdcAddress");
  const feeParam = process.env.FEE ? Number(process.env.FEE) : Number(uni.defaultFee || 3000);
  const factoryAddress = requiredAddress(process.env.FACTORY || uni.factory, "FACTORY or chains.json uniswapV3.factory");

  let poolAddress = process.env.POOL;
  if (!poolAddress) {
    const configured = resolveWethUsdcPool(uni, feeParam);
    if (configured && configured !== ethers.ZeroAddress) {
      poolAddress = configured;
    }
  }
  if (!poolAddress) {
    const factory = new ethers.Contract(factoryAddress, FACTORY_ABI, provider);
    poolAddress = await factory.getPool(tokenA, tokenB, feeParam);
  }
  if (!poolAddress || poolAddress === ethers.ZeroAddress) {
    throw new Error("Pool not found. Set POOL or provide TOKEN_A/TOKEN_B/FEE for an existing pool.");
  }

  const pool = new ethers.Contract(poolAddress, POOL_ABI, provider);

  const [token0Addr, token1Addr, fee, liquidity, slot0] = await Promise.all([
    pool.token0(),
    pool.token1(),
    pool.fee(),
    pool.liquidity(),
    pool.slot0(),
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

  console.log("chainId:", chainId);
  console.log("factory:", factoryAddress);
  console.log("Pool:", poolAddress);
  console.log(`token0: ${token0Addr} (${sym0})`);
  console.log(`token1: ${token1Addr} (${sym1})`);
  console.log("fee:", fee.toString());
  console.log("liquidity:", liquidity.toString());
  console.log("%s balance raw:", sym0, bal0.toString());
  console.log("%s balance:", sym0, formatAmount(bal0, dec0));
  console.log("%s balance raw:", sym1, bal1.toString());
  console.log("%s balance:", sym1, formatAmount(bal1, dec1));
  console.log("slot0.sqrtPriceX96:", slot0.sqrtPriceX96.toString());
  console.log("slot0.tick:", slot0.tick.toString());
}

main().catch((err) => {
  console.error(err.message || err);
  process.exit(1);
});
