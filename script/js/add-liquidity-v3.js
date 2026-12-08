/**
 * Add Uniswap V3 WETH/USDC liquidity via NPM.mint.
 *
 * Balanced deposit (AMOUNT_WETH_DESIRED + AMOUNT_USDC_DESIRED):
 *   - STRICT_PRICE_RANGE defaults on (no silent full-range widen); set STRICT_PRICE_RANGE=0 to override.
 *   - BALANCE_DEPOSIT=1 recommended (set in create-pools-and-liquidity.sh).
 *   - Rejects mint previews where either token is below MIN_DEPOSIT_BPS (default 1%) of desired.
 *
 * Env: MIN_DEPOSIT_BPS, STRICT_PRICE_RANGE, BALANCE_DEPOSIT, TICK_LOWER/TICK_UPPER, FEE (else chains.json defaultFee).
 */
import { ethers } from "ethers";
import { loadChainsConfig, resolveRpcUrl } from "./utils/chain-config.js";

const DEFAULT_FEE = 3000;
const DEFAULT_PRICE_LOWER = 2000;
const DEFAULT_PRICE_UPPER = 3000;

const ERC20_ABI = [
  "function approve(address spender, uint256 value) returns (bool)",
  "function allowance(address owner, address spender) view returns (uint256)",
  "function balanceOf(address owner) view returns (uint256)",
  "function decimals() view returns (uint8)",
  "function symbol() view returns (string)",
];

const NPM_ABI = [
  "function mint((address token0,address token1,uint24 fee,int24 tickLower,int24 tickUpper,uint256 amount0Desired,uint256 amount1Desired,uint256 amount0Min,uint256 amount1Min,address recipient,uint256 deadline)) payable returns (uint256 tokenId,uint128 liquidity,uint256 amount0,uint256 amount1)",
];

const POOL_ABI = [
  "function tickSpacing() view returns (int24)",
  "function slot0() view returns (uint160 sqrtPriceX96, int24 tick, uint16 observationIndex, uint16 observationCardinality, uint16 observationCardinalityNext, uint8 feeProtocol, bool unlocked)",
  "function liquidity() view returns (uint128)",
];

const DEFAULT_MIN_DEPOSIT_BPS = 100n;
const EXTREME_TICK_THRESHOLD = 850000;

const FACTORY_ABI = [
  "function getPool(address tokenA, address tokenB, uint24 fee) view returns (address)",
];

function requiredEnv(name) {
  const value = process.env[name];
  if (!value) {
    throw new Error(`Missing required env var: ${name}`);
  }
  return value;
}

function floorToSpacing(value, spacing) {
  const v = BigInt(value);
  const s = BigInt(spacing);
  if (v >= 0n) return Number((v / s) * s);
  return Number(-(((-v + s - 1n) / s) * s));
}

function ceilToSpacing(value, spacing) {
  const v = BigInt(value);
  const s = BigInt(spacing);
  if (v >= 0n) return Number(((v + s - 1n) / s) * s);
  return Number(-(((-v) / s) * s));
}

function priceToTick(priceToken1PerToken0, decimals0, decimals1) {
  if (priceToken1PerToken0 <= 0) {
    throw new Error("Price must be positive");
  }
  const decimalAdjust = 10 ** (Number(decimals0) - Number(decimals1));
  const adjusted = priceToken1PerToken0 * decimalAdjust;
  return Math.floor(Math.log(adjusted) / Math.log(1.0001));
}

async function maybeApprove(token, owner, spender, requiredAmount, symbol) {
  const allowance = await token.allowance(owner, spender);
  if (allowance >= requiredAmount) {
    console.log("%s allowance already sufficient:", symbol, allowance.toString());
    return;
  }
  console.log(`${symbol} approving ${requiredAmount.toString()}...`);
  const tx = await token.approve(spender, requiredAmount);
  console.log("%s approve tx:", symbol, tx.hash);
  await tx.wait();
}

function amountsForPair(token0Address, token1Address, wethAddress, usdcAddress, wethRaw, usdcRaw) {
  if (token0Address.toLowerCase() === wethAddress.toLowerCase()) {
    return { amount0Desired: wethRaw, amount1Desired: usdcRaw };
  }
  if (token1Address.toLowerCase() === wethAddress.toLowerCase()) {
    return { amount0Desired: usdcRaw, amount1Desired: wethRaw };
  }
  if (token0Address.toLowerCase() === usdcAddress.toLowerCase()) {
    return { amount0Desired: usdcRaw, amount1Desired: wethRaw };
  }
  return { amount0Desired: wethRaw, amount1Desired: usdcRaw };
}

