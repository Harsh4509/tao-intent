# 🔐 Security Review — tao-intents-smart-contracts

---

## Scope

|                                  |                                                        |
| -------------------------------- | ------------------------------------------------------ |
| **Mode**                         | ALL (default)                                          |
| **Files reviewed**               | `BatchExecutor.sol` · `LayerZeroFullSettler.sol` · `SettlementChainFullSettler.sol`<br>`TaoFullSettler.sol` · `FullSettler.sol` · `RootSettler.sol`<br>`TaoAlphaSwap.sol` · `AddressConversion.sol` · `LZComposeOptions.sol`<br>`SettlerCommonLib.sol` · `SubtensorStakingLib.sol` |
| **Confidence threshold (1-100)** | 75                                                     |

---

## Findings

[91] **1. `minTokenOut` ignored for native and wTAO outputs in alpha→token swaps**

`TaoAlphaSwap.swapAlphaForErc20` · Confidence: 91

**Description**
`swapAlphaForErc20` only enforces `minTokenOut` in the ERC20 router branch; native and wTAO branches deliver `produced - fee` with no slippage check, so users can receive less than their declared minimum.

**Fix**

```diff
         if (tokenOut == NATIVE_TOKEN) {
             uint256 fee = _feeAmount(produced);
             amountOut = produced - fee;
+            require(amountOut >= minTokenOut, TaoAlphaSwap__SwapAmountTooLow());
             (bool success,) = payable(msg.sender).call{value: amountOut}("");
             require(success, TaoAlphaSwap__TransferFailed());
         } else {
             i_WETH.deposit{value: produced}();

             if (tokenOut == address(i_WETH)) {
                 uint256 fee = _feeAmount(produced);
                 amountOut = produced - fee;
+                require(amountOut >= minTokenOut, TaoAlphaSwap__SwapAmountTooLow());
                 IERC20(address(i_WETH)).safeTransfer(msg.sender, amountOut);
```

---

[88] **2. Single claim flag per recipient can strand duplicate merkle leaves**

`RootSettler.claim` · Confidence: 88

**Description**
`claims[bundleId][recipient]` is a boolean, so if a repayment tree contains multiple valid leaves for the same recipient (different amounts), the first successful claim permanently blocks later claims and can leave owed USDC stuck in `totalAvailablePayment`.

**Fix**

```diff
-    mapping(uint256 bundleId => mapping(address solver => bool claimed)) public claims;
+    mapping(uint256 bundleId => mapping(bytes32 leaf => bool claimed)) public claims;

         require(!claims[bundleId_][recipient], RootSettler__AlreadyClaimed());
+        require(!claims[bundleId_][leaf], RootSettler__AlreadyClaimed());

         // ... build leaf ...

-        claims[bundleId_][recipient] = true;
+        claims[bundleId_][leaf] = true;
```

---

[82] **3. Repayment merkle leaf is not domain-separated by bundle ID**

`RootSettler.claim` · Confidence: 82

**Description**
Claim leaves hash only `(recipient, token, amount)` while replay protection is per `bundleId`; if the same `repaymentRoot` is proposed in multiple bundles, an identical proof can be executed once per bundle and drain payment liquidity repeatedly.

**Fix**

```diff
         assembly {
             let ptr := mload(0x40)

+            mstore(ptr, bundleId_)
+            mstore(add(ptr, 0x20), recipient)
-            mstore(ptr, recipient)
-            mstore(add(ptr, 0x20), bondTokenBytes)
-            mstore(add(ptr, 0x40), amount)
+            mstore(add(ptr, 0x40), bondTokenBytes)
+            mstore(add(ptr, 0x60), amount)

-            leaf := keccak256(ptr, 0x60)
+            leaf := keccak256(ptr, 0x80)
         }
```

Also add `mapping(bytes32 => bool) usedRepaymentRoot` in `proposeRootBundle` to prevent root reuse across bundles.

---

[78] **4. AlphaStake intents with truncated `subtensorData` can open but never fill**

`FullSettler._validateSubtensorDataForOpen` · Confidence: 78

**Description**
Open-time validation reads only the first 32 bytes for `AlphaStake` and does not require full `SubtensorData` length, so malformed payloads can be escrowed on origin while destination `TaoFullSettler` fill reverts on `abi.decode`, locking user USDC until post-deadline refund.

---

## Findings List

| # | Confidence | Title |
|---|---|---|
| 1 | [91] | `minTokenOut` ignored for native and wTAO outputs in alpha→token swaps |
| 2 | [88] | Single claim flag per recipient can strand duplicate merkle leaves |
| 3 | [82] | Repayment merkle leaf is not domain-separated by bundle ID |
| 4 | [78] | AlphaStake intents with truncated `subtensorData` can open but never fill |

---

## Responses

### 1. `minTokenOut` ignored for native and wTAO outputs in alpha→token swaps

**Status: Resolved** (branch `audit/internal-jul-06`)

We applied the suggested fix in `TaoAlphaSwap.swapAlphaForErc20`, adding `require(amountOut >= minTokenOut, TaoAlphaSwap__SwapAmountTooLow())` on both the native and wTAO output branches. Integration tests cover min-out reverts for those paths, including scenarios with fees.

### 2. Single claim flag per recipient can strand duplicate merkle leaves

**Status: Acknowledged — not applicable**

