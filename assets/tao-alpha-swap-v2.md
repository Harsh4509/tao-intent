# TaoAlphaSwapV2

One-call router for Subtensor swaps among ERC-20, native TAO, alpha, wstTao, wstAlpha, and gamma. Solvers must not call this contract. `TaoAlphaSwap` (V1) keeps serving alpha ↔ ERC-20 until cutover.

Deploy with `make deploy-tao-alpha-swap-v2` (`script/deploy-tao-alpha-swap-v2.sh`). `forge script` does not work on Subtensor. The script reads `wETH`, `wstTao`, `wstAlphaRegistry`, `defaultAdmin`, and `uniswapV3.swapRouter` from `script/config/chains.json` and then calls `setRouter`. Set `feeBps` afterwards with `setFeeBps(uint16)`. Chain `964` now has `wstTao` and `wstAlphaRegistry`. The script still exits if either key is missing.

## `swap(SwapInstructions)`

```solidity
function swap(SwapInstructions calldata instructions) external payable returns (uint256 amountOut);
```

`amountOut` is the net amount after `feeBps`, in the final asset's units. The contract is `payable` only when `tokenIn` is native TAO; every other kind sends `msg.value == 0`.

| Field | Meaning |
| --- | --- |
| `kind` | One of the twenty kinds below. |
| `tokenIn` / `tokenOut` | ERC-20 address, wTAO, or `0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE` for native TAO. Unused side is zero. Zero on gamma-out. |
| `amountIn` | ERC-20 and wst amounts are 18-decimal token wei. Alpha-in (`AlphaForErc20`, `AlphaForWstAlpha`, `AlphaForWstTao`, `AlphaForWstAlphaOther`, `AlphaForGamma`) is alpha RAO. |
| `minAmountOut` | Minimum amount the caller receives in the final asset. For most kinds this is after `feeBps`. For alpha-out (`Erc20ForAlpha`, `WstAlphaForAlpha`, `WstTaoForAlpha`, `WstAlphaForAlphaOther`) the fee is taken before the alpha leg, so this is the full alpha delivered. On gamma kinds this is gamma base units. |
| `netuid` | Destination subnet on `Erc20ForAlpha`, `Erc20ForWstAlpha`, and `WstTaoForAlpha`. Source subnet on alpha-in and wstAlpha-in. Gamma subnet (must be non-zero) on kinds 16–19. Zero on `Erc20ForErc20`, `Erc20ForWstTao`, `WstTaoForErc20`, and `WstTaoForWstAlpha` (that destination subnet is `netuidOut`). |
| `vault` | Destination vault on `Erc20ForWstTao`, `Erc20ForWstAlpha`, `AlphaForWstAlpha`, and `AlphaForWstTao` (`i_wstTao` on the wstTao kinds). Source vault on `WstTaoForErc20`, `WstAlphaForErc20`, `WstAlphaForAlpha`, `WstTaoForWstAlpha`, `WstAlphaForWstTao`, `WstAlphaForWstAlpha`, `WstTaoForAlpha`, `WstAlphaForAlphaOther`, `WstTaoForGamma`, and `WstAlphaForGamma`. wstAlpha must be `vaultFor(netuid)`. Zero on `AlphaForWstAlphaOther`, `Erc20ForGamma`, `AlphaForGamma`, and on kinds that do not use a vault. |
| `recipientColdkey` | Substrate coldkey for alpha-out and for native-out that should land on Substrate. `bytes32(0)` uses `addressMapping` of the payer (`msg.sender` on `swap`, `user` on `swapFor`) for alpha-out, and sends native to that payer for native-out. wTAO → native requires a non-zero coldkey. |
| `poolFee` | Uniswap V3 fee tier for the ERC-20 hop. Zero when that hop is absent. |
| `deadline` | Unix time; the call reverts after it. |
| `maxFeeBps` | Reverts if `feeBps` on the router is higher. |
| `minUnitsOut` | Vault mint floor (units, RAO-scale). Passed through on deposit kinds. |
| `minAlphaOut` | Floor, in RAO, on alpha bought or redeemed before the fee on the deposit kinds (`Erc20ForWstAlpha`, `WstTaoForWstAlpha`, `WstAlphaForWstAlpha`, `AlphaForWstAlphaOther`). On alpha-out (`Erc20ForAlpha`, `WstAlphaForAlpha`, `WstTaoForAlpha`, `WstAlphaForAlphaOther`) it floors the alpha delivered after the fee, together with `minAmountOut`. On `WstAlphaForGamma` it floors `vault.redeem` before the gamma mint. |
| `minTaoOut` | Unstake floor (native wei) on `AlphaForErc20`, `AlphaForWstTao`, and `AlphaForWstAlphaOther`; must be non-zero. Also the vault `minTaoOut` on redeem-to-TAO kinds and `wstTao.redeem` (including `WstTaoForGamma`). |
| `minStakeToUnstake` | Passed to `wstTao.redeem` on `WstTaoForErc20`, `WstTaoForWstAlpha`, `WstTaoForAlpha`, and `WstTaoForGamma`. Zero on every other kind. |
| `delegatorHotkey` | Caller's stake hotkey for `AlphaForErc20`, `AlphaForWstTao`, `AlphaForWstAlphaOther`, and `AlphaForGamma`. Every other kind passes zero. `Erc20ForAlpha`, `WstTaoForAlpha`, and `WstAlphaForAlphaOther` stake to the admin `delegatorHotkey` (`setDelegatorHotkey`), not this field. |
| `netuidOut` | Destination subnet. Zero on kinds 0–8, 10, 12, 13, and 16–19. |
| `vaultOut` | Destination vault. Zero on kinds 0–8, 12, 13, 15, and 16–19. On kind 10 it is `i_wstTao`. |
| `depositHotkey` | Gamma deposit hotkey on kinds 16–19. Must be non-zero there. Zero on every other kind. |

