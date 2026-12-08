# Entry Point Map

> Tao Intents | 69 entry points | 16 permissionless | 22 role-gated | 31 admin-only

The scan lists 77 entry points across 12 files. The other 8 are `receive` / `fallback` hooks, inherited overrides, and the V1 `openFor`, which always reverts. Each `receive` accepts native only from `i_WETH`, the contract itself, or the in-flight vault (`_nativeFrom`). `TaoGammaMintHelper` reverts on both `receive` and `fallback`.

---

## Protocol Flow Paths

### Setup (Admin / Owner)

`constructor` → `setDestinationSettler()` → `setRouter()` → `RootSettler.setChainSettler()` → grant `SOLVER_ROLE` / `FUNDS_RECEIVED_CALLER` / `FEE_CLAIMER_ROLE`
`TaoGammaMintHelper` constructor → `setSettler(TaoFullSettlerV2)`  ◄── one-shot; settler must return this helper as `i_gammaHelper`

### User open (V2)

`[admin setup]` → `FullSettlerV2.open()` or `openFor()`  ◄── `destinationSettler` set, `inputToken` is USDC (or wst on `OftFullSettlerV2`)
  ├─→ `BRIDGER_ROLE: sendFundsToSettlementChain()` → `RootSettler.lzCompose()` or `fundsReceived()`
  ├─→ `SOLVER_ROLE: fill()` on the destination  ◄── `block.timestamp < fillDeadline`
  │     └─→ `TaoFullSettlerV2` GammaMint → `TaoGammaMintHelper.mintTaoAndTransfer()`  ◄── `setSettler` done
  └─→ `REFUNDER_ROLE: refund()`  ◄── `fillDeadline` passed, status `Deposited`

### User open (V1)

`[admin setup]` → `FullSettler.open()` → `fill()` / `sendFundsToSettlementChain()` / `refund()`

### Solver repayment

`[bridge credit above]` → `proposeRootBundle()` → liveness elapses → `claim()`
  ├─→ `createDisputeRootBundle()`  ◄── inside the challenge window
  └─→ `resolveDispute()` → `claim()`  ◄── `challengePeriodEndTimestamp == 0` after a non-original resolution

### Alpha / wst / gamma swap

`setRouter()` + `setDelegatorHotkey()` → `TaoAlphaSwap.swap*()` or `TaoAlphaSwapV2.swap()`
  ├─→ `TaoAlphaSwapV2.swapFor()`  ◄── user EIP-712 signature, current `userNonce`, deadline ≤ 1 day
  └─→ `AlphaForGamma` parks fee alpha → `FEE_CLAIMER_ROLE: claimAlphaFees()` → `claimFee(NATIVE)`

### Solver batch

`SolverExecutorFactory.deploy()` → `SolverExecutor.execute()` → settler `fill()`
  └─→ `WstFillCallBuilder.build*` builds the calldata; it does not move funds

---

## Permissionless

Sorted by value flow: tokens in, tokens out, no token movement.

### `FullSettler.open()`

Inherited by `LayerZeroFullSettler`, `SettlementChainFullSettler`, `TaoFullSettler`.

| Aspect | Detail |
|--------|--------|
| Visibility | external payable, nonReentrant, whenNotPaused |
| Caller | User (`inputOrderData.user` must be `msg.sender`) |
| Parameters | `order` (user-controlled) |
| Call chain | `→ _transferInputTokens() → Uniswap exactInputSingle or TaoFullSettler → SubtensorStakingLib.unstakeAndMeasureProceeds()` |
| State modified | `orderStatus`, `orderFee`, `orderNonce`, `balanceEscrowed`, `balanceInFees` |
| Value flow | User → settler (USDC net + fee, or stake unstaked and swapped to USDC) |
| Reentrancy guard | yes |

### `FullSettlerV2.open()`

Inherited by `OftFullSettlerV2`, `TaoFullSettlerV2`, and `SettlementChainFullSettlerV2` (via `OftFullSettlerV2`).

| Aspect | Detail |
|--------|--------|
| Visibility | external payable, nonReentrant, whenNotPaused |
| Caller | User (`inputOrderData.user` must be `msg.sender`) |
| Parameters | `order` (user-controlled) |
| Call chain | `→ _transferInputTokens() → _swapOnRouter() or TaoFullSettlerV2._redeemWstToUsdc() or SubtensorStakingLib.unstakeAndMeasureProceeds()` |
| State modified | `orderStatus`, `orderFee`, `orderNonce`, `balanceEscrowed` / `balanceSameChain`, `balanceInFees` / `pendingSameChainFees` |
| Value flow | User → settler |
| Reentrancy guard | yes |

