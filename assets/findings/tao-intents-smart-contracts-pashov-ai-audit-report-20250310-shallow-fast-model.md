# 🔐 Security Review — tao-intents-smart-contracts

---

## Scope

|                                  |                                                        |
| -------------------------------- | ------------------------------------------------------ |
| **Mode**                         | default                                                |
| **Files reviewed**               | `RootSettler.sol` · `LayerZeroFullSettler.sol` · `SettlementChainFullSettler.sol`<br>`TaoFullSettler.sol` · `HyperLaneFullSettler.sol` · `FullSettler.sol`<br>`LZComposeOptions.sol` · `SettlerCommonLib.sol` · `AddressConversion.sol`<br>`OpenIntent.s.sol` · `DeploySettlers.s.sol` · `FillIntent.s.sol` · `DeploymentUtils.s.sol` |
| **Confidence threshold (1-100)** | 75                                                     |

---

## Findings

[85] **1. Missing or Expired Deadline on Swaps**

`FullSettler._swapOnRouter` · `FullSettler._swapTokens` · Confidence: 85

**Description**  
Origin and destination swaps use Uniswap V3 `exactInputSingle` and `exactOutputSingle` without any deadline; the transaction can sit in the mempool and be included later when the pool price has moved, so the user (on `open()`) or the solver (on `fill()` with swap) can get worse execution or revert due to price movement.

**Fix**

```diff
// In FullSettler: add deadline to swap flow (e.g. order or swap deadline) and enforce before calling router.

  function _swapOnRouter(address tokenIn, InputOrderData memory orderData) internal {
      require(router != address(0), FullSettler__SwapRouterNotSet());
+     require(block.timestamp <= orderData.swapDeadline, FullSettler__TimestampPassed()); // or reuse fillDeadline for fill path

      IERC20(tokenIn).forceApprove(router, orderData.inputAmountToSwapFrom);
```

(Also extend `InputOrderData` / order encoding with a `swapDeadline` (or reuse `fillDeadline` where applicable), and pass a deadline into the router if its interface supports it; otherwise enforce `block.timestamp <= swapDeadline` before the swap so the tx cannot be executed after that time.)

---

[85] **2. Refund to contract callers can revert and DoS sendFundsToSettlementChain**

`LayerZeroFullSettler._bridgeFundsToSettlementChain` · Confidence: 85

**Description**  
When a caller sends more than the required native fee to `sendFundsToSettlementChain`, the contract refunds the excess with `payable(msg.sender).call{value: refundAmount, gas: 2300}("")` and then `require(success, LayerZeroFullSettler__RefundFailed())`. If `msg.sender` is a contract whose `receive()` or `fallback()` needs more than 2300 gas, the low-level call fails and the whole transaction reverts, so that caller can never successfully call `sendFundsToSettlementChain` when they send excess value (permanent DoS for contract callers).

**Fix**

```diff
        // Refund excess native tokens if any
        if (msg.value > fee.nativeFee) {
            uint256 refundAmount = msg.value - fee.nativeFee;
            // Use gas limit to prevent gas griefing attacks
-            (bool success,) = payable(msg.sender).call{value: refundAmount, gas: 2300}("");
-            require(success, LayerZeroFullSettler__RefundFailed());
+            (bool success,) = payable(msg.sender).call{value: refundAmount, gas: 30_000}("");
+            if (!success) {
+                // Avoid DoS for contract callers; excess remains in contract and can be withdrawn by admin or ignored
+                emit RefundFailed(msg.sender, refundAmount);
+            }
        }
```

(Alternatively, keep `require(success)` but use a higher gas limit and/or document that contract callers must send exact `fee.nativeFee` or accept that refund may be left in the contract and handled by admin.)

---

## Findings List

| # | Confidence | Title |
|---|---|---|
| 1 | [85] | Missing or Expired Deadline on Swaps |
| 2 | [85] | Refund to contract callers can revert and DoS sendFundsToSettlementChain |

---

> ⚠️ This review was performed by an AI assistant. AI analysis can never verify the complete absence of vulnerabilities and no guarantee of security is given. Team security reviews, bug bounty programs, and on-chain monitoring are strongly recommended. For a consultation regarding your projects' security, visit [https://www.pashov.com](https://www.pashov.com)