async function mintStatic(npm, params) {
  try {
    await npm.mint.staticCall(params);
    return true;
  } catch {
    return false;
  }
}

/** NPM.mint returns (tokenId, liquidity, amount0, amount1). */
function mintPreviewConsumed(result) {
  const used0 = result.amount0 ?? result[2];
  const used1 = result.amount1 ?? result[3];
  if (used0 === undefined || used1 === undefined) {
    throw new Error("mint.staticCall: unexpected return shape (expected amount0/amount1)");
  }
  return { used0: BigInt(used0.toString()), used1: BigInt(used1.toString()) };
}

function consumedBps(consumed, desired) {
  if (desired === 0n) {
    return consumed > 0n ? 10000n : 0n;
  }
  return (consumed * 10000n) / desired;
}

function resolveMinDepositBps() {
  if (!process.env.MIN_DEPOSIT_BPS) {
    return DEFAULT_MIN_DEPOSIT_BPS;
  }
  const bps = BigInt(process.env.MIN_DEPOSIT_BPS);
  if (bps < 0n || bps > 10000n) {
    throw new Error(`MIN_DEPOSIT_BPS must be between 0 and 10000, got: ${process.env.MIN_DEPOSIT_BPS}`);
  }
  return bps;
}

function wantsBalancedWethUsdcDeposit(wethDesiredRaw, usdcDesiredRaw) {
  return wethDesiredRaw > 0n && usdcDesiredRaw > 0n;
}

function resolveStrictPriceRange(wethDesiredRaw, usdcDesiredRaw) {
  if (process.env.STRICT_PRICE_RANGE === "1") {
    return true;
  }
  if (process.env.STRICT_PRICE_RANGE === "0") {
    return false;
  }
  return wantsBalancedWethUsdcDeposit(wethDesiredRaw, usdcDesiredRaw);
}

/**
 * Reject mint previews where NPM accepts the call but consumes almost all of one token
 * (common when pool tick is outside the position range or price is at an extreme).
 */
function assertBalancedMintPreview({
  used0,
  used1,
  amount0Desired,
  amount1Desired,
  wethDesiredRaw,
  usdcDesiredRaw,
  wethAddress,
  usdcAddress,
  token0Address,
  wethDecimals,
  usdcDecimals,
  minDepositBps,
  tickCurrent,
  tickLower,
  tickUpper,
}) {
  if (!wantsBalancedWethUsdcDeposit(wethDesiredRaw, usdcDesiredRaw)) {
    return;
  }

  const wethUsed =
    token0Address.toLowerCase() === wethAddress.toLowerCase() ? used0 : used1;
  const usdcUsed =
    token0Address.toLowerCase() === usdcAddress.toLowerCase() ? used0 : used1;

  const tickInRange = tickCurrent >= tickLower && tickCurrent <= tickUpper;
  if (!tickInRange) {
    throw new Error(
      `Pool tick ${tickCurrent} is outside mint range [${tickLower}, ${tickUpper}]. ` +
        "Swaps will not use this liquidity. Align price (create-pool init / careful swaps) or set TICK_LOWER/TICK_UPPER to include the current tick.",
    );
  }

  const wethBps = consumedBps(wethUsed, wethDesiredRaw);
  const usdcBps = consumedBps(usdcUsed, usdcDesiredRaw);
  if (wethBps < minDepositBps || usdcBps < minDepositBps) {
    throw new Error(
      "Mint preview is degenerate (NPM would accept the tx but consume almost one token only). " +
        `wanted ${ethers.formatUnits(wethDesiredRaw, wethDecimals)} WETH + ${ethers.formatUnits(usdcDesiredRaw, usdcDecimals)} USDC; ` +
        `preview consumed ${ethers.formatUnits(wethUsed, wethDecimals)} WETH (${wethBps} bps) and ` +
        `${ethers.formatUnits(usdcUsed, usdcDecimals)} USDC (${usdcBps} bps). ` +
        `Pool tick ${tickCurrent}, range [${tickLower}, ${tickUpper}]. ` +
        "Do not rebalance with random swaps; fix pool price and tick range first.",
    );
  }
}

