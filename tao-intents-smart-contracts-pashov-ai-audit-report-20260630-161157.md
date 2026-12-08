# 🔐 Security Review — tao-intents-smart-contracts

---

## Scope

|                                  |                                                        |
| -------------------------------- | ------------------------------------------------------ |
| **Mode**                         | default (all in-scope `.sol`, exclude interfaces/lib/mocks/test) |
| **Files reviewed**               | `BatchExecutor.sol` · `FullSettler.sol` · `RootSettler.sol`<br>`bridge-specific-settlers/TaoFullSettler.sol` · `bridge-specific-settlers/LayerZeroFullSettler.sol` · `bridge-specific-settlers/SettlementChainFullSettler.sol`<br>`libraries/AddressConversion.sol` · `libraries/LZComposeOptions.sol` · `libraries/SettlerCommonLib.sol` |
| **Confidence threshold (1-100)** | 80                                                     |
| **Engine**                       | 12 parallel attacker agents → dedup → 4-gate validation |

---

## Findings

[88] **1. AlphaStake-input swap wraps a user-chosen native amount decoupled from the actual unstaked TAO, stranding/​commingling the shared native balance**

`TaoFullSettler._transferInputTokens` · Confidence: 88

**Description**
In the AlphaStake-as-input branch, `_removeStakeFrom` unstakes the user's alpha into native TAO at the variable market rate, but the next line wraps the fixed, user-supplied `orderData.inputAmountToSwapFrom` drawn from the contract's shared native balance — with no reconciliation against the produced amount and no `msg.value` guard — so honest over-production is silently stranded (no native sweep exists) and a later AlphaStake order (unstaking ≈0 alpha, large `inputAmountToSwapFrom`) sweeps that pooled native into its own escrowed USDC.

**Proof (confirmed against source)**

```104:108:src/contracts/bridge-specific-settlers/TaoFullSettler.sol
        _removeStakeFrom(msg.sender, subtensorData.delegatorHotkey, subtensorData.netuid, subtensorData.amount);

        i_WETH.deposit{value: orderData.inputAmountToSwapFrom}();
        _swapOnRouter(address(i_WETH), orderData);
```

`_removeStakeFrom` performs `transferStakeFrom(user → this)` then `removeStake(hotkey, amount, netuid)`, crediting the contract native TAO ≈ `alpha · rate` (variable). The wrapped value `inputAmountToSwapFrom` is never tied to that produced amount, and unlike the sibling fill path it is not measured:

```142:150:src/contracts/bridge-specific-settlers/TaoFullSettler.sol
        receivedNativeAmount = msg.value;
        if (fillerData.length > 0) {
            require(msg.value == 0, FullSettler__InvalidAmount());
            uint256 wtaoBefore = i_WETH.balanceOf(address(this));
            _swapTokens(order, solver, address(this), fillerData);
            receivedNativeAmount = i_WETH.balanceOf(address(this)) - wtaoBefore;
            i_WETH.withdraw(receivedNativeAmount);
        }
        require(receivedNativeAmount == order.outputAmount, FullSettler__InvalidAmount());
```

Trace (rate = 2 TAO/alpha, fee = 0; contract has no native withdrawal path, so residual native is stranded):
- Tx A (honest): `subtensorData.amount = 50 alpha`, `inputAmountToSwapFrom = 1e18`. `_removeStakeFrom` credits ~100e18 native; only 1e18 is wrapped → **99e18 stranded** in the contract, untracked by `balanceEscrowed`. Because the alpha→TAO rate is market-variable, even an honest user cannot set `inputAmountToSwapFrom` to exactly the proceeds.
- Tx B (attacker): owns trivial alpha, `subtensorData.amount = tiny` (yields ≈0 native), `inputAmountToSwapFrom = 99e18`. `i_WETH.deposit{value: 99e18}` succeeds against the stranded balance, swaps to USDC escrowed under the attacker's order, recipient = attacker → attacker monetizes native that was never theirs.

