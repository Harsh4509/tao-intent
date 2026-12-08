# 🔐 Security Review — tao-intents-smart-contracts

**Mode:** deep (default + adversarial reasoning)

---

## Scope

|                                  |                                                        |
| -------------------------------- | ------------------------------------------------------ |
| **Mode**                         | deep                                                  |
| **Files reviewed**               | `RootSettler.sol` · `LayerZeroFullSettler.sol` · `SettlementChainFullSettler.sol`<br>`TaoFullSettler.sol` · `HyperLaneFullSettler.sol` · `FullSettler.sol`<br>`LZComposeOptions.sol` · `SettlerCommonLib.sol` · `AddressConversion.sol`<br>`OpenIntent.s.sol` · `DeploySettlers.s.sol` · `FillIntent.s.sol` · `DeploymentUtils.s.sol` |
| **Confidence threshold (1-100)** | 75                                                     |

---

## Findings

[100] **1. Claims for a bundle are paid from the next proposer's bond, allowing theft of the new proposer's bond**

`RootSettler.claim` · Confidence: 100

**Description**  
When a new bundle is proposed in `proposeRootBundle`, the previous proposer's bond is sent back to them and the contract's bond balance becomes only the new proposer's bond. `claim(bundleId_, ...)` pays from the contract's current balance for any past `bundleId_` whose challenge period has ended. There is no per-bundle reserve, so claims for bundle N are paid out of the single pool of bonds, which after proposal of bundle N+1 is solely the proposer of N+1's bond. An attacker with a valid merkle proof for bundle N can claim from bundle N after N+1 is proposed and drain the proposer of N+1's bond.

**Fix**

```diff
-        claims[bundleId_][recipient] = true;
-        i_bondToken.safeTransfer(recipient, amount);
+        claims[bundleId_][recipient] = true;
+        // Ensure this bundle's pool can cover the claim (e.g. track balance per bundleId or
+        // require claim only for current bundle / delay returning previous proposer's bond until
+        // all claims for that bundle are done or a timeout has passed).
+        uint256 availableForBundle = _bondBalanceForBundle(bundleId_);
+        require(amount <= availableForBundle, "Insufficient bond for bundle");
+        i_bondToken.safeTransfer(recipient, amount);
```

---

[100] **2. Disputer receives original proposer's bond when dispute is accepted**

`RootSettler.proposeRootBundle` · Confidence: 100

**Description**  
When a dispute is accepted (`resolveDispute(true)`), the dispute bundle overwrites the current proposal and `rootBundleProposals[bundleId].proposer` becomes the disputer. On the next `proposeRootBundle`, `previousProposer` is that disputer and they are sent `currentBondAmount`, which was increased by the disputer's bond in `createDisputeRootBundle`. So the disputer is refunded their own bond and also receives the original proposer's bond, effectively stealing the slashed proposer bond.

**Fix**

```diff
     function resolveDispute(
         bool isDisputeCorrect
     ) external nonReentrant onlyRole(DEFAULT_ADMIN_ROLE) {
         ...
         if (isDisputeCorrect) {
             rootBundleProposals[bundleId] = disputeRootBundle;
             rootBundleProposals[bundleId].challengePeriodEndTimestamp = 0;
             rootBundleProposals[bundleId].disputeStatus = Dispute.DISPUTE_WON;
+            // Slash original proposer's bond: do not give it to the disputer on next propose.
+            currentBondAmount = bondAmount;
         } else {
```

---

[100] **3. Anyone can force a dispute and lock claims and new proposals**

`RootSettler.createDisputeRootBundle` · Confidence: 100

**Description**  
`createDisputeRootBundle` has no access control. Anyone can call it during the challenge period by staking `bondAmount`. The bundle goes into `IN_DISPUTE`, which blocks `claim` and `proposeRootBundle` until an admin calls `resolveDispute`. Attackers can repeatedly force disputes (paying the bond each time) to lock all claims and new proposals and grief the system.

**Fix**

```diff
-    function createDisputeRootBundle(
-        RootBundle calldata rootBundle
-    ) external nonReentrant {
+    function createDisputeRootBundle(
+        RootBundle calldata rootBundle
+    ) external nonReentrant onlyRole(DISPUTER_ROLE) {
```