async function maximizeUsdcWithinBudget(npm, baseParams, wethRaw, usdcBudgetRaw, token0Address, token1Address, wethAddress, usdcAddress) {
  if (wethRaw === 0n || usdcBudgetRaw === 0n) {
    return { wethRaw, usdcRaw: 0n };
  }

  let lo = 0n;
  let hi = usdcBudgetRaw;
  if (!(await mintStatic(npm, { ...baseParams, ...amountsForPair(token0Address, token1Address, wethAddress, usdcAddress, wethRaw, hi) }))) {
    return { wethRaw, usdcRaw: 0n };
  }

  let best = hi;
  for (let i = 0; i < 96; i += 1) {
    const mid = (lo + hi + 1n) / 2n;
    const ok = await mintStatic(npm, { ...baseParams, ...amountsForPair(token0Address, token1Address, wethAddress, usdcAddress, wethRaw, mid) });
    if (ok) {
      best = mid;
      lo = mid;
    } else {
      hi = mid - 1n;
    }
    if (lo >= hi) break;
  }

  return { wethRaw, usdcRaw: best };
}

async function maximizeWethWithinUsdcBudget(
  npm,
  baseParams,
  wethTargetRaw,
  usdcBudgetRaw,
  token0Address,
  token1Address,
  wethAddress,
  usdcAddress
) {
  if (wethTargetRaw === 0n || usdcBudgetRaw === 0n) {
    return 0n;
  }

  let lo = 1n;
  let hi = wethTargetRaw;
  if (!(await mintStatic(npm, { ...baseParams, ...amountsForPair(token0Address, token1Address, wethAddress, usdcAddress, hi, usdcBudgetRaw) }))) {
    if (!(await mintStatic(npm, { ...baseParams, ...amountsForPair(token0Address, token1Address, wethAddress, usdcAddress, lo, usdcBudgetRaw) }))) {
      return 0n;
    }
    let best = lo;
    while (lo <= hi) {
      const mid = (lo + hi + 1n) / 2n;
      const ok = await mintStatic(npm, { ...baseParams, ...amountsForPair(token0Address, token1Address, wethAddress, usdcAddress, mid, usdcBudgetRaw) });
      if (ok) {
        best = mid;
        lo = mid + 1n;
      } else {
        hi = mid - 1n;
      }
    }
    return best;
  }

  return wethTargetRaw;
}

async function mintPreviewAmounts(
  npm,
  baseParams,
  token0Address,
  token1Address,
  wethAddress,
  usdcAddress,
  wethRaw,
  usdcRaw
) {
  const previewRet = await npm.mint.staticCall({
    ...baseParams,
    ...amountsForPair(token0Address, token1Address, wethAddress, usdcAddress, wethRaw, usdcRaw),
  });
  return mintPreviewConsumed(previewRet);
}

/** Find the smallest USDC budget that still deposits ~all target WETH (avoids USDC-only mints). */
async function balanceWethUsdcForMint(
  npm,
  baseParams,
  wethTargetRaw,
  usdcBudgetRaw,
  token0Address,
  token1Address,
  wethAddress,
  usdcAddress
) {
  if (wethTargetRaw === 0n || usdcBudgetRaw === 0n) {
    return { wethRaw: 0n, usdcRaw: 0n };
  }

  const minWeth = (wethTargetRaw * 99n) / 100n;
  const pairAtBudget = amountsForPair(
    token0Address,
    token1Address,
    wethAddress,
    usdcAddress,
    wethTargetRaw,
    usdcBudgetRaw
  );
  if (!(await mintStatic(npm, { ...baseParams, ...pairAtBudget }))) {
    return { wethRaw: 0n, usdcRaw: 0n };
  }

  let lo = 1n;
  let hi = usdcBudgetRaw;
  let bestUsdc = usdcBudgetRaw;
  while (lo <= hi) {
    const mid = (lo + hi) / 2n;
    const { used0, used1 } = await mintPreviewAmounts(
      npm,
      baseParams,
      token0Address,
      token1Address,
      wethAddress,
      usdcAddress,
      wethTargetRaw,
      mid
    );
    const wethUsed =
      token0Address.toLowerCase() === wethAddress.toLowerCase() ? used0 : used1;
    if (wethUsed >= minWeth) {
      bestUsdc = mid;
      hi = mid - 1n;
    } else {
      lo = mid + 1n;
    }
  }

  const { used0, used1 } = await mintPreviewAmounts(
    npm,
    baseParams,
    token0Address,
    token1Address,
    wethAddress,
    usdcAddress,
    wethTargetRaw,
    bestUsdc
  );
  const wethRaw =
    token0Address.toLowerCase() === wethAddress.toLowerCase() ? used0 : used1;
  const usdcRaw =
    token0Address.toLowerCase() === usdcAddress.toLowerCase() ? used0 : used1;

  if (wethRaw < minWeth) {
    throw new Error(
      `balanceWethUsdcForMint: preview only uses ${wethRaw.toString()} wei WETH (target ${wethTargetRaw.toString()}). ` +
        "Pool tick is likely outside the mint range or spot price does not match PRICE_LOWER/PRICE_UPPER.",
    );
  }

  return { wethRaw, usdcRaw };
}