`SwapInstructions` has no nonce or relayer field. Gasless auth lives only on `swapFor`.

## `swapFor(user, instructions, signature)`

```solidity
function swapFor(
    address user,
    SwapInstructions calldata instructions,
    bytes calldata signature
) external payable returns (uint256 amountOut);
```

Relayer-submitted same-chain swap. The user signs; the relayer pays gas. This contract does **not** call `permit` — the relayer submits `permit(router)` on the input token first, then `swapFor`.

```mermaid
sequenceDiagram
  participant User
  participant Relayer
  participant Token
  participant Router as TaoAlphaSwapV2
  User->>User: sign ERC-2612 permit(router, amountIn)
  User->>User: EIP712 sign SwapFor(user, nonce, instructions)
  Relayer->>Token: permit(router, amountIn)
  Relayer->>Router: swapFor(user, instructions, signature)
  Router->>Router: verify sig, bump nonce, set _swapForUser
  Router->>Token: transferFrom(user, ...)
  Router->>User: ERC20 or wst to user / coldkey from user
  Router->>Router: clear _swapForUser
```

- EIP-712 domain: name `TaoAlphaSwapV2`, version `1`, `chainId`, `verifyingContract`. Public helpers: `domainSeparator()`, `SWAP_FOR_TYPEHASH`, `SWAP_INSTRUCTIONS_TYPEHASH`, and `hashInstructions(instructions)`.
- Typed data nests the full instructions so wallets can render every field: `SwapFor(address user,uint256 nonce,SwapInstructions instructions)` with `SwapInstructions(uint8 kind,address tokenIn,...,bytes32 depositHotkey)`. `hashInstructions` is the EIP-712 `hashStruct` of that nested type.
- `userNonce(user)` is the expected nonce; a successful call bumps it by one. `invalidateNonce()` lets the signer burn the current nonce without executing. `swap` does not advance `userNonce`. Prefer a tight `permit`/`approve` amount (not unlimited allowance).
- `deadline` must be at most `block.timestamp + MAX_SWAP_FOR_DEADLINE_DURATION` (`1 days`, same window as settler fill deadlines). Interactive `swap` is uncapped beyond the usual expiry check.
- Pulls and ERC-20/wst payouts use `user`, not the relayer. A zero `recipientColdkey` resolves `addressMapping(user)`.
- `msg.value` must be zero. `tokenIn` must not be native TAO. `AlphaForErc20`, `AlphaForWstAlpha`, `AlphaForWstTao`, `AlphaForWstAlphaOther`, and `AlphaForGamma` revert.
- Gasless starts are USDC.e and wst tokens that support `permit`. wTAO has no permit; native and alpha-in stay on interactive `swap`.
- `swap` is unchanged: it still pulls from `msg.sender` and pays `msg.sender`.

## Kinds

