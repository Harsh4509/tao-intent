# Invariant Map

> Tao Intents | 38 guards | 26 inferred | 8 not enforced on-chain

---

## 1. Enforced Guards (Reference)

Per-call preconditions. Heading IDs below (`G-N`) are anchor targets from x-ray.md attack surfaces.

#### G-1
`require(newProtocolFeeBps <= 10_000, FullSettler__InvalidConfig())` · `FullSettler.sol:367` · Caps the stored protocol fee so a later open cannot be charged above 100% of input.

#### G-2
`require(newProtocolFeeBps <= 10_000, FullSettler__InvalidConfig())` · `FullSettlerV2.sol:445` · Same cap on the V2 copy of the fee storage.

#### G-3
`require(newFeeBps < 10_000, TaoAlphaSwap__InvalidConfig())` · `TaoAlphaSwap.sol:300` · Keeps an alpha-route fee from consuming the entire final amount.

#### G-4
`require(newProxyFeeBps < 10_000, TaoAlphaSwap__InvalidConfig())` · `TaoAlphaSwap.sol:309` · Same bound for the V1 ERC-20 proxy fee, which is a separate storage variable.

#### G-5
`require(newFeeBps < 10_000, TaoAlphaSwapV2__InvalidConfig())` · `TaoAlphaSwapV2.sol:394` · Caps the single V2 fee taken from the final asset, from wst units, or from alpha on `AlphaForGamma`.

#### G-6
`require(newBondAmount >= MIN_BOND_AMOUNT && newBondAmount < MAX_BOND_AMOUNT, RootSettler__InvalidValue())` · `RootSettler.sol:470` · Keeps the dispute bond inside the hardcoded USDC band.

#### G-7
`require(newLiveness > MIN_LIVENESS && newLiveness <= MAX_LIVENESS, RootSettler__InvalidValue())` · `RootSettler.sol:458` · Keeps the challenge window between 10 minutes and 1 day.

#### G-8
`require(newLzComposeGasLimit != 0, FullSettler__InvalidConfig())` · `LayerZeroFullSettler.sol:69` · Stops an admin from setting a compose gas limit that cannot pay for `lzCompose`.

#### G-9
`require(newLzComposeGasLimit != 0, FullSettler__InvalidConfig())` · `FullSettlerV2.sol:466` · Same non-zero compose-gas check on V2.

#### G-10
`require(balanceEscrowed >= paymentAmount, FullSettler__InsufficientEscrowedBalance())` · `FullSettler.sol:247` · Stops a bridge from drawing more escrow than the V1 ledger has recorded.

#### G-11
`require(balanceInFees >= feeAmount, FullSettler__InvalidAmount())` · `FullSettler.sol:248` · Stops a bridge from drawing more fee balance than V1 has recorded.

#### G-12
`require(balanceEscrowed >= paymentAmount, FullSettler__InsufficientEscrowedBalance())` · `FullSettlerV2.sol:315` · Same escrow check on V2, applied before the bridge call.

#### G-13
`require(balanceInFees >= feeAmount, FullSettler__InvalidAmount())` · `FullSettlerV2.sol:316` · Same fee-bucket check on V2, applied before the bridge call.

#### G-14
`require(orderStatus[orderId] == OrderStatus.Deposited, FullSettler__InvalidOrderStatus())` · `FullSettler.sol:326` · Refunds only an order that open marked deposited.

#### G-15
`require(orderStatus[orderId] == OrderStatus.Deposited, FullSettler__InvalidOrderStatus())` · `FullSettlerV2.sol:397` · Same deposited-only refund check on V2.

#### G-16
`require(fillRecords[orderId] == bytes32(0), FullSettler__FillAlreadyExecuted())` · `FullSettlerV2.sol:399` · V2 refund also refuses an order this contract has already filled.

#### G-17
`require(fillRecords[orderId] == bytes32(0), FullSettler__FillAlreadyExecuted())` · `FullSettler.sol:289` · A destination fill may be recorded only once.