async function fitWethUsdcForMint(npm, baseParams, wethTargetRaw, usdcBudgetRaw, token0Address, token1Address, wethAddress, usdcAddress) {
  if (process.env.BALANCE_DEPOSIT === "1") {
    return balanceWethUsdcForMint(
      npm,
      baseParams,
      wethTargetRaw,
      usdcBudgetRaw,
      token0Address,
      token1Address,
      wethAddress,
      usdcAddress
    );
  }
  const wethCap = await maximizeWethWithinUsdcBudget(
    npm,
    baseParams,
    wethTargetRaw,
    usdcBudgetRaw,
    token0Address,
    token1Address,
    wethAddress,
    usdcAddress
  );
  if (wethCap === 0n) {
    return { wethRaw: wethTargetRaw, usdcRaw: 0n };
  }
  if (wethCap !== wethTargetRaw) {
    return maximizeUsdcWithinBudget(npm, baseParams, wethCap, usdcBudgetRaw, token0Address, token1Address, wethAddress, usdcAddress);
  }
  return maximizeUsdcWithinBudget(npm, baseParams, wethTargetRaw, usdcBudgetRaw, token0Address, token1Address, wethAddress, usdcAddress);
}

async function sleep(ms) {
  await new Promise((r) => setTimeout(r, ms));
}