| Kind | Path |
| --- | --- |
| `Erc20ForErc20` | Same pairs as V1: native, wTAO, or another ERC-20, and only when one side is native or wTAO. Native → wTAO reverts. Fee on the output token or on native, except wTAO → native, which is a plain unwrap with no fee. |
| `AlphaForErc20` | Unstake the caller's alpha (`delegatorHotkey`), then wrap or swap. Fee on the output. |
| `Erc20ForAlpha` | Unwrap or swap to native, take `feeBps` from that native (claimable), `addStake` the net, `transferStake` all alpha. |
| `Erc20ForWstTao` | Unwrap or swap to native, then `wstTao.deposit`. Fee in whole minted units. |
| `WstTaoForErc20` | `transferFrom` token wei, `redeem` (`units = amountIn / 1e9`), then wrap or swap. |
| `Erc20ForWstAlpha` | Unwrap or swap to native, then `depositFromTao`. No `addStake`. |
| `WstAlphaForErc20` | `transferFrom`, then `redeemToTao`, then wrap or swap. No `removeStake`. |
| `AlphaForWstAlpha` | Same netuid only. Pull alpha onto `vault.hotkey()`, `deposit` in kind. No `depositFromTao`. |
| `WstAlphaForAlpha` | Same netuid only. `transferFrom`, take `feeBps` from wst shares (claimable), in-kind `redeem` of the net units to the router, `transferStake` all alpha. No `redeemToTao`. |
| `WstTaoForWstAlpha` | `wstTao.redeem`, then `depositFromTao` on `vaultOut`. Fee in whole destination units. |
| `WstAlphaForWstTao` | `redeemToTao`, then `wstTao.deposit`. Fee in whole wstTao units. |
| `WstAlphaForWstAlpha` | `redeemToTao` on the source, then `depositFromTao` on `vaultOut`. `netuidOut` must differ. Fee in whole destination units. |
| `AlphaForWstTao` | Unstake the caller's alpha, then `wstTao.deposit`. Fee in whole wstTao units. |
| `WstTaoForAlpha` | `wstTao.redeem`, fee from that native, `addStake` on `netuid`. The caller receives the full alpha. |
| `AlphaForWstAlphaOther` | Unstake the caller's alpha, then `depositFromTao` on `vaultOut`. `netuidOut` must differ. Fee in whole destination units. |
| `WstAlphaForAlphaOther` | `redeemToTao`, fee from that native, `addStake` on `netuidOut`. The caller receives the full alpha. |
| `Erc20ForGamma` | Unwrap or swap to native, leave `feeBps` as native TAO, `mintGamma` into the router’s pool-hotkey deposit then `transferGamma` into the user deposit (`0x814`). |
| `WstTaoForGamma` | `wstTao.redeem`, leave `feeBps` as native TAO, mint then transfer gamma as above. |
| `WstAlphaForGamma` | Take `feeBps` from wst shares (whole units), redeem the net, `mintGammaWithStake` then `transferGamma` into the deposit. |
| `AlphaForGamma` | Pull the full alpha onto the router, `moveStake` the fee onto `i_feeHotkey` (same netuid), mint-with-stake then transfer the net. `claimAlphaFees` later unstakes each fee position in full, reverting unless that unstake pays at least the caller's `minTaoOut`; `claimFee` sends the TAO. |

Kinds 9–19 are those routes. Kinds 7 and 8 still revert when `netuid` does not equal `vault.i_netuid()`. Kind 11 reverts when `netuidOut` equals `netuid`. Gamma kinds require `vaultOut == 0`, `netuidOut == 0`, `netuid != 0`, `depositHotkey != 0`, and `recipientColdkey != 0` (no mapped-coldkey fallthrough).

Gamma mint uses `i_poolHotkey = keccak256(abi.encode(address(this), "gamma-pool"))`, associated at deploy via Neuron `0x804` and verified with staking `getHotkeyOwner` (constructor reverts if Owner is missing or foreign). `AlphaForGamma` fees use a second hotkey, `i_feeHotkey = keccak256(abi.encode(address(this), "alpha-fee"))`, associated the same way and held only for those fees. `claimAlphaFees` emits `AlphaFeesUnstaked(netuid, alpha, taoOut)` for each exit. Mint credits that deposit, then `transferGamma` into the user’s `depositHotkey`; transferring the whole balance closes the pool deposit. Mints reject `recipientColdkey ==` the router’s mapped coldkey (avoids filling the 32-deposit-per-coldkey slot). Admin `sweepGammaDeposit` drains a stuck owned deposit into a treasury coldkey free balance.

