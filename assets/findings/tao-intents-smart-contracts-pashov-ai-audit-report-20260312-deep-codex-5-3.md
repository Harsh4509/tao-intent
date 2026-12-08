# 🔐 Security Review — tao-intents-smart-contracts

---

## Scope

|                                  |                                                        |
| -------------------------------- | ------------------------------------------------------ |
| **Mode**                         | deep                                                   |
| **Files reviewed**               | `src/contracts/FullSettler.sol` · `src/contracts/RootSettler.sol` · `src/contracts/bridge-specific-settlers/LayerZeroFullSettler.sol`<br>`src/contracts/bridge-specific-settlers/SettlementChainFullSettler.sol` · `src/contracts/bridge-specific-settlers/TaoFullSettler.sol` · `src/contracts/bridge-specific-settlers/HyperLaneFullSettler.sol`<br>`src/libraries/SettlerCommonLib.sol` · `src/libraries/AddressConversion.sol` · `src/libraries/LZComposeOptions.sol`<br>`script/OpenIntent.s.sol` · `script/DeploySettlers.s.sol` · `script/FillIntent.s.sol` · `script/utils/DeploymentUtils.s.sol` |
| **Confidence threshold (1-100)** | 75                                                     |

---

## Findings

[100] **1. Public escrow bridge call enables refund insolvency and user fund lock**

`FullSettler.sendFundsToSettlementChain` · Confidence: 100

**Description**
Any external caller can bridge escrowed USDC out of the origin settler at arbitrary times, which can leave `refund()` unable to transfer tokens for expired/unfilled orders and lock user funds.

**Fix**

```diff
- function sendFundsToSettlementChain(uint256 amount) external payable whenNotPaused {
+ function sendFundsToSettlementChain(uint256 amount)
+     external
+     payable
+     whenNotPaused
+     onlyRole(BRIDGER_ROLE)
+ {
    require(amount != 0, FullSettler__InvalidAmount());
    require(balanceEscrowed >= amount, FullSettler__InsufficientEscrowedBalance());
    _bridgeFundsToSettlementChain(amount);
    balanceEscrowed -= amount;
}
```

---

[95] **2. Tao fills can be made permanently unfillable via empty `postFillData`**

`TaoFullSettler._executeFill` · Confidence: 95

**Description**
`_executeFill` unconditionally `abi.decode`s `order.postFillData` as `PostFillData`, so any order opened with empty `postFillData` reverts on every fill attempt and locks user funds until refund flow.

**Fix**

```diff
function _executeFill(
    OrderData memory order,
    address solver,
    address recipientAddress,
    bytes calldata _fillerData
) internal override {
-    PostFillData memory postFillData = abi.decode(order.postFillData, (PostFillData));
+    PostFillData memory postFillData;
+    if (order.postFillData.length > 0) {
+        postFillData = abi.decode(order.postFillData, (PostFillData));
+    }

    if (postFillData.isStake) {
        ...
    } else {
        ...
    }
}
```

---

[88] **3. Tao fill path accepts native payment for non-native output token**

`TaoFullSettler._executeFill` · Confidence: 88

**Description**
The non-swap branch sends native coin whenever `msg.value > 0` without requiring `order.outputToken` to be native, so a solver can satisfy token-denominated orders with the wrong asset and still finalize fill state.

**Fix**

```diff
- if (msg.value > 0) {
-     require(msg.value == order.outputAmount, FullSettler__InvalidAmount());
+ if (msg.value > 0) {
+     require(order.outputToken == NATIVE_TOKEN, FullSettler__InvalidOutputToken());
+     require(msg.value == order.outputAmount, FullSettler__InvalidAmount());
      (bool success, bytes memory returnData) = payable(recipientAddress).call{value: msg.value}("");
      if (!success) { ... }
  } else {
+     require(order.outputToken != NATIVE_TOKEN, FullSettler__InvalidAmount());
      IERC20(order.outputToken).safeTransferFrom(solver, recipientAddress, order.outputAmount);
  }
```

---

[88] **4. Missing ownership binding allows draining approved third-party stake**

`TaoFullSettler._transferInputTokens` · Confidence: 88

**Description**
Stake-input flow trusts user-supplied `stakerColdkey` without binding it to `msg.sender`, so an attacker can open an order with a victim coldkey and, if that victim previously approved this contract in the staking precompile, pull and unstake victim funds into attacker-controlled intent flow.

**Fix**

```diff
function _transferInputTokens(
    InputOrderData memory orderData
) internal override {
    if (orderData.postFillData.length == 0) {
        super._transferInputTokens(orderData);
        return;
    }
    PostFillData memory postFillData = abi.decode(orderData.postFillData, (PostFillData));
    require(postFillData.isStake, FullSettler__InvalidCall());
+   // Bind funding source to authenticated order owner.
+   require(_isAuthorizedStaker(orderData.user, orderData.stakerColdkey), FullSettler__InvalidCall());

    _removeStakeFrom(
        orderData.stakerColdkey,
        postFillData.recipientColdkey,
        postFillData.delegatorHotkey,
        postFillData.netuid,
        orderData.inputAmountToSwapFrom
    );
    ...
}
```

---

[85] **5. lzCompose accepts endpoint calls without validating trusted source app**

`RootSettler.lzCompose` · Confidence: 85

**Description**
The compose callback validates only the endpoint role but not the `_from` peer, enabling composed-message spoofing from unauthorized source apps and creating fake `FundsReceived` signals (which also compounds nonce/channel poisoning risk).

**Fix**