### `FullSettlerV2.openFor()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant, whenNotPaused |
| Caller | Relayer; tokens pulled from `order.user` via `_openForUser` |
| Parameters | `order` (user-signed), `signature` (user-signed), `originFillerData` (must be empty) |
| Call chain | `→ _decodeGasless() → _verifyGaslessSignature() → _collectInputTokens()` |
| State modified | `userNonce`, `_openForUser` (transient), `orderStatus`, `orderFee`, escrow or same-chain buckets |
| Value flow | User → settler |
| Reentrancy guard | yes |

### `TaoAlphaSwap.swapErc20ForAlpha()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable, nonReentrant, whenNotPaused |
| Caller | User |
| Parameters | `tokenIn`, `amountIn`, `netuid`, `recipientColdkey`, `minAlphaOut`, `poolFee`, `deadline`, `maxFeeBps` (user-controlled) |
| Call chain | `→ _swapExactInput(min 0) → WTAO.withdraw() → SubtensorStakingLib.addStakeOnBehalf()` |
| State modified | none in storage; fee remains as token balance |
| Value flow | User → router → stake for recipient coldkey |
| Reentrancy guard | yes |

### `TaoAlphaSwap.swapErc20ForErc20()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable, nonReentrant, whenNotPaused |
| Caller | User |
| Parameters | token pair, `amountIn`, `minAmountOut`, `recipientColdkey`, `poolFee`, `deadline`, `maxProxyFeeBps` (user-controlled) |
| Call chain | `→ _swapExactInput() → transfer or SubtensorStakingLib.transferTaoToSubstrate()` |
| State modified | none in storage; `proxyFeeBps` taken from the output balance |
| Value flow | User → router → user or substrate coldkey |
| Reentrancy guard | yes |

### `TaoAlphaSwapV2.swap()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable, nonReentrant, whenNotPaused |
| Caller | User (payer = `msg.sender`) |
| Parameters | `SwapInstructions` (user-controlled) |
| Call chain | `→ _swap() → _route(kind) → SubtensorStakingLib / wst vault / Uniswap / GammaMintLib` |
| State modified | `_nativeFrom` around each vault call; fees stay as balance or as alpha on `i_feeHotkey` |
| Value flow | User → router → user, coldkey stake, vault shares, or gamma deposit |
| Reentrancy guard | yes |

### `TaoAlphaSwapV2.swapFor()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable (requires `msg.value == 0`), nonReentrant, whenNotPaused |
| Caller | Relayer; payer is the signer `user` |
| Parameters | `user`, `instructions` (user-signed), `signature` (user-signed) |
| Call chain | `→ _verifySwapForSignature() → _swap() → _route(kind)`; native-in and alpha-in kinds are rejected |
| State modified | `userNonce[user]` (+1), `_swapForUser` (set, then cleared) |
| Value flow | `user` → router → `user` or the signed recipient |
| Reentrancy guard | yes |

### `RootSettler.createDisputeRootBundle()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant, whenNotPaused |
| Caller | Anyone with `bondAmount` of the bond token |
| Parameters | `rootBundle` (user-controlled) |
| Call chain | `→ i_bondToken.safeTransferFrom()` |
| State modified | `disputeStatus`, `currentBondAmount`, `disputeRootBundle` |
| Value flow | Caller → RootSettler (bond) |
| Reentrancy guard | yes |

### `TaoAlphaSwap.swapAlphaForErc20()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant, whenNotPaused |
| Caller | User (must have approved `transferStakeFrom`) |
| Parameters | `netuid`, `delegatorHotkey_`, `alphaAmount`, `tokenOut`, `quotedTaoWei`, `minTokenOut`, `poolFee`, `deadline`, `maxFeeBps` (user-controlled) |
| Call chain | `→ SubtensorStakingLib.unstakeAndMeasureProceeds() → WTAO.deposit() → _swapExactInput()` |
| State modified | none in storage; fee remains as output-token or native balance |
| Value flow | User stake → router → user |
| Reentrancy guard | yes |

### `RootSettler.claim()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant, whenNotPaused |
| Caller | Anyone with a proof |
| Parameters | `amount`, `bundleId_`, `recipient`, `proof` (user-controlled) |
| Call chain | `→ MerkleProof.verify() → i_bondToken.safeTransfer(recipient)` |
| State modified | `claims`, `totalAvailablePayment` |
| Value flow | RootSettler → `recipient` |
| Reentrancy guard | yes |