Converged on independently by 9 of 12 agents ([math-precision](d2553020-16dd-4cd5-bcba-c3ac135e92a1), [economic-security](e106b9c8-f761-4c21-9697-27bb22d7595c), [execution-trace](fa50e9c8-ccf3-42d6-a674-c11017573505), [periphery](f38627f2-7201-462a-9e17-2a5e8334a79a), [first-principles](aef89698-f7f9-4019-8549-38aa155180a1), [boundary](16710ef9-a27f-4bf5-83e7-956082cf149d), [numerical-gap](2f90b00e-6d05-4a34-93a9-dc22bdf94db8), [trust-gap](c1ec5dd2-23a3-4167-9580-a6c56eefdafa), [flow-gap](496e5cad-787c-4ccc-90e1-f5353a0df12f)).

**Fix**

```diff
        _removeStakeFrom(msg.sender, subtensorData.delegatorHotkey, subtensorData.netuid, subtensorData.amount);

-        i_WETH.deposit{value: orderData.inputAmountToSwapFrom}();
-        _swapOnRouter(address(i_WETH), orderData);
+        // Wrap exactly the native produced by this caller's unstake; reject stray value.
+        require(msg.value == 0, FullSettler__InvalidCall());
+        uint256 nativeBefore = address(this).balance;
+        // measure the unstake proceeds (move the balance snapshot to bracket _removeStakeFrom)
+        uint256 produced = address(this).balance - nativeBefore; // = proceeds of removeStake
+        require(produced == orderData.inputAmountToSwapFrom, FullSettler__InvalidAmount());
+        i_WETH.deposit{value: produced}();
+        _swapOnRouter(address(i_WETH), orderData);
```

(Concretely: snapshot `address(this).balance` immediately before `_removeStakeFrom`, compute `produced = balanceAfter - balanceBefore`, then wrap exactly `produced` — mirroring the delta measurement already used in `_collectNativeOutputAmount`.)

---

Findings List

| # | Confidence | Title |
|---|---|---|
| 1 | [88] | AlphaStake-input swap wraps a user-chosen native amount decoupled from actual unstaked TAO (`TaoFullSettler._transferInputTokens`) |

---

## Leads

_Vulnerability trails with concrete code smells where the full exploit path could not be completed in one analysis pass, or where exploitation requires a trusted role / out-of-scope precompile behavior. These are not false positives — they are high-signal leads for manual review. Not scored._