#### G-18
`require(fillRecords[orderId] == bytes32(0), FullSettler__FillAlreadyExecuted())` · `FullSettlerV2.sol:357` · Same one-shot fill record on V2.

#### G-19
`require(orderStatus[orderId] == OrderStatus.None, FullSettler__InvalidOrderId())` · `FullSettlerV2.sol:248` (and `:222` for `openFor`) · V2 open refuses to overwrite an existing order id.

#### G-20
`require(order.nonce == userNonce[order.user], FullSettlerV2__InvalidNonce())` · `FullSettlerV2.sol:670` · A gasless open must present the user's next stored nonce.

#### G-21
`require(!claims[bundleId_][recipient], RootSettler__AlreadyClaimed())` · `RootSettler.sol:278` · One claim per recipient per bundle.

#### G-22
`require(totalAvailablePayment >= amount, RootSettler__InsufficientBundleFunds())` · `RootSettler.sol:298` · A claim cannot draw more than the payment bucket.

#### G-23
`require(currentTime <= rootBundleProposals[bundleId].challengePeriodEndTimestamp, RootSettler__ChallengePeriodEnded())` · `RootSettler.sol:319` · A dispute can be opened only inside the stored challenge window.

#### G-24
`require(rootBundleProposals[bundleId].disputeStatus == Dispute.NOT_DISPUTED, RootSettler__AlreadyDisputed())` · `RootSettler.sol:325` · A bundle can enter dispute only from the not-disputed status.

#### G-25
`require(shortfall <= expectedFeeAmount, RootSettler__InvalidValue())` · `RootSettler.sol:644` · Bridge slippage may consume the fee portion of a message, not the payment portion.

#### G-26
`require(chainSettler != address(0) && composeFrom == chainSettler, RootSettler__InvalidLzComposeFrom())` · `RootSettler.sol:602` · Compose credit is accepted only from the settler stored for that origin chain.

#### G-27
`require(amount != 0 && amount <= balanceSameChainFees[token], FullSettler__InvalidAmount())` · `FullSettlerV2.sol:477` · Same-chain fee withdrawal cannot exceed the filled-fee bucket.

#### G-28
`require(orderStatus[orderId] == OrderStatus.Deposited, FullSettler__InvalidOrderStatus())` · `OftFullSettlerV2.sol:88` · A same-chain wst settlement pays out only a deposited order.

#### G-29
`require(uint256(orderFillDeadline) <= block.timestamp + MAX_FILL_DEADLINE_DURATION, FullSettler__FillDeadlineTooFar())` · `FullSettler.sol:596` · An open cannot set a fill deadline more than one day out.

#### G-30
`require(protocolFeeBps <= maxFeeBps, FullSettler__ProtocolFeeExceedsMax())` · `FullSettler.sol:612` · Open rejects a stored fee above the fee cap the user put in the order.

#### G-31
`require(settler == address(0), TaoGammaMintHelper__SettlerAlreadySet())` · `TaoGammaMintHelper.sol:50` · Makes the helper's single authorized caller a write-once value, so the owner cannot repoint minting.

#### G-32
`require(msg.sender == settler, TaoGammaMintHelper__OnlySettler())` · `TaoGammaMintHelper.sol:66` · Only the bound settler can spend the helper's pool-hotkey deposit to mint gamma.

#### G-33
`if (debited == 0 || debited > requested || requested - debited > EXISTENTIAL_DEPOSIT_WEI) revert GammaMintLib__DebitMismatch()` · `GammaMintLib.sol:83` · Ties the precompile's native debit to the requested rao, allowing only the existential-deposit under-debit.

#### G-34
`if (burned == 0 || burned + 1 < uint256(alphaAmount) || burned > uint256(alphaAmount) + 1) revert GammaMintLib__DebitMismatch()` · `GammaMintLib.sol:104` · Ties the stake burned by `mintGammaWithStake` to the requested alpha within ±1 of share-pool rounding.