### `SolverExecutor.sweep()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant |
| Caller | Anyone |
| Parameters | `token` (user-controlled) |
| Call chain | `→ IERC20.safeTransfer(owner)` |
| State modified | none |
| Value flow | Executor → immutable `owner` |
| Reentrancy guard | yes |

### `SolverExecutor.sweepNative()`

| Aspect | Detail |
|--------|--------|
| Visibility | external, nonReentrant |
| Caller | Anyone |
| Parameters | none |
| Call chain | `→ owner.call{value: balance}` |
| State modified | none |
| Value flow | Executor → `owner` (full native balance) |
| Reentrancy guard | yes |

### `BatchExecutor.executeBatch()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable |
| Caller | Anyone with the EOA's signature |
| Parameters | `calls` (user-signed), `expectedNonce` (user-signed), `deadline` (user-signed), `signature` |
| Call chain | `→ calls[i].target.call{value}` |
| State modified | ERC-7201 `nonces[address(this)]` on the delegated account |
| Value flow | Delegated EOA → the signed targets |
| Reentrancy guard | no |

### `SolverExecutorFactory.deploy()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Anyone |
| Parameters | `owner`, `salt` (user-controlled) |
| Call chain | `→ CREATE2 SolverExecutor` |
| State modified | none (new contract) |
| Value flow | None |
| Reentrancy guard | no |

### `TaoAlphaSwapV2.invalidateNonce()`

| Aspect | Detail |
|--------|--------|
| Visibility | external |
| Caller | Any user, for their own nonce |
| Parameters | none |
| Call chain | none |
| State modified | `userNonce[msg.sender]` (+1) |
| Value flow | None |
| Reentrancy guard | no |

### `SolverExecutor.receive()`

| Aspect | Detail |
|--------|--------|
| Visibility | external payable |
| Caller | Anyone |
| Parameters | none |
| Call chain | none |
| State modified | none |
| Value flow | Caller → executor (native) |
| Reentrancy guard | no |

---

## Role-Gated

More than 30 entry points overall, so role-gated functions are listed in tables. The last column says whether the function has `whenNotPaused`.

### `SOLVER_ROLE`

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| FullSettler | `fill()` | `orderId`, `originData` (solver-provided), `fillerData` (solver-provided) | `fillRecords` | yes |
| FullSettlerV2 | `fill()` | same, plus `FillData.payTo` inside `fillerData` | `fillRecords`; OFT same-chain also moves the fee and escrow buckets | yes |

`TaoFullSettler` and `TaoFullSettlerV2` do not add a fill entry point. They override `_executeFill`: AlphaStake, TransferTao, GammaMint and vault OFT delivery.

