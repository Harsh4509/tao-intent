/**
 * P16 — native subtensorChainId() (EVM) ↔ Subnets (alpha) roundtrip via TaoAlphaSwap on Subtensor testnet (945).
 *
 * P16: native subtensorChainId() (EVM) -> Subnets   — swapErc20ForAlpha(tokenIn=NATIVE_TOKEN, msg.value)
 * (reverse leg, no separate P-id) Subnets -> native subtensorChainId() (EVM) — swapAlphaForErc20(tokenOut=NATIVE_TOKEN)
 *
 * Recovery is asserted on the on-chain event `amountOut` from the unstake leg vs. the original
 * native amount sent, not wallet balance deltas, so gas spent on the two txs doesn't count against
 * the 95% recovery threshold.
 *
 * Requires:
 *   - PRIVATE_KEY, SUBTENSOR_EVM_TESTNET_RPC_URL
 *   - chains.json taoAlphaSwap on Subtensor (945 / 964 per INTENT_ENV)
 *   - OPEN_INTENT_ALPHA_NETUID, OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY
 */
import { requireBroadcastEnv } from "../lib/env.js";
import { getAlphaStake, ensureStakeAllowance } from "../lib/stake-onchain.js";
import { failScenario, passScenario } from "../lib/report.js";
import {
  MAX_FEE_BPS,
  MIN_RECOVERY_DEN,
  MIN_RECOVERY_NUM,
  getAlphaSwapContext,
  parseAlphaReceivedFromReceipt,
  parseSwapOutputFromReceipt,
} from "../lib/aswap.js";
import { NATIVE_TOKEN } from "../lib/constants.js";

/** 0.2 native subtensorChainId() (18 decimals). */
const TAO_IN = 2n * 10n ** 17n;

async function main(): Promise<void> {
  await requireBroadcastEnv();
  const { wallet, alphaSwap, alphaSwapAddr, netuid, hotkey, coldkey, poolFee, deadline } =
    await getAlphaSwapContext({ requireAlpha: true });

  const nativeBefore = await wallet.provider!.getBalance(wallet.address);
  if (nativeBefore < TAO_IN) {
    failScenario(
      `aswap-rt-p16: wallet needs at least ${TAO_IN} native subtensorChainId() on Subtensor (have ${nativeBefore})`,
    );
  }

  const stakeBefore = await getAlphaStake({ hotkey, coldkey, netuid });

  console.log(`aswap-rt-p16 (P16): swapErc20ForAlpha ${TAO_IN} native subtensorChainId() -> alpha`);
  const stakeTx = await alphaSwap.swapErc20ForAlpha(
    NATIVE_TOKEN,
    TAO_IN,
    netuid,
    coldkey,
    0n, // minAlphaOut — no HTTP quote for same-chain native->alpha
    poolFee,
    deadline,
    MAX_FEE_BPS,
    { value: TAO_IN },
  );
  const stakeReceipt = await stakeTx.wait();
  if (!stakeReceipt || stakeReceipt.status !== 1) {
    failScenario("aswap-rt-p16: swapErc20ForAlpha (P16) reverted");
  }

  let alphaReceived = parseAlphaReceivedFromReceipt(alphaSwap, stakeReceipt);
  if (!alphaReceived || alphaReceived === 0n) {
    const stakeAfter = await getAlphaStake({ hotkey, coldkey, netuid });
    alphaReceived = stakeAfter - stakeBefore;
  }
  if (!alphaReceived || alphaReceived === 0n) {
    failScenario("aswap-rt-p16: could not determine alpha received from P16 swap");
  }

  console.log(`aswap-rt-p16: swapAlphaForErc20 ${alphaReceived} alpha -> native subtensorChainId()`);
  await ensureStakeAllowance({ wallet, spender: alphaSwapAddr, netuid, alphaAmount: alphaReceived });

  const unstakeTx = await alphaSwap.swapAlphaForErc20(
    netuid,
    hotkey,
    alphaReceived,
    NATIVE_TOKEN,
    1n, // quotedTaoWei — permissive floor, no HTTP quote for same-chain alpha->native
    0n, // minTokenOut — recovery is asserted below via the emitted amountOut
    poolFee,
    deadline,
    MAX_FEE_BPS,
  );
  const unstakeReceipt = await unstakeTx.wait();
  if (!unstakeReceipt || unstakeReceipt.status !== 1) {
    failScenario("aswap-rt-p16: swapAlphaForErc20 reverted");
  }

  const nativeOut = parseSwapOutputFromReceipt(alphaSwap, unstakeReceipt);
  if (!nativeOut || nativeOut === 0n) {
    failScenario("aswap-rt-p16: could not determine native subtensorChainId() received from unstake leg");
  }

  const minNativeOut = (TAO_IN * MIN_RECOVERY_NUM) / MIN_RECOVERY_DEN;
  console.log(
    `aswap-rt-p16: nativeIn=${TAO_IN} nativeOut=${nativeOut} minExpected=${minNativeOut}`,
  );

  if (nativeOut < minNativeOut) {
    failScenario(
      `aswap-rt-p16: native subtensorChainId() recovery below 95% threshold (in=${TAO_IN}, out=${nativeOut}, min=${minNativeOut})`,
    );
  }

  passScenario("aswap-rt-p16: native subtensorChainId() (EVM)<->Subnets roundtrip succeeded with >=95% recovery");
}

main().catch((err) => {
  console.error(err instanceof Error ? err.message : err);
  process.exit(1);
});