#### G-35
`if (credited == 0) revert GammaMintLib__InvalidAmount()` · `GammaMintLib.sol:133` · A mint must raise the pool-hotkey deposit; the void precompile mint returns no amount to check.

#### G-36
`if (delta != uint256(credited)) revert GammaMintLib__TransferMismatch()` · `GammaMintLib.sol:163` · The recipient deposit must grow by exactly the gamma credited to the pool deposit.

#### G-37
`require(uint256(instructions.deadline) <= block.timestamp + MAX_SWAP_FOR_DEADLINE_DURATION, TaoAlphaSwapV2__DeadlineTooFar())` · `TaoAlphaSwapV2.sol:270` · Caps how long a relayed `swapFor` signature stays usable.

#### G-38
`require(ECDSA.recover(digest, signature) == user, TaoAlphaSwapV2__InvalidSignature())` · `TaoAlphaSwapV2.sol:323` · Only the signer's own EIP-712 authorization lets a relayer spend that user's tokens.

---

## 2. Inferred Invariants (Single-Contract)

Inferred invariants are derived from structural analysis of the source code. Each block below cites one of five extraction methods in its `Derivation` field:

- **Δ-pair (delta-pair) analysis**: two storage variables change by equal-and-opposite amounts in the same function body.
- **Guard lift**: a guard on a storage variable, checked against every write site of that variable.
- **State-machine edge**: `require(state == A); state = B` with no reverse path.
- **Temporal predicate**: a check tied to `block.timestamp` or a stored deadline.
- **NatSpec-stated global property**: a developer-asserted property, confirmed or contradicted by the scans.

---

#### I-1

`Bound` · On-chain: **Yes**

> `protocolFeeBps` is in `[0, 10_000]` on both settler copies.

**Derivation** — guard-lift: `require(newProtocolFeeBps <= 10_000)` at `FullSettler.sol:367` and `FullSettlerV2.sol:445`. Write sites are those two setters; both copies initialize the variable to 0.

**If violated** — an open could record a fee larger than the input it collected.

---

#### I-2

`Bound` · On-chain: **Yes**

> Alpha router `feeBps` is in `[0, 10_000)`, and V1 `proxyFeeBps` is in `[0, 10_000)`.

**Derivation** — guard-lift: `TaoAlphaSwap.sol:300` (write `:301`), `TaoAlphaSwap.sol:309` (write `:310`), `TaoAlphaSwapV2.sol:394` (write `:395`). Each variable has that single writer and defaults to 0.

**If violated** — `_takeFee` / `_feeAmount` can zero the delivered amount.

---

#### I-3

`Bound` · On-chain: **Yes**

> `bondAmount` stays in `[650e6, 10_000e6)`.

**Derivation** — guard-lift: `RootSettler.sol:470` (write `:472`). Declaration writes `1000e6` (`RootSettler.sol:75`), inside the band. No other write.

**If violated** — propose and dispute pull a bond outside the band the constants name.

---

#### I-4

`Bound` · On-chain: **Yes**

> `liveness` stays in `(10 minutes, 1 days]`.

**Derivation** — guard-lift: `RootSettler.sol:458` (write `:459`). Declaration writes `7200` (`RootSettler.sol:85`). No other write.

**If violated** — new bundles would use a challenge window outside that band. The stored end timestamp of an already proposed bundle is not rewritten.

---

#### I-5

`Conservation` · On-chain: **Yes**

> On V2, a cross-chain open adds the net input to `balanceEscrowed` and the fee to `balanceInFees`; `sendFundsToSettlementChain` subtracts the same pair; `refund` subtracts the same pair and pays `inputAmount + fee`.

**Derivation** — Δ-pair: `FullSettlerV2.sol:506-507` (`Δ(balanceInFees) = +fee`, `Δ(balanceEscrowed) = +net` when destination ≠ this chain) ↔ `FullSettlerV2.sol:318-319` and `FullSettlerV2.sol:408-409`.

**If violated** — the bridge or the refund can move a different USDC amount than the ledger.

---

#### I-6

`Conservation` · On-chain: **No**