We aggregate each solver's repayment into a single leaf per recipient in the repayment merkle tree (one `(recipient, token, amount)` entry per solver per bundle). The per-recipient claim flag matches our tree construction, so we do not expect multiple distinct leaves for the same recipient within one bundle.

### 3. Repayment merkle leaf is not domain-separated by bundle ID

**Status: Acknowledged — accepted risk**

We agree that the merkle leaf hashes only `(recipient, token, amount)` and that replay protection is tracked per `(bundleId, recipient)`. A solver can therefore use the same proof to claim once in each bundle that shares the same `repaymentRoot`.

This is intentional for our settlement model. Each bundle represents a distinct repayment obligation for an independent settlement period. If two bundles happen to produce the same aggregated repayments (e.g. identical solver payouts across different fill batches), an identical `repaymentRoot` is expected and one claim per bundle is economically correct — each claim is scoped by `bundleId` and backed by separately bridged liquidity in `totalAvailablePayment`.

The residual risk is operational: a proposer mistakenly re-proposing a prior root for a bundle whose fills do not match that tree, which could allow solvers to claim against obligations that were not actually funded for that period. We mitigate this through:

1. **Restricted `PROPOSER_ROLE`** — root proposal is not permissionless; erroneous root reuse is an operator mistake, not something users or solvers can trigger.
2. **On-chain challenge mechanism** — incorrect roots can be disputed during the liveness window before claims are enabled.

We are not planning an on-chain fix (bundle ID in the leaf hash or a `usedRepaymentRoot` guard) at this time.

### 4. AlphaStake intents with truncated `subtensorData` can open but never fill

**Status: Acknowledged — accepted risk**

`FullSettler._validateSubtensorDataForOpen` does not require the full `SubtensorData` payload for `AlphaStake` at open time, so malformed or truncated `subtensorData` could theoretically be escrowed on origin and fail on destination fill until refund after the deadline.

Intents are opened through our UI, which constructs valid `subtensorData`. We are not concerned with arbitrary malformed payloads from direct contract interaction in production.

---

## Leads

_Vulnerability trails with concrete code smells where the full exploit path could not be completed in one analysis pass. These are not false positives — they are high-signal leads for manual review. Not scored._

- **Refund safety is off-chain only** — `FullSettler.refund` — Code smells: no on-chain fill/bridge proof, explicit comment requiring off-chain verification — Refunder can return escrow without cryptographic proof the destination was unfilled; operational compromise or watcher failure can conflict with bridged/filled state. [agents: 4, 6]

- **`fundsReceived` credits without balance delta** — `RootSettler.fundsReceived` — Code smells: trusted caller amounts, no `balanceOf` before/after — Over-credit possible if `FUNDS_RECEIVED_CALLER` misreports; mitigated by trusted settler implementation but no on-chain enforcement. [agents: 5, 6, 7]

- **`lzCompose` trusts decoded amount over balance delta** — `RootSettler.lzCompose` — Code smells: `OFTComposeMsgCodec.amountLD` used directly — Same accounting pattern as `fundsReceived`; relies on LayerZero/OFT delivery correctness. [agents: 7]

- **Pause coverage gaps on privileged outflows** — `RootSettler.withdrawFunds`, `FullSettler.refund` — Code smells: no `whenNotPaused` — Bond withdrawal and refunds remain callable during pause while claims/opens are frozen. [agents: 3]

- **Permissionless dispute griefing** — `RootSettler.createDisputeRootBundle` — Code smells: any payer can set `IN_DISPUTE` — Blocks claims and new proposals until resolver acts; economically bounded by bond but liveness risk. [agents: 3, 4]

- **`resolve()` orderId uses nonce=0** — `FullSettler.resolve` — Code smells: view ID diverges from `open()` nonce assignment — Integrators using `resolve().orderId` may track phantom IDs; use `Open` event IDs instead. [agents: 1, 8]

- **`claimFee` has no on-chain fee ledger** — `TaoAlphaSwap.claimFee` — Code smells: arbitrary token/amount arrays from `FEE_CLAIMER_ROLE` — Role-gated but no segregation of accrued fees vs transient contract inventory. [agents: 4, 6]

- **Bridge shortfall accounting assumes fee buffer** — `RootSettler._recordIncomingFunds` — Code smells: payment credit held constant when `actualReceived < expected` — Reverts if shortfall exceeds fee portion; operational recovery via `accountOrphanFunds`. [agents: 2, 4, 8]

- **Fee truncation to zero on micro amounts** — `TaoAlphaSwap._feeAmount`, `FullSettler._collectInputTokens` — Code smells: floor division without minimum fee — Splitting into dust amounts may reduce effective fee rate if gas economics allow. [agents: 2]

- **Subtensor stake unit flooring** — `SubtensorStakingLib.addStakeOnBehalf` — Code smells: `receivedNativeWei / 1e9` discards remainder — Deterministic wei dust remains on contract; document or sweep policy needed. [agents: 2, 7]

- **Reentrancy window in bridge send** — `FullSettler.sendFundsToSettlementChain` — Code smells: external bridge/refund before accounting decrement, no `nonReentrant` — Hardening lead for BRIDGER-role contracts with callbacks. [agents: 1, 5]

---

> ⚠️ This review was performed by an AI assistant. AI analysis can never verify the complete absence of vulnerabilities and no guarantee of security is given. Team security reviews, bug bounty programs, and on-chain monitoring are strongly recommended. For a consultation regarding your projects' security, visit [https://www.pashov.com](https://www.pashov.com)