`kind` values, in order: `0` Erc20ForErc20, `1` AlphaForErc20, `2` Erc20ForAlpha, `3` Erc20ForWstTao, `4` WstTaoForErc20, `5` Erc20ForWstAlpha, `6` WstAlphaForErc20, `7` AlphaForWstAlpha, `8` WstAlphaForAlpha, `9` WstTaoForWstAlpha, `10` WstAlphaForWstTao, `11` WstAlphaForWstAlpha, `12` AlphaForWstTao, `13` WstTaoForAlpha, `14` AlphaForWstAlphaOther, `15` WstAlphaForAlphaOther, `16` Erc20ForGamma, `17` WstTaoForGamma, `18` WstAlphaForGamma, `19` AlphaForGamma.

## Addresses

wstTao is `contracts.wstTao` in the intents registry and the router's `i_wstTao` immutable. Do not pass `vaultFor(0)`. The registry cannot store wstTao: a wstAlpha vault reverts when `netuid` is 0.

wstAlpha is `wstAlphaRegistry.vaultFor(netuid)` for `netuid > 0`. The `vault` argument must equal that address, and `taoRecoveryMode()` must be false.

## Approvals

- ERC-20 in (including wTAO): `approve` the router for `amountIn`. For gasless ERC-20/wst starts, the user signs `permit` with this router as spender; the relayer submits `permit` then `swapFor`.
- wst in: `approve` (or `permit`) the router so it can `transferFrom` the shares before `redeem`.
- `AlphaForErc20`, `AlphaForWstAlpha`, `AlphaForWstTao`, `AlphaForWstAlphaOther`, and `AlphaForGamma`: the caller approves the router on the staking precompile (`approve(router, netuid, amount)`) so it can `transferStakeFrom` the alpha. For `AlphaForWstAlpha` the stake lands on `vault.hotkey()`, and the router then approves the vault before in-kind `deposit`. These kinds are interactive `swap` only.

Native in is `msg.value`, not an approval.

## Amounts and fee

Vault units are RAO. Share balances are 18-decimal token wei: `tokenWei = units * 1e9`. wst `amountIn` must be a multiple of `1e9`. Gamma amounts are 1e9 base units per gamma.

One `feeBps` applies per swap. For ERC-20 / native / wst-out kinds it is carved from the final asset. For alpha-out kinds it is carved from the claimable asset before the alpha leg (native before `addStake`, wst shares before in-kind `redeem`) so `claimFee` can collect it; all alpha from the net leg is delivered. On gamma kinds: native TAO (`Erc20ForGamma`, `WstTaoForGamma`), alpha rao parked on `i_feeHotkey` (`AlphaForGamma`), or wst wei (`WstAlphaForGamma`).

On wst legs the fee is taken in whole vault units, so the shares you receive stay a multiple of `1e9` and can be swapped back in full. Sub-unit dust (if any) stays on the router and is not included in `Swapped.fee`. wTAO → native is a plain unwrap and takes no fee.

## Event

`Swapped(user, kind, vault, tokenIn, tokenOut, netuid, recipient, amountIn, amountOut, fee, otherNetuid)`, one per `swap`. `user`, `kind`, and `vault` are indexed. Fields the kind does not use are zero, whatever the caller passed. On kinds 9, 10, 11, and 14 the indexed `vault` is `vaultOut` (the destination); on 13 and 15 it is `vault` (the source). When that vault is wstAlpha, `netuid` is its subnet: destination `netuidOut` on kinds 9, 11, and 14, source `netuid` on kind 15. `otherNetuid` keeps the other subnet on kinds 11 and 14 (source) and 15 (destination).