> V1 escrow and fee ledgers are decremented before any external bridge call can observe them.

**Derivation** — Δ-pair is ordered after the external call: `FullSettler.sol:252` calls `_bridgeFundsToSettlementChain`, then `FullSettler.sol:255-256` applies `Δ(balanceEscrowed) = -payment` and `Δ(balanceInFees) = -fee`. `sendFundsToSettlementChain` (`FullSettler.sol:240`) has no `nonReentrant`. V2 decrements first at `FullSettlerV2.sol:318-320` and is `nonReentrant`.

**If violated** — a callback from the bridge sees the pre-decrement ledgers. Worth tracing every reentering path from `stargate.send` and the native refund to `msg.sender` (`LayerZeroFullSettler.sol:119`).

---

#### I-7

`StateMachine` · On-chain: **Yes**

> `fillRecords[orderId]` moves from `bytes32(0)` to a solver/timestamp hash and is not written again.

**Derivation** — edge: `bytes32(0)@FullSettler.sol:289 → hash@FullSettler.sol:290`, and the same edge at `FullSettlerV2.sol:357-358`. No function clears `fillRecords`.

**If violated** — the same order id can be filled twice on that contract.

---

#### I-8

`StateMachine` · On-chain: **No**

> `orderStatus` is `None` until open, then only `Deposited → Refunded`.

**Derivation** — edge: `None@FullSettlerV2.sol:248 → Deposited@FullSettlerV2.sol:250` (and `:222 → :224` for `openFor`), then `Deposited@FullSettlerV2.sol:397 → Refunded@FullSettlerV2.sol:401`. V1 open writes `Deposited` at `FullSettler.sol:194` with no read of the previous status. Refund on both copies requires `Deposited`.

**If violated** — a V1 order id that collided would overwrite `Deposited` without the V2 `None` check. The id includes `orderNonce`, which open increments.

---

#### I-9

`Conservation` · On-chain: **No**

> Proposer bond and disputer bond are separate balances.

**Derivation** — Δ-pair that merges them: `proposeRootBundle` sets `currentBondAmount = bondAmount` (`RootSettler.sol:244`); `createDisputeRootBundle` does `currentBondAmount += bondAmount` (`RootSettler.sol:334`). `withdrawFunds` pays the whole `currentBondAmount` (`RootSettler.sol:436-447`). `BOTH_WRONG` adds that same sum to `treasuryAmount` (`RootSettler.sol:382-383`). No second variable exists.

**If violated** — the two bonds cannot be returned to different addresses by this ledger. `ORIGINAL_WINS` and `DISPUTE_WINS` do not move tokens inside `resolveDispute`.

---

#### I-10

`StateMachine` · On-chain: **No**

> `slowRelayRoot` on the accepted bundle matches `correctBundle.slowRelayRoot`.

**Derivation** — NatSpec: `RootSettler.sol:365` — "TODO(V2): when slowRelayRoot is used on-chain, also validate that correctBundle.slowRelayRoot matches the selected bundle's slowRelayRoot". `resolveDispute` compares `repaymentRoot` only. `BOTH_WRONG` copies `correctBundle.slowRelayRoot` (`RootSettler.sol:389`).

**If violated** — a repayment-root match can leave a different `slowRelayRoot` than the bundle the resolver passed. Claims read `repaymentRoot` only (`RootSettler.sol:295`).

---

#### I-11

`Ratio` · On-chain: **No**

> Every Uniswap hop inside an alpha route enforces the user's final minimum.

**Derivation** — NatSpec: `TaoAlphaSwap.sol:22` — "paths that include an alpha leg do not enforce minimums on intermediate" and `TaoAlphaSwapV2.sol:37` — "Slippage on hops before the final asset is not enforced, except the vault mins passed in." Confirmed by `_swapExactInput(..., 0, ...)` at `TaoAlphaSwap.sol:217`, `TaoAlphaSwap.sol:386`, and `TaoAlphaSwapV2.sol:1129`.

**If violated** — the intermediate wTAO amount is whatever the pool returns, and only the final asset is checked.