---

[85] **4. HyperLane bridge does not notify RootSettler — settlement accounting wrong**

`HyperLaneFullSettler._bridgeFundsToSettlementChain` · Confidence: 85

**Description**  
When the origin uses HyperLaneFullSettler, `_bridgeFundsToSettlementChain` only calls `ITokenBridge(i_usdcAddress).transferRemote(...)` and never calls `IRootSettler.fundsReceived()`. USDC therefore arrives at the RootSettler on the settlement chain, but the root settler is never told; any logic (off-chain or future on-chain) that relies on `FundsReceived` or "total received" will undercount Hyperlane-origin funds and can produce wrong repayment roots or claim failures.

**Fix**

```diff
  function _bridgeFundsToSettlementChain(
      uint256 amount
  ) internal override {
      ITokenBridge(i_usdcAddress).transferRemote(
          i_hyperlaneDestinationDomain, bytes32(uint256(uint160(i_rootSettlerAddress))), amount
      );
+     // If the Hyperlane token bridge supports a callback or the root settler can observe balance
+     // changes, invoke fundsReceived here for consistent accounting; otherwise document that
+     // Hyperlane flows are not reflected in fundsReceived and handle them in off-chain indexing.
+     IRootSettler(i_rootSettlerAddress).fundsReceived(block.chainid, block.timestamp, amount);
  }
```

---

[85] **5. USDC blacklist can DoS claim and refund**

`RootSettler.claim` · `FullSettler.refund` · Confidence: 85

**Description**  
Claim and refund use a push pattern: `safeTransfer(recipient, amount)` and `safeTransfer(orderData.user, orderData.inputAmount)`. If the recipient (claim) or the order user (refund) is blacklisted by USDC, the transfer reverts and the user cannot receive funds; their share is effectively stuck until the token policy changes.

**Fix**  
Consider pull-over-push (recipients withdraw own funds) or skip-on-failure for blacklistable tokens; or document that blacklisted addresses cannot claim/refund until the token allows.

---

[85] **6. Reverting recipient can grief solver on native transfer**

`TaoFullSettler._executeFill` · Confidence: 85

**Description**  
For non-stake orders with native output, the contract does `payable(recipientAddress).call{value: msg.value}("")`. The recipient is user-controlled. If the user sets a recipient contract that reverts on receive, the fill reverts, the solver gets nothing, and the solver loses gas with no way to recover the native amount from the contract.

**Fix**  
Prefer a pull pattern (e.g. recipient calls `withdrawFilledOutput(orderId)`) so the recipient is `msg.sender` and cannot grief the solver by reverting.

---

[85] **7. Contract callers cannot receive native refund; bridge path can DoS**

`LayerZeroFullSettler._bridgeFundsToSettlementChain` · Confidence: 85

**Description**  
Refund of excess `msg.value` is done with `payable(msg.sender).call{value: refundAmount, gas: 2300}("")`. If `msg.sender` is a contract whose `receive()` or `fallback()` needs more than 2300 gas, the call fails and the whole transaction reverts, so `sendFundsToSettlementChain` cannot complete and escrowed USDC is not bridged when a contract triggers the bridge with excess native value.

**Fix**

```diff
         if (msg.value > fee.nativeFee) {
             uint256 refundAmount = msg.value - fee.nativeFee;
-            (bool success,) = payable(msg.sender).call{value: refundAmount, gas: 2300}("");
-            require(success, LayerZeroFullSettler__RefundFailed());
+            (bool success,) = payable(msg.sender).call{value: refundAmount, gas: 10_000}("");
+            if (!success) {
+                emit RefundFailed(msg.sender, refundAmount);
+            }
         }
```

---

[85] **8. Direct USDC transfer to FullSettler locks excess permanently**

`FullSettler` (balanceEscrowed accounting) · Confidence: 85