| Field | Meaning |
| --- | --- |
| `vault` | Destination vault (`vaultOut`) on kinds 9, 10, 11, and 14. The `vault` argument on the other vault kinds. Zero on kinds 0–2. |
| `tokenIn` / `tokenOut` | ERC-20, wTAO, or the native sentinel. The vault on wst legs, zero on alpha legs. |
| `netuid` | Subnet of the indexed wstAlpha vault: destination `netuidOut` on `WstTaoForWstAlpha`, `WstAlphaForWstAlpha`, and `AlphaForWstAlphaOther`; source `netuid` on `WstAlphaForAlphaOther`. On the other kinds, the alpha subnet (`netuid`), or zero on `Erc20ForErc20`, `Erc20ForWstTao`, and `WstTaoForErc20`. |
| `otherNetuid` | The other subnet on `WstAlphaForWstAlpha` and `AlphaForWstAlphaOther` (source `netuid`) and on `WstAlphaForAlphaOther` (destination `netuidOut`). Zero when the route has one subnet. |
| `recipient` | Coldkey paid on alpha-out and gamma-out (resolved / explicit) and on native-out to Substrate. Zero means `user` was paid on EVM. |
| `amountIn` / `amountOut` | Same units as `swap`; `amountOut` is net (gamma base units on kinds 16–19). |
| `fee` | In the final asset, except `Erc20ForAlpha`, `WstTaoForAlpha`, `WstAlphaForAlphaOther`, `Erc20ForGamma`, and `WstTaoForGamma` (native wei), `AlphaForGamma` (alpha rao), and `WstAlphaForAlpha` / `WstAlphaForGamma` (wst token wei). Zero on wTAO → native. |

Quote with the vault's `preview*` functions and set the vault mins (`minUnitsOut`, `minAlphaOut`, `minTaoOut`, `minStakeToUnstake`) from that quote. Hops before the final asset do not enforce a price limit except those mins.

## Examples

`ROUTER` is TaoAlphaSwapV2. The tuple order is the struct order above. Unused fields are zero. `cast` abbreviations: native `0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE`.

ERC-20 → wTAO (`Erc20ForErc20`, kind `0`). `amountIn` is token wei; `minAmountOut` is net wTAO wei.

```shell
cast send $ROUTER "swap((uint8,address,address,uint256,uint256,uint32,address,bytes32,uint24,uint32,uint16,uint256,uint256,uint256,uint256,bytes32,uint32,address,bytes32))" \
  "(0,$TOKEN_IN,$WTAO,$AMOUNT_IN,$MIN_NET,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000,3000,$DEADLINE,$MAX_FEE_BPS,0,0,0,0,0x0000000000000000000000000000000000000000000000000000000000000000,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000)" \
  --rpc-url $RPC_URL
```

Alpha → ERC-20 (`AlphaForErc20`, kind `1`). `amountIn` is alpha RAO. `minTaoOut` is the unstake floor in wei. `delegatorHotkey` is the caller's hotkey.

```shell
cast send $ROUTER "swap((uint8,address,address,uint256,uint256,uint32,address,bytes32,uint24,uint32,uint16,uint256,uint256,uint256,uint256,bytes32,uint32,address,bytes32))" \
  "(1,0x0000000000000000000000000000000000000000,$TOKEN_OUT,$ALPHA_RAO,$MIN_NET,$NETUID,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000,3000,$DEADLINE,$MAX_FEE_BPS,0,0,$MIN_TAO_OUT,0,$DELEGATOR_HOTKEY,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000)" \
  --rpc-url $RPC_URL
```

ERC-20 → alpha (`Erc20ForAlpha`, kind `2`). Send native as `msg.value` when `tokenIn` is the native sentinel. Fee is taken from native before stake; `minAmountOut` is the alpha RAO delivered. `recipientColdkey` `0` maps the caller.

```shell
cast send $ROUTER "swap((uint8,address,address,uint256,uint256,uint32,address,bytes32,uint24,uint32,uint16,uint256,uint256,uint256,uint256,bytes32,uint32,address,bytes32))" \
  "(2,$NATIVE,0x0000000000000000000000000000000000000000,$AMOUNT_IN,$MIN_ALPHA,$NETUID,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000,0,$DEADLINE,$MAX_FEE_BPS,0,$MIN_ALPHA_OUT,0,0,0x0000000000000000000000000000000000000000000000000000000000000000,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000)" \
  --value $AMOUNT_IN --rpc-url $RPC_URL
```

Native → wstTao (`Erc20ForWstTao`, kind `3`). `vault` is `contracts.wstTao`, not `vaultFor(0)`. `minAmountOut` is net token wei.

```shell
cast send $ROUTER "swap((uint8,address,address,uint256,uint256,uint32,address,bytes32,uint24,uint32,uint16,uint256,uint256,uint256,uint256,bytes32,uint32,address,bytes32))" \
  "(3,$NATIVE,0x0000000000000000000000000000000000000000,$AMOUNT_IN,$MIN_NET,0,$WST_TAO,0x0000000000000000000000000000000000000000000000000000000000000000,0,$DEADLINE,$MAX_FEE_BPS,$MIN_UNITS,0,0,0,0x0000000000000000000000000000000000000000000000000000000000000000,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000)" \
  --value $AMOUNT_IN --rpc-url $RPC_URL
```