```diff
+ bytes32 public trustedComposeSender;
+
+ function setTrustedComposeSender(bytes32 sender) external onlyRole(DEFAULT_ADMIN_ROLE) {
+     require(sender != bytes32(0), RootSettler__InvalidValue());
+     trustedComposeSender = sender;
+ }

- function lzCompose(address, bytes32, bytes calldata _message, address, bytes calldata)
+ function lzCompose(address, bytes32 _from, bytes calldata _message, address, bytes calldata)
      external payable override(ILayerZeroComposer) onlyRole(LZ_COMPOSE_CALLER)
  {
+     require(_from == trustedComposeSender, RootSettler__InvalidValue());
      (uint256 fromChain, uint256 sentAtTimestamp, uint256 amount) = abi.decode(_message, (uint256, uint256, uint256));
      emit FundsReceived(fromChain, sentAtTimestamp, amount);
  }
```

---

[82] **6. LayerZero compose message can over-report bridged amount under slippage**

`LayerZeroFullSettler._bridgeFundsToSettlementChain` / `RootSettler.lzCompose` · Confidence: 82

**Description**
The compose payload encodes requested `amount` (source-side) while Stargate may deliver less (`minAmountLD` path), so `RootSettler` emits `FundsReceived` with a potentially inflated value that can poison off-chain accounting and produce undercollateralized repayment roots.

**Fix**

```diff
// LayerZeroFullSettler._bridgeFundsToSettlementChain
- bytes memory composeMsg = abi.encode(block.chainid, block.timestamp, amount);
+ // Do not report nominal source amount as received amount.
+ bytes memory composeMsg = abi.encode(block.chainid, block.timestamp);

// RootSettler.lzCompose
- (uint256 fromChain, uint256 sentAtTimestamp, uint256 amount) = abi.decode(_message, (uint256, uint256, uint256));
- emit FundsReceived(fromChain, sentAtTimestamp, amount);
+ (uint256 fromChain, uint256 sentAtTimestamp) = abi.decode(_message, (uint256, uint256));
+ uint256 actualReceived = i_bondToken.balanceOf(address(this)) - lastRecordedBalance[fromChain];
+ lastRecordedBalance[fromChain] += actualReceived;
+ emit FundsReceived(fromChain, sentAtTimestamp, actualReceived);
```

---

[80] **7. Compose payload decode can be used as poison message for channel DoS**

`RootSettler.lzCompose` · Confidence: 80

**Description**
A malformed compose payload causes hard revert in `abi.decode`, and in ordered delivery modes this can block subsequent messages until manual intervention.

**Fix**

```diff
  function lzCompose(address, bytes32 _from, bytes calldata _message, address, bytes calldata)
      external payable override(ILayerZeroComposer) onlyRole(LZ_COMPOSE_CALLER)
  {
      require(_from == trustedComposeSender, RootSettler__InvalidValue());
-     (uint256 fromChain, uint256 sentAtTimestamp, uint256 amount) = abi.decode(_message, (uint256, uint256, uint256));
+     if (_message.length != 96) return; // non-blocking reject of malformed payload
+     (uint256 fromChain, uint256 sentAtTimestamp, uint256 amount) = abi.decode(_message, (uint256, uint256, uint256));
      emit FundsReceived(fromChain, sentAtTimestamp, amount);
  }
```

---

[75] **8. Protocol-fee accounting mismatch breaks solvency and can freeze refunds**

`FullSettler.open` / `FullSettler._collectInputTokens` · Confidence: 75

**Description**
When `protocolFeeBps` is non-zero, escrow is tracked net-of-fee but `orderData.inputAmount` is reset to the pre-fee amount, so claims/refunds can be computed against more than escrowed funds, leading to insolvency or refund underflow reverts.

**Fix**

```diff
- _collectInputTokens(inputOrderData);
- orderData.inputAmount = inputOrderData.inputAmount;
+ uint256 netInputAmount = _collectInputTokens(inputOrderData);
+ orderData.inputAmount = netInputAmount;
```

```diff
- function _collectInputTokens(
-     InputOrderData memory orderData
- ) internal {
+ function _collectInputTokens(
+     InputOrderData memory orderData
+ ) internal returns (uint256 netInputAmount) {
    _transferInputTokens(orderData);

    if (protocolFeeBps != 0) {
        uint256 protocolFee = (orderData.inputAmount * protocolFeeBps) / 10_000;
        balanceInFees += protocolFee;
        orderData.inputAmount -= protocolFee;
    }

    balanceEscrowed += orderData.inputAmount;
+   return orderData.inputAmount;
 }
```

---

Findings List

| # | Confidence | Title |
|---|---|---|
| 1 | [100] | Public escrow bridge call enables refund insolvency and user fund lock |
| 2 | [95] | Tao fills can be made permanently unfillable via empty `postFillData` |
| 3 | [88] | Tao fill path accepts native payment for non-native output token |
| 4 | [88] | Missing ownership binding allows draining approved third-party stake |
| 5 | [85] | lzCompose accepts endpoint calls without validating trusted source app |
| 6 | [82] | LayerZero compose message can over-report bridged amount under slippage |
| 7 | [80] | Compose payload decode can be used as poison message for channel DoS |
| 8 | [75] | Protocol-fee accounting mismatch breaks solvency and can freeze refunds |
| | | **Below Confidence Threshold** |

---

> ⚠️ This review was performed by an AI assistant. AI analysis can never verify the complete absence of vulnerabilities and no guarantee of security is given. Team security reviews, bug bounty programs, and on-chain monitoring are strongly recommended. For a consultation regarding your projects' security, visit [https://www.pashov.com](https://www.pashov.com)