---

#### I-12

`Conservation` · On-chain: **No**

> Fee-claimer transfers on the alpha routers are bounded by a fee ledger.

**Derivation** — negative conservation: `TaoAlphaSwap.claimFee` (`TaoAlphaSwap.sol:323`) and `TaoAlphaSwapV2.claimFee` (`TaoAlphaSwapV2.sol:408`) transfer `amounts[i]` of `tokens[i]` with no storage Δ. Settler fees use `balanceInFees` / `balanceSameChainFees`; the routers keep fees as residual balance.

**If violated** — the claimer moves whatever balance the call names. `swap` is `nonReentrant`; `claimFee` is not.

---

#### I-13

`Ratio` · On-chain: **Yes**

> A vault OFT fill sends `amountSent = (outputAmount / rate) * rate`, with `rate = 10 ** (decimals - sharedDecimals)`, and returns `outputAmount - amountSent` to the solver.

**Derivation** — `TaoFullSettlerV2.sol:260-277`. `amountSent != 0` is required (`:262`) and is also `minAmountLD` (`:268`). The `outputAmount` snapshot is the order field, read before the send.

**If violated** — the OFT `minAmountLD` and the dust transfer name different amounts than this rounding.

---

#### I-14

`Temporal` · On-chain: **Yes**

> A fill deadline is in the future and at most one day ahead at open, and fill requires `block.timestamp < fillDeadline`.

**Derivation** — temporal: `FullSettler.sol:595-598` and `FullSettler.sol:281`. V2 repeats the open window at `FullSettlerV2.sol:809-812` and the fill check at `FullSettlerV2.sol:352`.

**If violated** — an order can be filled after the deadline the user signed, or opened with a deadline past the one-day cap.

---

#### I-15

`StateMachine` · On-chain: **Yes**

> A bundle's `disputeStatus` moves `NOT_DISPUTED → IN_DISPUTE → {DISPUTE_LOST, DISPUTE_WON, BOTH_WRONG}` with no edge back to `NOT_DISPUTED`.

**Derivation** — edge: `NOT_DISPUTED@RootSettler.sol:325 → IN_DISPUTE@RootSettler.sol:331`, then one terminal value at `RootSettler.sol:371`, `:379`, or `:392`. `NOT_DISPUTED` is written only for a new `bundleId` inside `proposeRootBundle`.

**If violated** — the same bundle can be disputed twice or left disputable after resolution.

---

#### I-16

`Conservation` · On-chain: **Yes**

> On an OFT same-chain fill, `balanceSameChain[token]` falls by `order.inputAmount` (the net) and the fee moves from `pendingSameChainFees` to `balanceSameChainFees`.

**Derivation** — Δ-pair: `OftFullSettlerV2.sol:90-92`. The matching credit is `FullSettlerV2.sol:503-504` when `destinationChainId == block.chainid`. Base `_settleSameChain` is empty (`FullSettlerV2.sol:721`); base `_validateSameChain` rejects that open (`FullSettlerV2.sol:648`).

**If violated** — the same-chain payout and the fee bucket name different amounts than the open credit.

---

#### I-17

`StateMachine` · On-chain: **Yes**

> `TaoGammaMintHelper.settler` is written once, from `address(0)` to a settler whose `i_gammaHelper()` is this helper.

**Derivation** — edge: `address(0)@TaoGammaMintHelper.sol:50 → settler_@TaoGammaMintHelper.sol:54`. That is the only write of `settler`; `:51-53` checks the back-pointer.

**If violated** — the owner could redirect the helper's pool-hotkey deposit to a different minting caller.

---

#### I-18

`StateMachine` · On-chain: **Yes**

> `TaoAlphaSwapV2.userNonce[user]` only increases, by exactly 1 per write.

**Derivation** — edge: `nonce@TaoAlphaSwapV2.sol:275 → nonce + 1@TaoAlphaSwapV2.sol:277` (after signature check `:323`) and `++userNonce[msg.sender]@TaoAlphaSwapV2.sol:286`. No other write.