- **RAO truncation traps native dust with no sweeper** — `TaoFullSettler._addStakeOnBehalf` — Code smells: `uint256 stakeRao = receivedNativeAmount / 1e9;` discards the sub-1e9 remainder every fill; there is no native withdrawal path, so it accumulates permanently and continuously refills the stranded-native pool that Finding 1 lets an attacker sweep. Also makes sub-1-RAO orders openable but unfillable. Dust-scale per fill, so emitted as a lead.
- **`refund` ignores on-chain proof-of-fill** — `FullSettler.refund` — Code smells: `refund` gates only on `orderStatus == Deposited` + deadline; `fill` writes `fillRecords[orderId]` but never updates `orderStatus` (no `Filled` enum member). On a same-chain (origin == destination) deployment the contract holds the fill receipt yet refunds anyway → double-pay. Backstopped only by the trusted `REFUNDER_ROLE` (off-chain check), so a missing in-code guard rather than a permissionless exploit.
- **`balanceEscrowed` double-decrement across bridge/refund with no per-order settled flag** — `FullSettler.refund` / `FullSettler.sendFundsToSettlementChain` — Code smells: `sendFundsToSettlementChain` (BRIDGER_ROLE) decrements the aggregate `balanceEscrowed`/`balanceInFees`; `refund` (REFUNDER_ROLE) decrements per-order; no on-chain link marks an order as already bridged/settled. Sequenced trusted-role calls can double-spend the shared escrow pool (or revert honest refunds via checked underflow → DoS). Both legs are role-gated, so a missing on-chain invariant rather than an open exploit.
- **`maxProtocolFeeBps == type(uint16).max` sentinel bypasses the per-order fee cap** — `FullSettler._collectInputTokens` — Code smells: `if (orderData.maxProtocolFeeBps != type(uint16).max) { require(protocolFeeBps <= orderData.maxProtocolFeeBps); }`; passing the sentinel skips the cap entirely and `setProtocolFeeBps` permits up to 10_000 (100%), so a sentinel order can have its entire input taken as fee. Admin-trust / documented opt-out; a front-run of `open` after an admin fee change is the only unprivileged amplifier.
- **rao-vs-alpha unit ambiguity on stake transfer/remove amounts** — `TaoFullSettler._removeStakeFrom` / `_addStakeOnBehalf` — Code smells: `removeStake(hotkey, amount, netuid)` and `transferStake(..., alphaAfter - alphaBefore)` pass alpha-denominated quantities, while the precompile docs describe the `amount` parameter as RAO. If the precompile interprets the argument as RAO, delivered alpha diverges from intent. Decisive behavior lives in the out-of-scope Subtensor precompile, so unverified.
- **AlphaStake open-validation weaker than TransferTao** — `FullSettler._validateSubtensorDataForOpen` — Code smells: op==2 validates `subtensorData` length and `recipientColdkey != 0` (twice); op==1 validates neither, yet `_addStakeOnBehalf` feeds `recipientColdkey` straight into `transferStake`. An AlphaStake order with a zero/short coldkey is escrowed-but-unfillable (or burns alpha to coldkey 0). Order-owner self-harm, so a lead.
- **TransferTao open accepts WETH output but fill requires native** — `TaoFullSettler._executeFill` / `FullSettler._validateSubtensorDataForOpen` — Code smells: open allows `outputToken == NATIVE_TOKEN || outputToken == address(i_WETH)` for op==2, but `_executeFill` hard-requires `order.outputToken == NATIVE_TOKEN`. A TransferTao order opened with WETH output is escrowed, fee-charged, then permanently unfillable until a post-deadline refund. Self-inflicted + refundable, so a lead.
- **Output-token validation gated on a config value** — `FullSettler._validateSubtensorDataForOpen` — Code smells: the subtensor output-token validation branch is keyed on `i_subtensorChainId`; if that immutable diverges from the actual fill chain, validation is silently skipped while fill still executes subtensor ops. Config/deployment correctness dependency.
- **CEI / reentrancy in bridge gas-refund** — `FullSettler.sendFundsToSettlementChain` — Code smells: the LayerZero gas-refund `.call` to `msg.sender` fires before `balanceEscrowed`/`balanceInFees` are decremented and the function is not `nonReentrant`. Gated to `BRIDGER_ROLE` and no profit path was found (checked underflow reverts over-spend) → defensive hardening only.
- **`resolve` quotes fee/orderId on declared input, `open` charges on realized swap output** — `FullSettler.resolve` — Code smells: for swap-input intents, `resolve()` computes fee/`minReceived`/`orderId` from the declared `inputAmount` (pre-swap) while `open()` charges on the post-swap `amountOut` and assigns the stored nonce, so `resolve()` output does not match what `open()` records. View/off-chain consistency issue; no on-chain fund path traced.
- **Permissionless dispute can freeze the claim/proposal pipeline** — `RootSettler.createDisputeRootBundle` — Code smells: a single-slot, permissionless dispute blocks all `claim`s and new proposals until an admin resolves it, at a bounded bond cost. Possibly intended optimistic-oracle behavior, hence a lead.

---

### Verified and rejected during gating

- **`RootSettler._recordIncomingFunds` shortfall revert / stranded funds — REJECTED (Gate 2, structurally prevented).** One agent flagged that a bridge shortfall with `protocolFeeBps == 0` reverts `lzCompose`, stranding delivered USDC. Verified against source: `LayerZeroFullSettler._bridgeFundsToSettlementChain` sends `minAmountLD = paymentAmount`, so Stargate guarantees `actualReceived >= paymentAmount`; therefore `shortfall = (paymentAmount + feeAmount) - actualReceived <= feeAmount = expectedFeeAmount`, and `require(shortfall <= expectedFeeAmount)` can never trip. `paymentCredit` is always the full payment and `paymentCredit + feeCredit == actualReceived` in both branches — solvent. The dependent lzCompose-stranding leads rest on the same false premise and were dropped. (`BatchExecutor` EIP-7702 digest, the merkle/bond/dispute accounting, and the `LZComposeOptions`/`AddressConversion`/`SettlerCommonLib` byte layouts were also traced clean.)

---

> ⚠️ This review was performed by an AI assistant. AI analysis can never verify the complete absence of vulnerabilities and no guarantee of security is given. Team security reviews, bug bounty programs, and on-chain monitoring are strongly recommended. For a consultation regarding your projects' security, visit [https://www.pashov.com](https://www.pashov.com)