**Description**  
Escrowed USDC is tracked only via `balanceEscrowed` (increased in `open`, decreased in `refund` and `sendFundsToSettlementChain`). A direct `IERC20(i_usdcAddress).transfer(fullSettler, amount)` increases the contract's USDC balance but not `balanceEscrowed`. Only `balanceEscrowed` can be bridged or refunded; there is no way to withdraw this excess, so that USDC is permanently locked.

**Fix**  
Add a dedicated `sweepExcessUsdc(address recipient)` that transfers `balanceOf(this) - balanceEscrowed - balanceInFees` and is admin-only; or extend `withdrawFees` to also sweep excess.

---

[80] **9. Staker coldkey not tied to order user; stake can be taken from wrong account if precompile allows**

`TaoFullSettler._transferInputTokens` / staking precompile usage · Confidence: 80

**Description**  
For stake-as-input orders, `_removeStakeFrom` uses `orderData.stakerColdkey` from the order. The contract only enforces `inputOrderData.user == msg.sender`; it does not ensure that `stakerColdkey` belongs to the signer/user. If the Bittensor staking precompile does not enforce that the transaction signer (or another trusted authority) is the owner of `stakerColdkey`, a user could open an order with another account's `stakerColdkey` and cause stake to be removed from that account.

**Fix**  
Require `stakerColdkey` to be bound to the order user (e.g. derived or whitelisted); enforce in validation.

---

[75] **10. Accepting a dispute installs the disputer's repayment root and can drain proposer's bond**

`RootSettler.resolveDispute` · Confidence: 75

**Description**  
When admin calls `resolveDispute(true)`, the active bundle is replaced by `disputeRootBundle`, including its `repaymentRoot`. The disputer chose that root when calling `createDisputeRootBundle`. If the disputer included a leaf that pays themselves the full contract balance (proposer bond + disputer bond), they can then `claim` and receive both bonds. So if admin incorrectly marks the dispute as correct, the disputer can steal the original proposer's bond. Requires privileged action (admin) to trigger (-25).

**Fix**  
Add off-chain or on-chain checks that the disputer's repayment root is correct and does not over-allocate before accepting the dispute.

---

[75] **11. Refund on origin without on-chain fill check enables double payout**

`FullSettler.refund` · Confidence: 75

**Description**  
Origin only tracks `OrderStatus.Deposited` or `Refunded` and never learns about a fill on the destination chain. `refund(orderData)` is allowed after `block.timestamp >= orderData.fillDeadline` and `orderStatus[orderId] == OrderStatus.Deposited`. If the order was already filled on the destination, the user received the output there; a subsequent admin call to `refund(orderData)` still runs, sets status to `Refunded`, decreases `balanceEscrowed`, and sends the input amount to the user. The user is paid twice (destination output + origin refund).

**Fix**  
Require off-chain verification that the order was NOT filled on destination before calling `refund`, or add a cross-chain proof/callback that marks the order as Filled on origin to block refund.

---

## Findings List

| # | Confidence | Title |
|---|---|---|
| 1 | [100] | Claims for a bundle are paid from the next proposer's bond, allowing theft of the new proposer's bond |
| 2 | [100] | Disputer receives original proposer's bond when dispute is accepted |
| 3 | [100] | Anyone can force a dispute and lock claims and new proposals |
| 4 | [85] | HyperLane bridge does not notify RootSettler — settlement accounting wrong |
| 5 | [85] | USDC blacklist can DoS claim and refund |
| 6 | [85] | Reverting recipient can grief solver on native transfer |
| 7 | [85] | Contract callers cannot receive native refund; bridge path can DoS |
| 8 | [85] | Direct USDC transfer to FullSettler locks excess permanently |
| 9 | [80] | Staker coldkey not tied to order user; stake can be taken from wrong account if precompile allows |
| 10 | [75] | Accepting a dispute installs the disputer's repayment root and can drain proposer's bond |
| 11 | [75] | Refund on origin without on-chain fill check enables double payout |

---

> ⚠️ This review was performed by an AI assistant. AI analysis can never verify the complete absence of vulnerabilities and no guarantee of security is given. Team security reviews, bug bounty programs, and on-chain monitoring are strongly recommended. For a consultation regarding your projects' security, visit [https://www.pashov.com](https://www.pashov.com)