**If violated** — a `swapFor` signature could be replayed or an invalidated one revived.

---

#### I-19

`Temporal` · On-chain: **Yes**

> A relayed `swapFor` executes only when `block.timestamp <= deadline <= block.timestamp + 1 days`.

**Derivation** — temporal: `TaoAlphaSwapV2.sol:270-271` (upper cap, `swapFor` only) and `TaoAlphaSwapV2.sol:294` (`block.timestamp <= instructions.deadline` in `_swap`).

**If violated** — a signature could stay spendable for longer than one day after the relayer sees it.

---

#### I-20

`Conservation` · On-chain: **No**

> Alpha held on `i_feeHotkey` for this contract's coldkey equals the sum of parked `AlphaForGamma` fees not yet claimed.

**Derivation** — negative conservation: `_alphaForGamma` moves `feeAlpha` to `i_feeHotkey` via `moveStake` (`TaoAlphaSwapV2.sol:1047-1058`) with no storage Δ. `claimAlphaFees` reads `getStake(i_feeHotkey, coldkey, netuid)` and removes the whole position (`TaoAlphaSwapV2.sol:441-448`). There is no parked-fee ledger.

**If violated** — `claimAlphaFees` unstakes any alpha on that hotkey, fee or not; proceeds land in the same native balance `claimFee` draws from.

---

#### I-21

`StateMachine` · On-chain: **Yes**

> `_swapForUser` is non-zero only inside a `swapFor` call, so `_payer()` is `msg.sender` everywhere else.

**Derivation** — edge: `address(0) → user@TaoAlphaSwapV2.sol:279 → address(0)@TaoAlphaSwapV2.sol:281`, bracketing `_swap`. `swapFor` and `swap` are both `nonReentrant`. No other write.

**If violated** — a later `swap` would pull tokens from, and deliver to, the previous signer.

---

#### I-22

`StateMachine` · On-chain: **Yes**

> `_nativeFrom` is the in-flight vault only between the two writes that bracket each vault call, and `address(0)` otherwise.

**Derivation** — edge: `_nativeFrom = vault` / `= address(0)` pairs at `TaoFullSettlerV2.sol:299/306` and `TaoAlphaSwapV2.sol:651/653` (and every pair to `:994/996`). The `receive` allowlists read it (`TaoFullSettlerV2.sol:108-110`, `TaoAlphaSwapV2.sol:242-244`).

**If violated** — a vault (or any address left in the slot) could push native into the contract outside a redeem.

---

## 3. Inferred Invariants (Cross-Contract)

Trust assumptions that span contract boundaries. Each block cites both caller-side and callee-side code.

---

#### X-1

On-chain: **Yes**

> A credited message adds the full `expectedPaymentAmount` to `totalAvailablePayment`. Any shortfall versus `expectedPaymentAmount + expectedFeeAmount` comes from the fee credit, and only when the shortfall is at most the expected fee.

**Caller side** — `LayerZeroFullSettler.sol:98` and `FullSettlerV2.sol:1068` — `minAmountLD` is `paymentAmount` while the amount sent is `paymentAmount + feeAmount`.

**Callee side** — `RootSettler.sol:619-648` — `paymentCredit` stays `expectedPaymentAmount`; `G-25` reverts otherwise. The same function serves `lzCompose`, `fundsReceived`, and `accountOrphanFunds`.

**If violated** — solver claims can be credited for USDC the message did not deliver.

---

#### X-2

On-chain: **No**

> An origin refund implies the order was not filled on the destination.

**Caller side** — `FullSettler.sol:320-343` — refund reads `orderStatus` and `orderFee` on this contract and transfers `inputAmount + fee`. It does not read `fillRecords`.

**Callee side** — `FullSettler.sol:289-290` and `FullSettlerV2.sol:357-358` — the fill record is written on the destination settler, a different deployment. V2's local check (`FullSettlerV2.sol:399`) sees a same-chain fill only.