### Settler (`TaoGammaMintHelper.settler`)

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| TaoGammaMintHelper | `mintTaoAndTransfer()` | `netuid`, `amountRao`, `minOut`, `depositHotkey`, `recipientColdkey` (from the solver's fill order); `msg.value == amountRao * 1e9` | none locally; Subtensor gamma deposits | no (nonReentrant) |

### `BRIDGER_ROLE`

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| FullSettler | `sendFundsToSettlementChain()` | `bundleId_`, `paymentAmount`, `feeAmount` (bridger-provided) | `balanceEscrowed`, `balanceInFees`, after the bridge call | yes |
| FullSettlerV2 | `sendFundsToSettlementChain()` | same | the same ledgers, before the bridge call | yes |

### `REFUNDER_ROLE`

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| FullSettler | `refund()` | `orderData` (refunder-provided) | `orderStatus`, `orderFee`, `balanceEscrowed`, `balanceInFees` | no |
| FullSettlerV2 | `refund()` | same | the V1 set, or `balanceSameChain` / `pendingSameChainFees` | no |

### Endpoint (`i_layerZeroEndpoint` + `i_trustedComposeOApp`)

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| RootSettler | `lzCompose()` | compose message (bridge-provided) | `accountedTransfers`, `totalAvailablePayment`, `totalAvailableFees` | no |

### Proposer, or admin when the proposer is blacklisted

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| RootSettler | `withdrawFunds()` | `recipient` | `currentBondAmount` | no |

### `FUNDS_RECEIVED_CALLER`

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| RootSettler | `fundsReceived()` | amounts and bundle id (caller-provided) | `accountedTransfers`, payment and fee buckets | no |

### `PROPOSER_ROLE`

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| RootSettler | `proposeRootBundle()` | block ranges, `repaymentRoot`, `slowRelayRoot` (proposer-provided) | `bundleId`, `rootBundleProposals`, `currentBondAmount` | yes |

### `DISPUTE_RESOLVER_ROLE`

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| RootSettler | `resolveDispute()` | `correctBundle` (resolver-provided) | `disputeStatus` or the stored bundle; `treasuryAmount` on `BOTH_WRONG`; `disputeRootBundle` cleared | no |

### `FEE_CLAIMER_ROLE`

| Contract | Function | Parameters | State Modified | Pause |
|----------|----------|------------|----------------|-------|
| RootSettler | `withdrawFees()` | `recipient`, `amount` | `totalAvailableFees` | no |
| TaoAlphaSwap | `claimFee()` | `tokens`, `amounts`, `receiver` | none | no |
| TaoAlphaSwapV2 | `claimFee()` | same | none | no |
| TaoAlphaSwapV2 | `claimAlphaFees()` | `netuids`, `minTaoOut` | none locally; removes all `i_feeHotkey` stake per netuid | no (nonReentrant) |

### `PAUSER_ROLE`

| Contract | Function | State Modified | Pause |
|----------|----------|----------------|-------|
| FullSettler, FullSettlerV2, RootSettler, TaoAlphaSwap, TaoAlphaSwapV2 | `pause()` | paused flag | n/a |

### Owner (`SolverExecutor`)

| Contract | Function | Parameters | State Modified | Guard |
|----------|----------|------------|----------------|-------|
| SolverExecutor | `execute()` | `calls` (owner-provided) | none in this contract | `onlyOwner`, nonReentrant |

`RootSettlerV2` inherits every RootSettler entry point and adds none.

---

## Admin-Only

All `DEFAULT_ADMIN_ROLE`, except `TaoGammaMintHelper`, which uses `Ownable2Step` `onlyOwner`. None of these are timelocked. `unpause` is the only resume path.

| Contract | Function | Parameters | State Modified |
|----------|----------|------------|----------------|
| FullSettler, FullSettlerV2 | `unpause()` | none | paused flag |
| FullSettler, FullSettlerV2 | `setDestinationSettler()` | `chainId`, `destinationSettler_` | `chainToDestinationSettler` |
| FullSettler, FullSettlerV2 | `setProtocolFeeBps()` | `newProtocolFeeBps` (≤ 10_000) | `protocolFeeBps` |
| FullSettler, FullSettlerV2 | `setRouter()` | `newRouter` (no zero check) | `router` |
| LayerZeroFullSettler, FullSettlerV2 | `setLzComposeGasLimit()` | `newLzComposeGasLimit` (≠ 0) | `lzComposeGasLimit` |
| FullSettlerV2 | `withdrawSameChainFees()` | `token`, `to`, `amount` | `balanceSameChainFees` |
| RootSettler | `unpause()` | none | paused flag |
| RootSettler | `withdraw()` | `recipient` | `treasuryAmount` |
| RootSettler | `setLiveness()` | `newLiveness` | `liveness` |
| RootSettler | `setBond()` | `newBondAmount` | `bondAmount` |
| RootSettler | `setSupportedChains()` | `newSupportedChains` | `supportedChains` |
| RootSettler | `setChainSettler()` | `chainId`, `settler` | `chainSettlers` |
| RootSettler | `accountOrphanFunds()` | transfer key, amounts, `actualReceived` (≤ `unaccountedBalance()`) | payment and fee buckets, `accountedTransfers` |
| TaoAlphaSwap, TaoAlphaSwapV2 | `unpause()` | none | paused flag |
| TaoAlphaSwap, TaoAlphaSwapV2 | `setRouter()` | `newRouter` (no zero check) | `router` |
| TaoAlphaSwap, TaoAlphaSwapV2 | `setFeeBps()` | `newFeeBps` (< 10_000) | `feeBps` |
| TaoAlphaSwap | `setProxyFeeBps()` | `newProxyFeeBps` (< 10_000) | `proxyFeeBps` |
| TaoAlphaSwap, TaoAlphaSwapV2 | `setDelegatorHotkey()` | hotkey | `delegatorHotkey` |
| TaoAlphaSwapV2 | `sweepGammaDeposit()` | `hotkey`, `netuid`, `toColdkey` | none locally; drains a contract-owned gamma deposit |
| TaoGammaMintHelper | `setSettler()` | `settler_` | `settler` (one-shot) |
| TaoGammaMintHelper | `recoverNative()` | `to` | none; native balance out |
| TaoGammaMintHelper | `sweepGammaDeposit()` | `hotkey`, `netuid`, `toColdkey` | none locally; drains a contract-owned gamma deposit |