wstTao → native (`WstTaoForErc20`, kind `4`). Approve the router for `amountIn` token wei first. `recipientColdkey` `0` pays the caller on EVM.

```shell
cast send $ROUTER "swap((uint8,address,address,uint256,uint256,uint32,address,bytes32,uint24,uint32,uint16,uint256,uint256,uint256,uint256,bytes32,uint32,address,bytes32))" \
  "(4,0x0000000000000000000000000000000000000000,$NATIVE,$AMOUNT_IN,$MIN_NET,0,$WST_TAO,0x0000000000000000000000000000000000000000000000000000000000000000,0,$DEADLINE,$MAX_FEE_BPS,0,0,$MIN_TAO_OUT,$MIN_STAKE,0x0000000000000000000000000000000000000000000000000000000000000000,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000)" \
  --rpc-url $RPC_URL
```

Native → wstAlpha (`Erc20ForWstAlpha`, kind `5`). `vault` is `vaultFor(netuid)`.

```shell
cast send $ROUTER "swap((uint8,address,address,uint256,uint256,uint32,address,bytes32,uint24,uint32,uint16,uint256,uint256,uint256,uint256,bytes32,uint32,address,bytes32))" \
  "(5,$NATIVE,0x0000000000000000000000000000000000000000,$AMOUNT_IN,$MIN_NET,$NETUID,$VAULT,0x0000000000000000000000000000000000000000000000000000000000000000,0,$DEADLINE,$MAX_FEE_BPS,$MIN_UNITS,$MIN_ALPHA_OUT,0,0,0x0000000000000000000000000000000000000000000000000000000000000000,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000)" \
  --value $AMOUNT_IN --rpc-url $RPC_URL
```

wstAlpha → ERC-20 (`WstAlphaForErc20`, kind `6`).

```shell
cast send $ROUTER "swap((uint8,address,address,uint256,uint256,uint32,address,bytes32,uint24,uint32,uint16,uint256,uint256,uint256,uint256,bytes32,uint32,address,bytes32))" \
  "(6,0x0000000000000000000000000000000000000000,$TOKEN_OUT,$AMOUNT_IN,$MIN_NET,$NETUID,$VAULT,0x0000000000000000000000000000000000000000000000000000000000000000,3000,$DEADLINE,$MAX_FEE_BPS,0,0,$MIN_TAO_OUT,0,0x0000000000000000000000000000000000000000000000000000000000000000,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000)" \
  --rpc-url $RPC_URL
```

Alpha → wstAlpha, same netuid (`AlphaForWstAlpha`, kind `7`). `amountIn` is alpha RAO. Approve the router on the staking precompile for `netuid` first.

```shell
cast send $ROUTER "swap((uint8,address,address,uint256,uint256,uint32,address,bytes32,uint24,uint32,uint16,uint256,uint256,uint256,uint256,bytes32,uint32,address,bytes32))" \
  "(7,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000,$ALPHA_RAO,$MIN_NET,$NETUID,$VAULT,0x0000000000000000000000000000000000000000000000000000000000000000,0,$DEADLINE,$MAX_FEE_BPS,$MIN_UNITS,0,0,0,0x0000000000000000000000000000000000000000000000000000000000000000,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000)" \
  --rpc-url $RPC_URL
```

wstAlpha → alpha, same netuid (`WstAlphaForAlpha`, kind `8`). Fee is taken from wst shares before redeem; `minAmountOut` is the alpha RAO delivered.

```shell
cast send $ROUTER "swap((uint8,address,address,uint256,uint256,uint32,address,bytes32,uint24,uint32,uint16,uint256,uint256,uint256,uint256,bytes32,uint32,address,bytes32))" \
  "(8,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000,$AMOUNT_IN,$MIN_ALPHA,$NETUID,$VAULT,0x0000000000000000000000000000000000000000000000000000000000000000,0,$DEADLINE,$MAX_FEE_BPS,0,$MIN_ALPHA_OUT,0,0,0x0000000000000000000000000000000000000000000000000000000000000000,0,0x0000000000000000000000000000000000000000,0x0000000000000000000000000000000000000000000000000000000000000000)" \
  --rpc-url $RPC_URL
```

## Coexistence

V1 `TaoAlphaSwap` stays in place for alpha ↔ ERC-20 until cutover. V2 does not call V1. Solvers fill intents through the settler, not through this router.