**If violated** — the origin ledger can refund a deposited order whose destination `fillRecords` entry is set. The refunder is trusted to check that off-chain.

---

#### X-3

On-chain: **Yes**

> `lzCompose` credits a message only when `composeFrom` equals `chainSettlers[fromChain]`.

**Caller side** — `LayerZeroFullSettler.sol:109` and `FullSettlerV2._bridgeFundsToSettlementChain:1050` — `stargate.send` is called by the settler, so the compose sender is that settler.

**Callee side** — `RootSettler.sol:179-180` and `RootSettler.sol:602` — endpoint, trusted OApp, and `chainSettlers` must all match. `chainSettlers` is written only by `setChainSettler` (`RootSettler.sol:520`).

**If violated** — a compose from an unregistered or repointed settler is credited.

---

#### X-4

On-chain: **Yes**

> Settlement-chain `fundsReceived` is called by the settler in the same transaction as the USDC transfer, for the same `paymentAmount` and `feeAmount`.

**Caller side** — `SettlementChainFullSettler._bridgeFundsToSettlementChain:42` and `SettlementChainFullSettlerV2._bridgeFundsToSettlementChain:56` — transfer, then `RootSettler.fundsReceived` with the same amounts.

**Callee side** — `RootSettler.sol:144-161` — `FUNDS_RECEIVED_CALLER` only, then `_accountIncomingFunds(..., revertOnDuplicate = true)`.

**If violated** — the root ledger and the USDC transfer name different amounts. The role is granted separately; the constructor does not grant it.

---

#### X-5

On-chain: **Yes**

> The amount `TaoFullSettlerV2._mintGamma` stores in `subtensorData.amount` is the gamma that actually reached the recipient deposit.

**Caller side** — `TaoFullSettlerV2.sol:219-227` — stores the helper's return value `delta` as the filled amount, then re-encodes the order.

**Callee side** — `TaoGammaMintHelper.sol:66-69` → `GammaMintLib.sol:132-133` (credit = pool-deposit delta) and `GammaMintLib.sol:161-164` (recipient delta must equal credit, non-zero, owned by `recipientColdkey`).

**If violated** — the emitted fill would report gamma the user did not receive.

---

#### X-6

On-chain: **Yes**

> The helper's only caller is the settler that holds it as `i_gammaHelper`.

**Caller side** — `TaoFullSettlerV2.sol:219` — calls `i_gammaHelper.mintTaoAndTransfer{value: mintValue}`; `i_gammaHelper` is a constructor immutable.

**Callee side** — `TaoGammaMintHelper.sol:51-53` (back-pointer check) and `:66` (`msg.sender == settler`); `settler` is write-once (`I-17`).

**If violated** — a different contract could mint against the helper's pool-hotkey deposit.

---

## 4. Economic Invariants

Higher-order properties derived from combinations of §2 and §3 invariants.

---

#### E-1

On-chain: **Yes**

> The sum of solver claims against a root cannot exceed USDC credited into `totalAvailablePayment`.

**Follows from** — `X-1` + `G-22`. Every credit path uses `_accountIncomingFunds`, and `claim` subtracts `amount` only after `totalAvailablePayment >= amount` (`RootSettler.sol:298-302`).

**If violated** — claims pay out more USDC than messages credited.

---

#### E-2

On-chain: **No**

> USDC that left an origin settler through the bridge equals USDC credited to the root for that send.

**Follows from** — `I-5` (V2 ledger) and `X-1` (root credit). `I-6` is On-chain=**No**, so the V1 origin ledger is not decremented before the external send. `X-4` covers only the settlement-chain settler.

**If violated** — origin escrow accounting and root payment credit diverge for a V1 bridge send.

---

#### E-3

On-chain: **No**

> Every fee the alpha routers collect is withdrawable only as a recorded fee.

**Follows from** — `I-12` (no fee ledger for `claimFee`) + `I-20` (no ledger for parked alpha fees). Both are On-chain=**No**.

**If violated** — `FEE_CLAIMER_ROLE` withdrawals are bounded only by the router's balances.