async function getPoolWithRetry(factory, tokenA, tokenB, fee, attempts = 12, delayMs = 250) {
  for (let i = 0; i < attempts; i += 1) {
    const p = await factory.getPool(tokenA, tokenB, fee);
    if (p !== ethers.ZeroAddress) {
      return p;
    }
    await sleep(delayMs);
  }
  return ethers.ZeroAddress;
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

  const tokenA = ethers.getAddress(process.env.TOKEN_A || chainConfig.wETH);
  const tokenB = ethers.getAddress(process.env.TOKEN_B || chainConfig.usdcAddress);
  const fee = process.env.FEE ? Number(process.env.FEE) : Number(uni.defaultFee || DEFAULT_FEE);
  const slippageBps = process.env.SLIPPAGE_BPS ? BigInt(process.env.SLIPPAGE_BPS) : 100n;
  const deadlineSecs = process.env.DEADLINE_SECS ? BigInt(process.env.DEADLINE_SECS) : 1200n;
  const recipient = ethers.getAddress(process.env.RECIPIENT || wallet.address);
  const priceLowerEthUsdc = process.env.PRICE_LOWER ? Number(process.env.PRICE_LOWER) : DEFAULT_PRICE_LOWER;
  const priceUpperEthUsdc = process.env.PRICE_UPPER ? Number(process.env.PRICE_UPPER) : DEFAULT_PRICE_UPPER;

  if (!(priceLowerEthUsdc > 0 && priceUpperEthUsdc > 0 && priceLowerEthUsdc < priceUpperEthUsdc)) {
    throw new Error("Require PRICE_LOWER > 0, PRICE_UPPER > 0 and PRICE_LOWER < PRICE_UPPER");
  }

  const factoryAddress = ethers.getAddress(process.env.FACTORY || uni.factory);
  const npmAddress = ethers.getAddress(process.env.NONFUNGIBLE_POSITION_MANAGER || uni.nonfungiblePositionManager);

  const factory = new ethers.Contract(factoryAddress, FACTORY_ABI, provider);
  const poolAddress = await getPoolWithRetry(factory, tokenA, tokenB, fee);
  if (poolAddress === ethers.ZeroAddress) {
    throw new Error("Pool does not exist for TOKEN_A/TOKEN_B/FEE");
  }

  const pool = new ethers.Contract(poolAddress, POOL_ABI, provider);
  const tickSpacing = await pool.tickSpacing();
  const slot0 = await pool.slot0();

  const token0Address = tokenA.toLowerCase() < tokenB.toLowerCase() ? tokenA : tokenB;
  const token1Address = token0Address === tokenA ? tokenB : tokenA;

  const token0 = new ethers.Contract(token0Address, ERC20_ABI, wallet);
  const token1 = new ethers.Contract(token1Address, ERC20_ABI, wallet);

  const [symbol0, symbol1, decimals0, decimals1, balance0, balance1] = await Promise.all([
    token0.symbol(),
    token1.symbol(),
    token0.decimals(),
    token1.decimals(),
    token0.balanceOf(wallet.address),
    token1.balanceOf(wallet.address),
  ]);

  const wethAddress = ethers.getAddress(chainConfig.wETH);
  const usdcAddress = ethers.getAddress(chainConfig.usdcAddress);
  const wethDecimals = token0Address.toLowerCase() === wethAddress.toLowerCase() ? decimals0 : decimals1;
  const usdcDecimals = token0Address.toLowerCase() === usdcAddress.toLowerCase() ? decimals0 : decimals1;

  const wethDesiredHumanEarly = process.env.AMOUNT_WETH_DESIRED;
  const usdcDesiredHumanEarly = process.env.AMOUNT_USDC_DESIRED;
  const wethDesiredForPolicy = wethDesiredHumanEarly
    ? ethers.parseUnits(wethDesiredHumanEarly, wethDecimals)
    : 0n;
  const usdcDesiredForPolicy = usdcDesiredHumanEarly
    ? ethers.parseUnits(usdcDesiredHumanEarly, usdcDecimals)
    : 0n;
  const minDepositBps = resolveMinDepositBps();
  const strictPriceRange = resolveStrictPriceRange(wethDesiredForPolicy, usdcDesiredForPolicy);
  if (strictPriceRange && wantsBalancedWethUsdcDeposit(wethDesiredForPolicy, usdcDesiredForPolicy)) {
    console.log(
      "STRICT_PRICE_RANGE active (balanced WETH+USDC deposit): will not widen ticks to full range.",
    );
  }

  const poolLiquidity = await pool.liquidity();
  const spacing = Number(tickSpacing);
  const tickCurrent = Number(slot0.tick);
  const minTick = -887272;
  const maxTick = 887272;
  const defaultTickLower = ceilToSpacing(minTick, spacing);
  const defaultTickUpper = floorToSpacing(maxTick, spacing);
  const manualTicks = process.env.TICK_LOWER || process.env.TICK_UPPER;

  if (Math.abs(tickCurrent) >= EXTREME_TICK_THRESHOLD) {
    console.warn(
      `Pool tick ${tickCurrent} is near the min/max tick boundary; quotes and balanced mints are unreliable. ` +
        "Recover price with small swaps while monitoring tick, or create liquidity on a fresh pool.",
    );
  }
  console.log("pool active liquidity (L):", poolLiquidity.toString());

  let tickLower;
  let tickUpper;
  if (manualTicks) {
    tickLower = process.env.TICK_LOWER ? Number(process.env.TICK_LOWER) : defaultTickLower;
    tickUpper = process.env.TICK_UPPER ? Number(process.env.TICK_UPPER) : defaultTickUpper;
  } else {
    const chainWeth = ethers.getAddress(chainConfig.wETH);
    const isToken0Weth = token0Address.toLowerCase() === chainWeth.toLowerCase();
    const lowerPriceToken1PerToken0 = isToken0Weth ? priceLowerEthUsdc : 1 / priceUpperEthUsdc;
    const upperPriceToken1PerToken0 = isToken0Weth ? priceUpperEthUsdc : 1 / priceLowerEthUsdc;
    const rawLowerTick = priceToTick(lowerPriceToken1PerToken0, decimals0, decimals1);
    const rawUpperTick = priceToTick(upperPriceToken1PerToken0, decimals0, decimals1);
    tickLower = ceilToSpacing(rawLowerTick, spacing);
    tickUpper = floorToSpacing(rawUpperTick, spacing);
    if (tickLower > tickUpper) {
      const tmp = tickLower;
      tickLower = tickUpper;
      tickUpper = tmp;
    }
  }

  if (tickLower >= tickUpper) {
    tickLower = floorToSpacing(tickLower - spacing, spacing);
    tickUpper = ceilToSpacing(tickUpper + spacing, spacing);
  }
  if (tickLower % spacing !== 0 || tickUpper % spacing !== 0) {
    throw new Error(`Ticks must be multiples of tickSpacing=${spacing}`);
  }

  if (tickCurrent < tickLower || tickCurrent > tickUpper) {
    if (manualTicks && process.env.ALLOW_OUT_OF_RANGE_MINT !== "1") {
      throw new Error(
        `Pool current tick ${tickCurrent} is outside manual tick range [${tickLower}, ${tickUpper}]. Adjust TICK_LOWER/TICK_UPPER or set ALLOW_OUT_OF_RANGE_MINT=1.`
      );
    }
    if (manualTicks && process.env.ALLOW_OUT_OF_RANGE_MINT === "1") {
      console.warn(
        `Pool current tick ${tickCurrent} is outside manual range [${tickLower}, ${tickUpper}]; minting out-of-range position (single-sided).`
      );
    }
    if (!manualTicks) {
      if (strictPriceRange) {
        throw new Error(
          `Pool current tick ${tickCurrent} is outside configured ETH/USDC price band ticks [${tickLower}, ${tickUpper}]. ` +
            `Either recreate/reinitialize the pool near your target band, or rerun without STRICT_PRICE_RANGE=1 to widen to full-range.`
        );
      }

      console.warn(
        `Pool current tick ${tickCurrent} is outside price-band ticks [${tickLower}, ${tickUpper}]. ` +
          `Widening to full-range ticks [${defaultTickLower}, ${defaultTickUpper}] so mint can succeed (set STRICT_PRICE_RANGE=1 to abort instead).`
      );
      tickLower = defaultTickLower;
      tickUpper = defaultTickUpper;
      if (tickLower >= tickUpper) {
        throw new Error(`Invalid full-range ticks after widening (spacing=${spacing})`);
      }
    }
  }

  let amount0Desired = process.env.AMOUNT0_DESIRED
    ? BigInt(process.env.AMOUNT0_DESIRED)
    : ethers.parseUnits("0.01", decimals0);
  let amount1Desired = process.env.AMOUNT1_DESIRED
    ? BigInt(process.env.AMOUNT1_DESIRED)
    : ethers.parseUnits("100", decimals1);

  const wethDesiredHuman = process.env.AMOUNT_WETH_DESIRED;
  const usdcDesiredHuman = process.env.AMOUNT_USDC_DESIRED;
  if (wethDesiredHuman || usdcDesiredHuman) {
    let wethDesiredRaw = ethers.parseUnits(wethDesiredHuman || "0", wethDecimals);
    let usdcDesiredRaw = ethers.parseUnits(usdcDesiredHuman || "0", usdcDecimals);
    const wethTokenForCap = new ethers.Contract(wethAddress, ERC20_ABI, provider);
    const wethWalletBalance = await wethTokenForCap.balanceOf(wallet.address);
    if (wethDesiredRaw > wethWalletBalance) {
      console.warn(
        `AMOUNT_WETH_DESIRED (${wethDesiredRaw.toString()} raw) exceeds wallet WETH balance (${wethWalletBalance.toString()}). Capping to wallet balance.`
      );
      wethDesiredRaw = wethWalletBalance;
    }

    const usdcTokenForCap = new ethers.Contract(usdcAddress, ERC20_ABI, provider);
    const usdcWalletBalance = await usdcTokenForCap.balanceOf(wallet.address);
    if (usdcDesiredRaw > usdcWalletBalance) {
      console.warn(
        `AMOUNT_USDC_DESIRED (${usdcDesiredRaw.toString()} raw) exceeds wallet USDC balance (${usdcWalletBalance.toString()}). Capping to wallet balance.`
      );
      usdcDesiredRaw = usdcWalletBalance;
    }

    if (wethDesiredRaw > 0n && usdcDesiredRaw > 0n) {
      const probeDesired = amountsForPair(
        token0Address,
        token1Address,
        wethAddress,
        usdcAddress,
        wethDesiredRaw,
        usdcDesiredRaw
      );
      await maybeApprove(token0, wallet.address, npmAddress, probeDesired.amount0Desired, symbol0);
      await maybeApprove(token1, wallet.address, npmAddress, probeDesired.amount1Desired, symbol1);

      const npmProbe = new ethers.Contract(npmAddress, NPM_ABI, wallet);
      const deadlineProbe = BigInt(Math.floor(Date.now() / 1000)) + deadlineSecs;
      const baseParams = {
        token0: token0Address,
        token1: token1Address,
        fee,
        tickLower,
        tickUpper,
        amount0Min: 0n,
        amount1Min: 0n,
        recipient,
        deadline: deadlineProbe,
      };

      const fitted = await fitWethUsdcForMint(
        npmProbe,
        baseParams,
        wethDesiredRaw,
        usdcDesiredRaw,
        token0Address,
        token1Address,
        wethAddress,
        usdcAddress
      );

      if (fitted.usdcRaw === 0n) {
        throw new Error(
          "Could not find a feasible (WETH, USDC) deposit for this pool/tick range even at USDC budget max. " +
            "Try widening ticks, increasing USDC budget, or lowering WETH."
        );
      }

      const validationWethTarget = wethDesiredForPolicy;
      const validationUsdcTarget = usdcDesiredForPolicy;

      wethDesiredRaw = fitted.wethRaw;
      usdcDesiredRaw = fitted.usdcRaw;

      const fittedPair = amountsForPair(
        token0Address,
        token1Address,
        wethAddress,
        usdcAddress,
        wethDesiredRaw,
        usdcDesiredRaw
      );
      const { used0: fitUsed0, used1: fitUsed1 } = await mintPreviewAmounts(
        npmProbe,
        baseParams,
        token0Address,
        token1Address,
        wethAddress,
        usdcAddress,
        wethDesiredRaw,
        usdcDesiredRaw
      );
      assertBalancedMintPreview({
        used0: fitUsed0,
        used1: fitUsed1,
        amount0Desired: fittedPair.amount0Desired,
        amount1Desired: fittedPair.amount1Desired,
        wethDesiredRaw: validationWethTarget,
        usdcDesiredRaw: validationUsdcTarget,
        wethAddress,
        usdcAddress,
        token0Address,
        wethDecimals,
        usdcDecimals,
        minDepositBps,
        tickCurrent,
        tickLower,
        tickUpper,
      });
    }

    if (token0Address.toLowerCase() === wethAddress.toLowerCase()) {
      amount0Desired = wethDesiredRaw;
      amount1Desired = usdcDesiredRaw;
    } else if (token1Address.toLowerCase() === wethAddress.toLowerCase()) {
      amount0Desired = usdcDesiredRaw;
      amount1Desired = wethDesiredRaw;
    } else if (token0Address.toLowerCase() === usdcAddress.toLowerCase()) {
      amount0Desired = usdcDesiredRaw;
      amount1Desired = wethDesiredRaw;
    } else {
      amount0Desired = wethDesiredRaw;
      amount1Desired = usdcDesiredRaw;
    }

    const wethOnPosition =
      token0Address.toLowerCase() === wethAddress.toLowerCase() ? amount0Desired : amount1Desired;
    const usdcOnPosition =
      token0Address.toLowerCase() === usdcAddress.toLowerCase() ? amount0Desired : amount1Desired;
    if (wethDesiredHuman && wethOnPosition === 0n) {
      throw new Error(
        `WETH amount to add is 0 (wallet may have no WETH on chainId=${chainId}). Wrap ETH or bridge WETH before minting.`
      );
    }
    if (usdcDesiredHuman && usdcOnPosition === 0n) {
      throw new Error(`USDC amount to add is 0 on chainId=${chainId} (check wallet balance).`);
    }
  }

  if (balance0 < amount0Desired) {
    throw new Error(`Insufficient ${symbol0}. Need ${amount0Desired.toString()}, have ${balance0.toString()}`);
  }
  if (balance1 < amount1Desired) {
    throw new Error(`Insufficient ${symbol1}. Need ${amount1Desired.toString()}, have ${balance1.toString()}`);
  }

  const npmPreview = new ethers.Contract(npmAddress, NPM_ABI, wallet);
  const deadlinePreview = BigInt(Math.floor(Date.now() / 1000)) + deadlineSecs;
  const previewParams = {
    token0: token0Address,
    token1: token1Address,
    fee,
    tickLower,
    tickUpper,
    amount0Desired,
    amount1Desired,
    amount0Min: 0n,
    amount1Min: 0n,
    recipient,
    deadline: deadlinePreview,
  };
  let used0;
  let used1;
  try {
    const previewRet = await npmPreview.mint.staticCall(previewParams);
    ({ used0, used1 } = mintPreviewConsumed(previewRet));
  } catch (e) {
    throw new Error(`mint.staticCall preview failed (check tick range vs pool price): ${e.shortMessage || e.message}`);
  }

  const validationWeth =
    wethDesiredForPolicy > 0n ? wethDesiredForPolicy : token0Address.toLowerCase() === wethAddress.toLowerCase() ? amount0Desired : amount1Desired;
  const validationUsdc =
    usdcDesiredForPolicy > 0n ? usdcDesiredForPolicy : token0Address.toLowerCase() === usdcAddress.toLowerCase() ? amount0Desired : amount1Desired;
  assertBalancedMintPreview({
    used0,
    used1,
    amount0Desired,
    amount1Desired,
    wethDesiredRaw: validationWeth,
    usdcDesiredRaw: validationUsdc,
    wethAddress,
    usdcAddress,
    token0Address,
    wethDecimals,
    usdcDecimals,
    minDepositBps,
    tickCurrent,
    tickLower,
    tickUpper,
  });

  const amount0Min = (used0 * (10000n - slippageBps)) / 10000n;
  const amount1Min = (used1 * (10000n - slippageBps)) / 10000n;
  const deadline = BigInt(Math.floor(Date.now() / 1000)) + deadlineSecs;
  const midpointPriceEthUsdc = (priceLowerEthUsdc + priceUpperEthUsdc) / 2;
  const wethTokenForBalance = new ethers.Contract(chainConfig.wETH, ERC20_ABI, provider);
  const wethBalanceRaw = await wethTokenForBalance.balanceOf(wallet.address);
  const wethBalanceWhole = Number(ethers.formatEther(wethBalanceRaw));
  const usdcForOneWeth = midpointPriceEthUsdc;
  const usdcForFullWethBalance = wethBalanceWhole * midpointPriceEthUsdc;

  console.log("wallet:", wallet.address);
  console.log("chainId:", chainId);
  console.log("pool:", poolAddress);
  console.log("token0/token1:", `${symbol0}/${symbol1}`);
  console.log("slot0.tick:", tickCurrent.toString());
  console.log(
    "pool tick in mint range:",
    tickCurrent >= tickLower && tickCurrent <= tickUpper,
    `(${tickCurrent} in [${tickLower}, ${tickUpper}])`,
  );
  console.log("slot0.sqrtPriceX96:", slot0.sqrtPriceX96.toString());
  console.log("amount0Desired:", amount0Desired.toString());
  console.log("amount1Desired:", amount1Desired.toString());
  console.log("amount0 consumed (preview):", used0.toString());
  console.log("amount1 consumed (preview):", used1.toString());
  console.log("tick range:", `${tickLower} -> ${tickUpper}`);
  if (!manualTicks) {
    console.log("price range (ETH in USDC):", `${priceLowerEthUsdc} -> ${priceUpperEthUsdc}`);
  }
  console.log("midpoint ETH price (USDC):", midpointPriceEthUsdc);
  console.log("USDC notional @ midpoint (per 1 WETH):", usdcForOneWeth);
  if (usdcForFullWethBalance > 0) {
    console.log("USDC suggestion for full %s WETH @ midpoint:", wethBalanceWhole.toFixed(4), usdcForFullWethBalance.toFixed(2));
  }
  console.log("amount0Min:", amount0Min.toString());
  console.log("amount1Min:", amount1Min.toString());

  await maybeApprove(token0, wallet.address, npmAddress, amount0Desired, symbol0);
  await maybeApprove(token1, wallet.address, npmAddress, amount1Desired, symbol1);

  const npm = new ethers.Contract(npmAddress, NPM_ABI, wallet);
  const params = {
    token0: token0Address,
    token1: token1Address,
    fee,
    tickLower,
    tickUpper,
    amount0Desired,
    amount1Desired,
    amount0Min,
    amount1Min,
    recipient,
    deadline,
  };

  const tx = await npm.mint(params);
  console.log("mint tx:", tx.hash);
  const receipt = await tx.wait();
  console.log("mint confirmed in block:", receipt.blockNumber);
}

main().catch((err) => {
  console.error(err.message || err);
  process.exit(1);
});
