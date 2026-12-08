# Tensora - Known Issues

_148 confirmed findings from the prior triage. Reporters anonymized._

_Severities are AI-assigned and do not set the severity of a similar finding of your own - known issues are triaged separately during judging and may land at a different severity._

---

#### H-01: Malformed LayerZero compose option prevents escrow bridging
**Location:** `LZComposeOptions.sol:buildComposeOptions:20-27`  
**Severity:** High | **Confidence:** 93%

**Root Cause:**
The intended behavior is for FullSettlerV2 to attach a valid LayerZero compose instruction to the Stargate transfer so that RootSettler receives the settlement funds and executes the compose callback.

The actual helper omits the 16-byte value component. The payload is therefore 18 bytes instead of 34 bytes, and the encoded option size is correspondingly invalid:

```solidity
bytes memory option = abi.encodePacked(uint16(0), _gas);
uint16 optionSize = uint16(1 + option.length);
return abi.encodePacked(OPTIONS_TYPE_3, WORKER_ID, optionSize, OPTION_TYPE_LZCOMPOSE, option);
```

LayerZero rejects the malformed option during send processing. Since the bridge operation is the only path that moves the accumulated escrow to the settlement chain, normal cross-chain settlement remains blocked until the option encoding is fixed.

**Impact:**
Cross-chain escrow bridging through Stargate cannot succeed, leaving escrowed settlement funds unavailable for solver repayment and potentially blocking the settlement lifecycle.

**Exploit Path:**
**Preconditions:** Cross-chain escrow must be nonzero and an account with BRIDGER_ROLE must invoke sendFundsToSettlementChain.

1. Users open cross-chain orders, causing FullSettlerV2.balanceEscrowed and balanceInFees to increase.

2. The BRIDGER_ROLE account calls sendFundsToSettlementChain with paymentAmount and feeAmount.

3. _bridgeFundsToSettlementChain creates an option whose payload is 18 bytes and calls Stargate quoteSend/send.

4. LayerZero rejects the invalid option length, the transaction reverts atomically, and no escrow is bridged to RootSettler.

**Recommendation:**
Include the missing value field, set to zero when no native compose value is required:

```solidity
bytes memory option = abi.encodePacked(
    uint16(0),
    _gas,
    uint128(0)
);
uint16 optionSize = uint16(1 + option.length);
return abi.encodePacked(
    OPTIONS_TYPE_3, WORKER_ID, optionSize, OPTION_TYPE_LZCOMPOSE, option
);
```

Prefer using LayerZero's canonical OptionsBuilder helper instead of maintaining a local encoding implementation.

---

---

#### H-02: Successful source fill finalizes before asynchronous OFT delivery
**Location:** `TaoFullSettlerV2:_sendVaultOft-RootSettler:claim:265-306`  
**Severity:** High | **Confidence:** 86%

**Root Cause:**
The intended behavior is for a solver to be paid only after the promised destination output has been delivered, or after the protocol has a formally defined and recoverable pending-delivery state. A cross-chain send should not by itself be treated as proof that the beneficiary received the vault asset.

The actual flow marks the fill before asynchronous delivery is confirmed:

```solidity
fillRecords[orderId] = SettlerCommonLib.fillRecordHash(solver, fillTimestamp);
_executeFill(order, solver, recipientAddress, fillData.swapData);

IOFT(vault).send{value: fee.nativeFee}(sendParam, fee, solver);

emit IntentFilled(solver, fillData.payTo, order);
```

If remote execution later fails, the source record prevents another fill and no acknowledgement updates the source or RootSettler. The solver can therefore be paid from a finalized repayment root despite the user's missing output.

**Impact:**
A failed or permanently undelivered OFT output can consume solver-repayment liquidity while the user remains unpaid and the source order cannot be filled again. The loss depends on an asynchronous delivery failure and normal off-chain repayment processing, but those are realistic external conditions rather than a malicious-administrator prerequisite.

**Exploit Path:**
**Preconditions:** A valid delivery order reaches TaoFullSettlerV2._sendVaultOft, and the asynchronous OFT/LayerZero delivery is not successfully executed. Normal off-chain settlement processing includes the source fill in a repayment root.

1. A user opens a slow-buy order whose output is a vault OFT and whose delivery beneficiary is configured on the destination chain.

2. A solver calls fill; the source settler records fillRecords[orderId] and submits IOFT.send without waiting for destination execution.

3. The OFT message remains unexecuted or destination execution reverts, while the source order remains permanently marked as filled.

4. The solver is included in a repayment Merkle root and successfully calls RootSettler.claim, receiving payment although the beneficiary never received the vault tokens.

**Additional context:**

- The OFT send uses empty extra options, so insufficient destination execution gas can independently cause remote delivery failure and make the missing recovery state observable.

**Recommendation:**
Use a pending-delivery record keyed by the OFT/LayerZero GUID and finalize solver repayment only after a trusted delivery acknowledgement:

```solidity
fillRecords[orderId] = fillRecordHash(solver, uint32(block.timestamp));
pendingDeliveries[guid] = PendingDelivery({
    orderId: orderId,
    solver: solver,
    payTo: fillData.payTo,
    settled: false
});
```

Alternatively, make the repayment root explicitly distinguish pending OFT sends and add a timeout recovery function that refunds the user and prevents the pending solver claim when delivery is not confirmed.

---

---

#### H-03: Gasless AlphaStake path transfers stake from the relayer
**Location:** `TaoFullSettlerV2:_transferInputTokens:106-132`  
**Severity:** High | **Confidence:** 98%

**Root Cause:**
The intended gasless flow authenticates the user's order and pulls the order's input from that signed user. `openFor` establishes this payer context by setting `_openForUser = order.user`, and the base token-transfer path uses `_tokenPayer()` to select it.

The AlphaStake override bypasses that abstraction and passes `msg.sender` as the staker. Since the staking helper uses that argument as the `sourceAddress` for `transferStakeFrom`, the relayer's approved stake is transferred to the settler and subsequently converted into the order's escrow asset.

This allows a valid user-signed order to cause a relayer's approved stake to be debited while leaving the signed user's stake unchanged. The signature authenticates the order parameters but does not correct the incorrect source address selected by the override.

**Impact:**
A relayer that has approved the settler for stake transfers can lose stake when submitting a valid gasless AlphaStake order. The signed user's stake remains untouched, while the relayer's assets fund the order.

**Exploit Path:**
**Preconditions:** A valid signed gasless AlphaStake order is submitted by a relayer that has approved the settler and owns sufficient stake for the specified hotkey/netuid.

1. A user signs an AlphaStake `GaslessCrossChainOrder`; a relayer has approved the settler to transfer its relevant stake.

2. The relayer calls `openFor(order, signature, "")`; signature and nonce checks pass and `_openForUser` is set to the user.

3. TaoFullSettlerV2 nevertheless calls `unstakeAndMeasureProceeds` with `staker = msg.sender`, causing `transferStakeFrom` to debit the relayer.

4. The relayer's stake is unstaked, swapped into USDC, and recorded as the user's escrowed order input.

**Additional context:**

- Gasless AlphaStake opens normally fail because the relayer lacks the signed user's stake and allowance.
- A relayer with matching authorization can instead have its own stake consumed while the resulting order is attributed to the signed user.
- The defect is described as bypassing the shared payer abstraction used by the other input-collection branches.
- The resulting issue is framed as a direct loss or incorrect accounting when a relayer has sufficient stake and approval.
- A regression scenario with distinct signer and relayer accounts demonstrates that the wrong account is debited.
- The issue is also described as allowing relayer-funded escrow for a user-selected order, producing either denial of service or relayer loss.
- The issue is also characterized as changing the debited owner from the signer to the relayer whenever the relayer satisfies the precompile requirements.
- The report highlights that the user's stake approval and balance are never used by the AlphaStake branch.
- The report emphasizes that the fix is localized to the source argument passed to unstakeAndMeasureProceeds.
- The issue is also described as using the relayer's mapped coldkey, making ordinary gasless AlphaStake orders unusable.
- A relayer with sufficient stake and approval can have its stake consumed while the resulting value is credited to the user's order.
- Ordinary relayers generally lack the required stake approval, so gasless AlphaStake opens also fail as a denial of service.
- The incorrect payer selection also causes ordinary gasless AlphaStake orders to fail when the signed user has approved the settler but the relayer has not, while a relayer with approval can have stake consumed for another user's order.
- Also affects: `_transferInputTokens:~135-155`.
- Also impacts: Gasless AlphaStake input orders are unusable for ordinary relayers and may consume a relayer's stake if the relayer happens to satisfy the precompile's authorization and balance requirements.

**Recommendation:**
Replace the explicit `msg.sender` argument with `_tokenPayer()` in the AlphaStake branch.

```solidity
address payer = _tokenPayer();
uint256 produced = SubtensorStakingLib.unstakeAndMeasureProceeds(
    address(this), payer, subtensorData.delegatorHotkey,
    subtensorData.netuid, subtensorData.amount,
    orderData.inputAmountToSwapFrom
);
```

Also add a regression test covering `openFor` with an AlphaStake order, where the signed user and relayer are distinct and only the signed user has the required stake approval.

---

---

#### H-04: Blocklisted refund recipients can permanently lock escrowed USDC
**Location:** `FullSettlerV2:refund:389-437`  
**Severity:** High | **Confidence:** 98%

**Root Cause:**
The refund flow is intended to release the exact escrowed input and fee amount to the order's committed refund destination after the fill deadline, while avoiding a USDC blocklist failure when a distinct refund destination is blocked.

When refundTo equals the user and the user later becomes blocklisted, the fallback condition cannot select another address. The code then calls safeTransfer directly to the blocklisted user, causing the entire refund transaction to revert and preserving the Deposited state.

This creates a persistent fund-freezing condition: the user cannot change the order-bound recipient after opening, and the refunder cannot complete the refund until the external token issuer changes the blacklist state.

**Impact:**
An unfilled order's escrowed USDC can remain locked indefinitely when the user's address is blocklisted after order creation. Neither the user nor the authorized refunder can select a different recipient because refundTo and the order identity are already committed.

**Exploit Path:**
**Preconditions:** An unfilled USDC order has passed its fill deadline, and the user address is blocklisted; refundTo may equal the user, as permitted by order validation.

1. The user opens a USDC order with refundTo equal to the user's address, and the order remains Deposited.

2. The fill deadline passes without a destination fill, and USDC blocklists the user address.

3. REFUNDER_ROLE calls refund with the canonical OrderData.

4. The fallback is skipped because refundTo == user; safeTransfer to the blocklisted address reverts, leaving the escrow locked and the order Deposited.

**Additional context:**

- When both committed addresses are blacklisted, the single fallback condition is false and the transfer still targets a blocked address.

**Recommendation:**
Add a controlled alternative recipient for blocked users, such as an authorized recovery address supplied by the refunder and validated by governance or a user-signed authorization.

```solidity
address recipient = orderData.refundTo;
if (_usdcBlacklisted(orderData.inputToken, recipient)) {
    recipient = recoveryRecipient; // authenticated and non-blacklisted
}
IERC20(orderData.inputToken).safeTransfer(recipient, amount);
```

Alternatively, transfer the refund into a protocol-controlled claim escrow when the original recipient is blocked, allowing the user to claim after the blacklist is removed without losing ownership of the funds.

---

---

#### H-05: Refund blacklist fallback queries the user address instead of the input token
**Location:** `FullSettlerV2:refund:347-352`  
**Severity:** High | **Confidence:** 99%

**Root Cause:**
When an expired order's refund destination is blacklisted, the contract should fall back to the user only if the user itself is not blacklisted by the same input token. This ensures the fallback transfer remains executable.

The second check uses the user address as the token contract:

```solidity
if (
    recipient != orderData.user && _usdcBlacklisted(orderData.inputToken, recipient)
        && !_usdcBlacklisted(orderData.user, orderData.user)
) {
    recipient = orderData.user;
}
```

For an EOA user, the malformed staticcall returns no data and is treated as not blacklisted. The code therefore redirects to a blacklisted user, and the subsequent token transfer reverts. The escrow remains locked until the external blacklist state changes or a separate recovery mechanism is introduced.

**Impact:**
Orders whose configured refund recipient and user are both blacklisted can become unrefundable. The refund transaction reverts after accounting changes are attempted, but the transaction rollback preserves the escrow in the contract with no alternate permissionless recovery path.

**Exploit Path:**
**Preconditions:** The input token implements a blacklist, both orderData.refundTo and orderData.user are blacklisted when REFUNDER_ROLE attempts the expired-order refund, and refundTo differs from user.

1. A user opens an order with refundTo set to address A and user set to address B.

2. The token blacklists both A and B before the order expires.

3. REFUNDER_ROLE calls refund; the check on inputToken correctly detects A as blacklisted, but the user check calls address B as though it were the token contract.

4. refund selects B and safeTransfer reverts because B is blacklisted, leaving the escrowed funds unavailable.

**Recommendation:**
Correct the token argument in the fallback check.

```solidity
if (
    recipient != orderData.user
        && _usdcBlacklisted(orderData.inputToken, recipient)
        && !_usdcBlacklisted(orderData.inputToken, orderData.user)
) {
    recipient = orderData.user;
}
```

Also add an explicitly authorized recovery mechanism for the case where both refund destinations are blacklisted, using a safe non-blacklisted recipient and preserving the order's accounting invariants.

---

---

#### H-06: Origin refund does not cancel a still-valid destination fill
**Location:** `FullSettlerV2:refund:388-430`  
**Severity:** High | **Confidence:** 96%

**Root Cause:**
The intended behavior is that an order can be refunded only when it is no longer fillable anywhere, and a destination fill must be mutually exclusive with that refund.

The actual behavior uses independent local timestamps and independent fill records. refund can complete on the origin after its local deadline and sees no local fill record, while fill can still complete on the destination before that chain's local deadline. The origin's Refunded status is never consulted by the destination settler.

This permits a valid destination fill after the escrow has already been returned. The two state machines therefore do not enforce the required one-of-refund-or-fill invariant.

**Impact:**
The user can receive the origin escrow refund while a solver or authorized filler also executes the destination leg. The destination output is then paid without the corresponding origin escrow remaining available for settlement, creating potentially full-order value exposure.

**Exploit Path:**
**Preconditions:** A cross-chain order is still below its fill deadline on the destination while the origin is at or beyond that deadline. An authorized refunder executes refund before the destination fill.

1. A user opens a cross-chain order whose fillDeadline is T, and the origin escrow is credited.

2. The origin reaches T first; refund verifies its local timestamp and empty local fillRecords, then returns the escrow and sets orderStatus to Refunded.

3. The destination remains before T and has no destination fill record, because no cancellation was propagated.

4. A solver calls destination fill before the destination reaches T, causing the recipient to receive the output despite the origin refund.

**Additional context:**

- The race is explicitly tied to independent timestamp progression: the origin can reach fillDeadline while the destination remains before its own effective execution cutoff.
- Refund can complete after the origin deadline while the destination remains within its local fill window.
- A conservative safety margin can reduce the race, but a destination-confirmed cancellation state is the stronger fix.
- The result can leave solver repayment liability without corresponding escrow after both refund and fill succeed.

**Recommendation:**
Add a destination-verifiable cancellation state and require fill to reject canceled orders.

```solidity
mapping(bytes32 => bool) public canceled;

function fill(...) external {
    require(!canceled[orderId], FullSettler__InvalidOrderStatus());
    // existing fill logic
}
```

The origin refund path must send a trusted cancellation message to the destination before releasing funds, or use a finalized challenge/safety period before allowing the refund. A simple origin-only boolean cannot protect the destination chain.

---

---

#### H-07: Bridged escrow is not reserved for outstanding refunds
**Location:** `FullSettlerV2:refund:approximately 350-390`  
**Severity:** High | **Confidence:** 97%

**Root Cause:**
The intended accounting model must keep every deposited order's principal and fee backed until the order is either filled or refunded. Bridging should therefore consume only liquidity that is no longer subject to an origin-side refund.

The actual implementation uses aggregate balanceEscrowed and balanceInFees counters. sendFundsToSettlementChain() decrements those counters and transfers tokens away without reserving the balances associated with still-open orders. refund() later decrements the same counters and transfers tokens locally, even though the relevant tokens may already reside on the settlement chain.

This creates a lifecycle-dependent insolvency or revert condition. A valid order can remain Deposited and become eligible for refund while its backing has already been removed from the contract that implements refund(), preventing the user from recovering the recorded funds.

**Impact:**
A normally bridged but subsequently unfilled order can become unrefundable on the origin chain, locking the user's protocol-tracked principal and fee liability in the settlement-chain flow.

**Exploit Path:**
**Preconditions:** A cross-chain order remains Deposited past its fill deadline, and normal bridging removes its escrow before the refund is processed.

1. A user calls open() for a cross-chain order; the settler credits the net input to balanceEscrowed and the fee to balanceInFees.

2. Before expiry, the authorized bridger calls sendFundsToSettlementChain() for amounts that include this order; both counters decrease and the tokens leave the origin settler.

3. The order is not filled before fillDeadline, so it remains Deposited and becomes refundable.

4. refund() attempts to debit the already-reduced counters and locally safeTransfer the principal plus fee; the call reverts when the required local accounting or balance is unavailable.

**Additional context:**

- The bridge can leave an order in Deposited status while its origin-side tokens have already been transferred, causing refund ownership tracking to fail.
- The inconsistency is explicitly between aggregate accounting counters and actual token liquidity, even when the order remains refundable according to orderStatus.
- The accounting failure can consume liquidity belonging to newer local orders when a bridged order is refunded against replenished aggregate balances.
- The cross-chain refund branch can underflow after bridging, leaving the order unrefunded while its actual funds reside on the settlement chain.
- A bridged order can later underflow or fail during origin refund because RootSettler only pays solver claims and has no user-refund path.
- The origin refund may consume another user's local escrow or revert because it has no per-order bridged-state check.
- The fee component can independently cause refund underflow after pooled protocol fees are bridged.
- The issue applies specifically to pooled fee activity and can make otherwise refundable orders revert.
- Aggregate principal counters can be reduced without updating any order state, removing backing from still-Deposited orders.
- A bridge batch can consume liabilities of orders that remain refundable even when the batch itself succeeds.
- Cross-chain escrow can be bridged before an order reaches its refund deadline, leaving the origin-side refund path without the required funds.
- Pooled payment and fee counters can underflow or cause refunds to consume unrelated users' escrow when particular orders have already been bridged.
- An unsuccessful OFT delivery can leave an order in Deposited state, after which aggregate bridging can remove the backing needed for its refund.
- Also affects: `FullSettlerV2:refund`.
- Also affects: `FullSettlerV2:sendFundsToSettlementChain`.
- Also affects: `sendFundsToSettlementChain:~290-330, ~350-390`.
- Also impacts: An expired, unfilled order can become permanently unrefundable, or its refund can be paid from other users' escrow until the aggregate counter is exhausted. The accounting counters no longer represent the per-order liabilities after an active order's principal is included in a bridge batch.

**Recommendation:**
Maintain per-order reserved balances and bridge only unreserved liquidity:

```solidity
uint256 public reservedRefunds;

// On cross-chain open:
reservedRefunds += inputAmount + earnedProtocolFee;

// Bridge only balanceEscrowed - reservedRefunds.
```

A stronger fix is to mark an order as settled/bridgeable individually and decrement its refund liability only after a verified fill, rather than treating aggregate bridged funds as removable from all deposited orders.

---

---

#### H-08: Blacklisting the escrow-holding settler freezes escrow movement
**Location:** `FullSettlerV2:refund:~340-~375; FullSettlerV2:sendFundsToSettlementChain:~250-~270`  
**Severity:** High | **Confidence:** 96%

**Root Cause:**
The intended behavior is that recorded escrow remains movable after an external token account restriction affects a recipient. Refunds should return each user's escrow, while bridgers should be able to transfer cross-chain settlement funds from the escrow holder.

The actual implementation requires the settler itself to remain an authorized USDC sender. `refund` directly invokes `safeTransfer` from the settler, and `_bridgeFundsToSettlementChain` either approves the adapter or relies on the adapter pulling from the settler. USDC blacklist restrictions apply to the sender as well as the recipient, so changing the refund recipient does not address a blacklisted settler.

This creates a protocol-wide custody freeze for escrow already held by the affected contract. Users cannot obtain refunds and the settlement process cannot progress for those funds until the token issuer reverses the restriction or an independently implemented recovery path is used.

**Impact:**
All outstanding escrow held by a blacklisted settler can become temporarily or permanently unavailable for both refunds and settlement bridging. The affected users' funds remain represented in protocol accounting but cannot move through the normal withdrawal or settlement paths.

**Exploit Path:**
**Preconditions:** The settler holds outstanding USDC escrow, and the USDC issuer's blacklist currently prevents transfers or approvals involving the settler contract address.

1. Users open cross-chain orders, and the settler records their net USDC in `balanceEscrowed` while holding the tokens.

2. The USDC issuer adds the settler contract address to its blacklist.

3. An authorized refunder calls `refund`; the accounting changes are attempted, but `safeTransfer` from the blacklisted settler reverts.

4. A bridger similarly cannot approve or allow the Stargate adapter to pull the escrow, so refunds and settlement remain unavailable until blacklist removal or external recovery.

**Recommendation:**
Implement a governance-controlled migration/recovery path that uses a preconfigured alternate escrow contract and explicitly migrates order accounting:

```solidity
function migrateEscrow(
    bytes32[] calldata orderIds,
    address newSettler
) external onlyRole(DEFAULT_ADMIN_ROLE) {
    require(newSettler != address(0), "invalid settler");
    // Validate each order, transfer its tracked amount, and mark it migrated.
    // The new settler must assume the corresponding refund obligations.
}
```

A second mitigation is operational rather than purely local: keep escrow in a dedicated custody contract with an independently managed recovery path, rather than relying on the same contract address for all token transfers.

---

---

#### H-09: Permissionless Gamma deposit occupation can strand already-bridged order escrow
**Location:** `GammaMintLib:_preflight / FullSettlerV2:sendFundsToSettlementChain / FullSettlerV2:refund: approximately 143-162, 276-294, 397-430`  
**Severity:** High | **Confidence:** 86%

**Root Cause:**
A GammaMint order should either reserve its destination deposit state when opened or retain a guaranteed refund reserve until the destination operation succeeds. The order must remain recoverable even if the destination runtime later rejects creation or transfer of the committed deposit.

Instead, opening accepts any nonzero deposit hotkey, including an unoccupied key. A later permissionless Gamma operation can occupy that key for another coldkey, after which `GammaMintLib` correctly rejects the ownership mismatch and the fill reverts. The order remains `Deposited`.

Because cross-chain bridging operates on aggregate balances and does not reserve each still-open order, the affected escrow can already have left the origin contract when `refund` runs. The refund path then reverts and RootSettler has no user-facing recovery route for those funds.

**Impact:**
An attacker can make selected GammaMint orders unfillable before the normal bridge operation. If the order's escrow is then bridged, the origin refund path can no longer transfer the user's funds, while RootSettler exposes no user-refund mechanism for that escrow.

**Exploit Path:**
**Preconditions:** A cross-chain GammaMint order uses a destination deposit hotkey that is not already owned by the committed recipient. The normal `BRIDGER_ROLE` operation bridges the order's aggregate escrow before its refund is processed.

1. The user opens a cross-chain GammaMint order with `subtensorData.operationType == GammaMint`, a valid recipient, and an unoccupied `depositHotkey`.

2. The attacker occupies that hotkey for a different coldkey through the permissionless Gamma deposit/transfer functionality.

3. The solver calls `fill`; `transferGamma` cannot use the committed destination deposit and `GammaMintLib` reverts on the owner check.

4. The authorized bridge sends the aggregate escrow to RootSettler, then the post-deadline `refund` fails because the origin contract no longer holds the order's backing.

**Recommendation:**
Reserve the destination deposit at order creation, or reject orders unless the intended recipient already owns a compatible deposit:

```solidity
(bool exists, bytes32 owner,,,) = gamma.getGammaDeposit(netuid, depositHotkey);
require(!exists || owner == recipientColdkey, FullSettler__InvalidCall());
// Record a reservation keyed by (netuid, depositHotkey, recipientColdkey).
```

Retain a per-order refund reserve when bridging and add a settlement-side refund operation:

```solidity
bridgedRefundReserve[orderId] = orderData.inputAmount + orderFee[orderId];
// Refund consumes this reserve even after aggregate payment funds are bridged.
```

---

---

#### H-10: Peer removal invalidates open delivery orders without refund reservation
**Location:** `TaoFullSettlerV2:_sendVaultOft:approximately 256-266`  
**Severity:** High | **Confidence:** 87%

**Root Cause:**
The intended behavior is that an order validly opened under a configured destination route remains fillable for its committed lifetime, or can be refunded if configuration changes make delivery impossible. Dynamic infrastructure changes should not silently invalidate the only recovery path for existing orders.

The actual delivery code reads the current peer at fill time:

```solidity
address vault = order.outputToken;
require(_isWstVault(vault), FullSettler__InvalidCall());
require(IOAppCore(vault).peers(order.deliveryEid) != bytes32(0), FullSettler__InvalidCall());
```

The order stores no peer snapshot and no migration state. Removing the peer makes fill revert while the order stays Deposited. Aggregate bridging can then move the escrow before refund, and refund has no per-order reservation or cross-chain recovery path.

**Impact:**
Routine removal or migration of an OFT peer can strand already-open orders. If their pooled escrow is bridged before expiration, users may lose access to the escrow because the source order cannot be filled and the local refund path no longer has backing.

**Exploit Path:**
**Preconditions:** A valid delivery order is opened while the vault peer for its deliveryEid is nonzero, then that peer is removed or unset before the order is filled. A normal aggregate bridge consumes funds before the expired order is refunded.

1. A user opens a slow-buy order while IOAppCore(vault).peers(deliveryEid) is nonzero.

2. The vault is migrated and the old peer is removed; a fill now reverts at the dynamic peer check, so the order remains Deposited.

3. BRIDGER_ROLE performs a normal aggregate bridge and reduces balanceEscrowed and balanceInFees without reserving this order's backing.

4. After fillDeadline, refund attempts to deduct and transfer the escrow, but the origin balances or token holdings are insufficient, so the refund reverts and the user's order remains unrecoverable.

**Additional context:**

- Peer removal can leave an order Deposited even though its originally valid route is no longer available, making the order dependent on the refund path.

**Recommendation:**
Prevent configuration changes from invalidating existing orders by storing the peer used at open and validating against that snapshot or retaining the old peer until all affected orders resolve:

```solidity
mapping(bytes32 => bytes32) public orderPeer;

// during open
orderPeer[orderId] = IOAppCore(input.outputToken).peers(input.deliveryEid);
require(orderPeer[orderId] != bytes32(0));

// during fill
require(IOAppCore(order.outputToken).peers(order.deliveryEid) == orderPeer[orderId]);
```

More importantly, reserve escrow per open order and bridge only unreserved funds. If a peer must be removed, mark its open orders refundable and preserve their reservations rather than leaving them in Deposited state.

---

---

#### H-11: Permissionless Gamma deposit-capacity exhaustion can strand bridged escrow
**Location:** `GammaMintLib:_transferAndMeasure:129-150`  
**Severity:** High | **Confidence:** 82%

**Root Cause:**
A pending GammaMint order should retain the ability to create its committed recipient deposit throughout its validity period. Deposit capacity is finite, so accepting an order without reserving capacity allows unrelated deposits to invalidate the destination operation.

The current code accepts a missing destination deposit and does not account for the recipient's remaining capacity. When the later `transferGamma` call attempts to create the deposit after capacity has been exhausted, the runtime rejects the call and the fill reverts. No terminal fill state is recorded.

The order can nevertheless be included in aggregate cross-chain bridging. Once its backing leaves the origin settler, the later refund path cannot transfer the user's funds, and RootSettler's solver-only claim mechanism does not recover them.

**Impact:**
Targeted GammaMint orders can be made unfillable by exhausting the recipient's finite deposit capacity. If their aggregate escrow is bridged before expiry, the origin refund path can fail and there is no automatic RootSettler user-refund path.

**Exploit Path:**
**Preconditions:** A GammaMint order requires creation of a destination deposit for a coldkey whose Gamma deposit capacity can be exhausted. The normal bridger moves the aggregate escrow before the order is refunded.

1. The user opens a GammaMint order with a valid but not-yet-created destination deposit.

2. The attacker fills the recipient coldkey's available Gamma deposit slots with unrelated deposits.

3. The solver calls `TaoFullSettlerV2._mintGamma`; `GammaMintLib._transferAndMeasure` reaches `transferGamma`, which fails because the recipient has no capacity for the new deposit.

4. The bridge moves the order's aggregate escrow, and the later `refund` reverts because the order's backing is no longer local.

**Additional context:**

- The race can occur after destination validation but before the final transfer, causing an otherwise valid fill to revert when the recipient reaches the runtime's deposit limit.
- The transfer path explicitly forwards the minted amount before checking the resulting deposit, so capacity exhaustion prevents the destination deposit from being created and blocks gamma delivery.

**Recommendation:**
Reserve capacity at order creation and consume the reservation only on a successful destination transfer:

```solidity
bytes32 key = keccak256(abi.encode(netuid, recipientColdkey, depositHotkey));
require(!depositReservation[key], FullSettler__InvalidCall());
depositReservation[key] = true;
```

Release the reservation on every terminal path:

```solidity
// after successful transfer or successful refund
 delete depositReservation[key];
```

---

---

#### H-12: Single-winner dispute resolution pays out both bonds
**Location:** `RootSettler:resolveDispute:357-399`  
**Severity:** High | **Confidence:** 99%

**Root Cause:**
The dispute mechanism is intended to hold one proposer bond and one disputer bond, return the winning party's bond, and transfer the losing party's bond to treasuryAmount.

The implementation aggregates both deposits into currentBondAmount but only handles treasury transfer in the BOTH_WRONG branch. In either single-winner branch, currentBondAmount remains two bonds, so the winner is later paid both deposits.

This is a direct accounting defect in a normal dispute-resolution workflow. It does not require a malicious administrator; the ordinary resolution operation exposes the protocol's failure to distinguish the winning and losing bonds.

**Impact:**
Each single-winner dispute can transfer the losing party's bond to the winner and deprive the protocol treasury of that amount. Repeated disputes can cause cumulative protocol-level losses and invalidate the intended bond-conservation invariant.

**Exploit Path:**
**Preconditions:** A proposal is disputed and resolveDispute selects either the original bundle or the dispute bundle as the winning bundle.

1. Proposer A calls proposeRootBundle and deposits 1,000 USDC; currentBondAmount becomes 1,000 USDC.

2. Disputer D calls createDisputeRootBundle and deposits another 1,000 USDC; currentBondAmount becomes 2,000 USDC.

3. The authorized resolver calls resolveDispute with the original repayment root; the dispute is marked lost, but currentBondAmount remains 2,000 USDC and treasuryAmount remains zero.

4. After liveness, A calls withdrawFunds and receives 2,000 USDC instead of one bond, consuming D's slashed bond as well.

**Additional context:**

- The losing bond remains refundable after either original-wins or dispute-wins resolution, allowing the eventual winner to receive both deposits.
- The original-wins branch specifically pays the original proposer both bonds because only dispute status changes and no treasury credit or currentBondAmount reduction occurs.
- The original-wins path can be fixed by retaining the proposer's bond and crediting exactly one disputer bond to treasury.
- The original-wins path misattributes the disputer's escrowed funds during later withdrawFunds or proposal rollover operations.
- The original-wins path can be represented with separate proposerBond and disputeBond liabilities, with the disputer bond slashed and the proposer bond retained.
- The lost-dispute flow can refund the combined amount to the original proposer during the next proposal rollover, while treasuryAmount remains unchanged.
- When the dispute root wins, the challenger becomes the active proposer and can withdraw the original proposer's bond because no branch removes or separately settles that bond.
- The same aggregate-accounting flaw can also refund both bonds to the original proposer when the dispute loses rather than only to a successful disputer.
- The next normal proposal can transfer the combined balance to the active proposer, making the misattribution observable during proposal replacement.
- The missing split affects treasury accounting as well as withdrawal ownership because the losing bond is not credited to treasury in single-winner outcomes.
- Both DISPUTE_LOST and DISPUTE_WON branches retain the combined balance, so the defect is symmetric regardless of which side wins.
- The flaw can be avoided more robustly by retaining the actual proposer and disputer bond amounts rather than assuming both equal the mutable current bond amount.
- The invariant is ownership preservation: only the winning side's own bond should remain refundable, while the losing side's bond must follow the documented slash policy.
- The same aggregate-balance error causes the winner to receive 2 * bondAmount and leaves no treasury slash regardless of which dispute branch wins.
- The original-wins branch specifically pays the disputer's losing bond to the original proposer through withdrawFunds or proposal replacement.
- The original-wins path leaves currentBondAmount doubled, so the protocol's bond invariant remains broken even when the original root is correctly selected.
- The original proposer can receive the disputer's bond through both withdrawal and subsequent proposal replacement unless the active bond is isolated.
- The defect affects both original-root wins and dispute-root wins, regardless of which party becomes the active proposer.
- Separate proposerBond and disputeBond fields provide an invariant-preserving alternative to correcting the aggregate balance branch by branch.
- Also affects: `RootSettler`.
- Also affects: `RootSettler:createDisputeRootBundle`.
- Also impacts: A challenger whose valid alternative root wins can withdraw the original proposer's bond in addition to its own bond. The excess transfer is direct protocol accounting loss and can be repeated for each valid winning dispute.
- Also impacts: The bond belonging to the losing side is paid through the winner's withdrawal path rather than being separately refunded, slashed, or transferred according to an explicit resolution rule.
- Also impacts: For every dispute resolved in favor of one proposal, one bond remains mixed into currentBondAmount and is withdrawable by the winning proposer. At the default configuration this misroutes approximately 1,000 USDC per resolved dispute and causes treasury accounting to understate slashed bonds.

**Recommendation:**
Normalize currentBondAmount and treasuryAmount in both single-winner branches.

```solidity
uint256 slashed = currentBondAmount - bondAmount;
treasuryAmount += slashed;
currentBondAmount = bondAmount;
```

For the dispute-wins branch, assign disputeRootBundle as the active bundle only after applying the same bond split. Add invariant tests covering original wins, dispute wins, and BOTH_WRONG outcomes.

---

---

#### H-13: Refunds remain locally payable after cross-chain escrow has been bridged
**Location:** `FullSettlerV2:refund:271-304`  
**Severity:** High | **Confidence:** 99%

**Root Cause:**
The escrow system is intended to ensure that every deposited order is backed by a corresponding token balance and that a refund is paid from the custody location holding that order's funds.

The bridge operation deducts funds from aggregate origin balances but leaves each order in Deposited status. When the order later expires, refund assumes its funds remain in the origin contract, decrements the aggregate balances again, and transfers tokens locally. The function has no per-order check that the funds were already bridged.

As a result, the refund either consumes another user's local escrow or reverts due to insufficient aggregate balance. In both cases, the bridged order's local refund accounting is incorrect and the origin contract no longer preserves solvency for remaining users.

**Impact:**
An expired, unfilled order whose funds were already bridged can be refunded from unrelated users' local escrow. If insufficient local escrow remains, the refund reverts and the user's entitlement is frozen. The origin settler's accounting and actual token custody diverge.

**Exploit Path:**
**Preconditions:** A cross-chain order remains Deposited after its funds have been included in a bridge transfer, and its fill deadline later expires without a destination fill.

1. User 1 opens a cross-chain order for 10,000 USDC; balanceEscrowed becomes 10,000 USDC and the order is Deposited.

2. BRIDGER_ROLE calls sendFundsToSettlementChain for that payment; the tokens leave the origin contract and balanceEscrowed becomes zero, but the order remains Deposited.

3. User 2 opens another 10,000 USDC order, making balanceEscrowed equal to 10,000 USDC.

4. User 1's order expires and REFUNDER_ROLE calls refund; the function transfers User 2's 10,000 USDC to User 1, or reverts if no replacement escrow exists.

**Additional context:**

- A bridged refund can consume escrow deposited by newer users, or revert when the aggregate balance is insufficient.
- The cross-chain refund branch can underflow after a normal bridge, leaving the order unrefunded while its tokens are held by the settlement-side system.

**Recommendation:**
Add per-order bridge state and prevent the origin refund path from handling bridged orders.

```solidity
mapping(bytes32 => bool) public orderBridged;

// When selecting orders for a bridge bundle:
orderBridged[orderId] = true;

// In refund:
require(!orderBridged[orderId], FullSettler__FundsAlreadyBridged());
```

Then implement a RootSettler-side refund or recovery flow that records the bridged order's liability and pays the user only from funds held on the settlement chain.

---

---

#### H-14: Bridging pooled fees can make later cross-chain refunds revert
**Location:** `FullSettlerV2:refund:286-304`  
**Severity:** High | **Confidence:** 99%

**Root Cause:**
The intended behavior is for an expired, unfilled cross-chain order to remain refundable regardless of unrelated fee-pool activity. Global fee bridging should not consume accounting capacity needed to finalize an individual user's refund.

The actual implementation uses a pooled balance for both purposes. sendFundsToSettlementChain() decreases `balanceInFees` globally, while refund() later decreases the same balance using the order's historical `orderFee` without checking whether that amount is still present:

```solidity
balanceEscrowed -= orderData.inputAmount;
balanceInFees -= feeAmount;
uint256 amount = orderData.inputAmount + feeAmount;
IERC20(orderData.inputToken).safeTransfer(recipient, amount);
```

Once the global fee balance has been bridged, the subtraction can underflow and revert. Since the entire transaction rolls back, the order remains deposited and the escrow cannot be released through refund().

**Impact:**
Expired cross-chain orders can become unrefundable after fee liquidity is bridged. The principal remains recorded as escrowed but the refund transaction reverts, creating a potentially long-term freeze of user funds.

**Exploit Path:**
**Preconditions:** A cross-chain order has a nonzero orderFee, and normal fee bridging reduces the global balanceInFees below that historical fee before the order is refunded.

1. A cross-chain order is opened with 950 USDC principal and a 50 USDC protocol fee; balanceInFees becomes 50 USDC.

2. BRIDGER_ROLE calls sendFundsToSettlementChain() for the 50 USDC fee, reducing balanceInFees to zero.

3. The order reaches its fill deadline without a destination fill, and REFUNDER_ROLE calls refund(orderData).

4. refund() executes `balanceInFees -= 50 USDC`, reverts on underflow, and leaves the user's 950 USDC escrow locked.

**Recommendation:**
Reserve fee amounts per outstanding order and bridge only the unreserved fee balance:

```solidity
uint256 reservedFees;
uint256 freeFees = balanceInFees - reservedFees;
require(feeAmount <= freeFees, FullSettler__InsufficientFeeBalance());
balanceInFees -= feeAmount;
```

At refund time, release the order's reservation and transfer only the locally held amount. Do not decrement a global fee balance for a fee that was already bridged.

---

---

#### H-15: Failed OFT fill can lose refund backing through aggregate bridging
**Location:** `TaoFullSettlerV2:_sendVaultOft:approximately 220-267`  
**Severity:** High | **Confidence:** 80%

**Root Cause:**
The intended behavior is that every valid opened order remains fully refundable until it is successfully filled or otherwise resolved. Aggregate settlement transfers must not consume liquidity reserved for still-Deposited orders.

The destination route can fail before completion because it pulls vault tokens and immediately calls send without configuring an approval-requiring implementation:

```solidity
IERC20(vault).safeTransferFrom(solver, address(this), order.outputAmount);
IOFT(vault).send{value: fee.nativeFee}(sendParam, fee, solver);
```

At the same time, sendFundsToSettlementChain decrements only balanceEscrowed and balanceInFees. Once those global counters or the actual local token balance no longer cover the order, refund reverts even though the order remains Deposited. The bridged amount is accounted for solver payment liquidity rather than for user recovery.

**Impact:**
Under an approval-requiring OFT configuration, an otherwise valid order can remain permanently Deposited and unfilled. If normal aggregate bridging occurs before its deadline, the origin-side refund can become impossible, leaving the user without the escrowed amount and without a RootSettler claim path.

**Exploit Path:**
**Preconditions:** The configured vault/OFT send implementation requires an allowance that _sendVaultOft does not set, and the resulting fill reverts. A normal BRIDGER_ROLE aggregate bridge occurs before the order's refund is processed.

1. A user opens a valid slow-buy order and the solver calls fill against an approval-requiring vault OFT.

2. _sendVaultOft transfers the solver's vault tokens but IOFT.send reverts because no required allowance was set; the transaction rolls back and the order remains Deposited.

3. Before the deadline, BRIDGER_ROLE calls sendFundsToSettlementChain for an aggregate amount that includes the order's escrow, reducing balanceEscrowed and balanceInFees.

4. After expiry, refund attempts to subtract and transfer the order's principal plus fee, but the aggregate accounting or local token balance is insufficient, so refund reverts and the user cannot recover the escrow.

**Recommendation:**
Reserve each order's escrow and bridge only the unreserved balance:

```solidity
uint256 public reservedEscrow;

function sendFundsToSettlementChain(...) external onlyRole(BRIDGER_ROLE) {
    require(paymentAmount <= balanceEscrowed - reservedEscrow);
    balanceEscrowed -= paymentAmount;
    // bridge only unreserved funds
}
```

For the OFT path, configure the correct spender before sending when the implementation requires approval:

```solidity
if (IOFT(vault).approvalRequired()) {
    IERC20(IOFT(vault).token()).forceApprove(vault, order.outputAmount);
}
IOFT(vault).send{value: fee.nativeFee}(sendParam, fee, solver);
if (IOFT(vault).approvalRequired()) {
    IERC20(IOFT(vault).token()).forceApprove(vault, 0);
}
```

---

---

#### H-16: Cross-chain refund and fill use unsynchronized deadline state
**Location:** `FullSettlerV2:refund:395-408`  
**Severity:** High | **Confidence:** 94%

**Root Cause:**
The intended behavior is that an order is refunded only after it is impossible for the destination leg to execute. A cross-chain system must account for independent timestamp progression and the fact that destination fill state is not immediately visible on the origin chain.

The actual refund path accepts an order when the origin timestamp reaches `fillDeadline` and the origin-local fill record is empty. The destination path independently accepts the order while its own timestamp is below the same deadline. Cross-chain fills do not populate the origin's `fillRecords`, so the refund check cannot detect a destination fill that has not yet occurred.

This creates a race in which both refund and fill can succeed. The user receives the escrow refund while the solver still delivers the destination output, leaving the solver or protocol to absorb the resulting shortfall.

**Impact:**
The user can receive the origin escrow refund and the destination output for one cross-chain order. The solver or settlement system can then bear the destination output without corresponding origin escrow, causing loss of the order's settlement value.

**Exploit Path:**
**Preconditions:** A cross-chain order is near its deadline, the origin timestamp reaches the deadline before the destination timestamp, and the authorized refund operation executes before the destination deadline.

1. Open a cross-chain order with a valid future `fillDeadline`; the order is recorded as `Deposited` on the origin.

2. The origin chain reaches the deadline while the destination chain remains just below that timestamp.

3. The authorized refunder calls `refund`; origin-local `fillRecords[orderId]` is empty, so escrow is returned to the refund recipient.

4. Before the destination deadline, a solver calls destination `fill`, which passes its local timestamp and fill-record checks and pays the recipient.

**Additional context:**

- The issue is also expressed as a violation of a globally consistent terminal state: every accepted destination fill must remain backed by unreleased origin escrow.

**Recommendation:**
Use a conservative refund deadline that includes a cross-chain safety margin:

```solidity
require(
    block.timestamp >= uint256(orderData.fillDeadline) + REFUND_SAFETY_MARGIN,
    FullSettler__DeadlineNotPassed()
);
```

A stronger fix is to maintain a destination-confirmed cancellation/refund state and require `fill` to reject orders whose cancellation has been finalized before releasing destination output.

---

---

#### H-17: Original-wins dispute resolution fails to separate the slashed bond
**Location:** `RootSettler.sol:resolveDispute:368-380`  
**Severity:** High | **Confidence:** 98%

**Root Cause:**
The intended behavior is for the proposer to recover only the proposer's bond when the original root wins, while the disputer's bond is slashed into the protocol treasury. When the dispute bundle wins, the winning disputer may receive the appropriate bond proceeds according to the dispute rules.

The implementation aggregates both deposits into currentBondAmount but does not split them during ORIGINAL_WINS resolution. The branch only updates the status:

```solidity
if (matchesOriginal) {
    rootBundleProposals[bundleId].disputeStatus = Dispute.DISPUTE_LOST;
} else if (matchesDispute) {
    rootBundleProposals[bundleId] = disputeRootBundle;
    rootBundleProposals[bundleId].challengePeriodEndTimestamp = 0;
}
```

Because currentBondAmount remains equal to two bonds, withdrawFunds later transfers the full amount to the original proposer. The slashed disputer bond is neither represented in treasuryAmount nor otherwise prevented from being withdrawn by the proposer.

**Impact:**
For every dispute resolved in favor of the original proposal, the original proposer can receive the disputer's bond as well as their own. The protocol loses the slashed bond amount, and treasury accounting understates the funds that should have been retained.

**Exploit Path:**
**Preconditions:** A valid proposal is disputed, the disputer deposits the required bond, and the trusted dispute resolver selects the original proposal as the correct bundle.

1. With bondAmount = 1,000 USDC, the proposer deposits 1,000 USDC and currentBondAmount becomes 1,000 USDC.

2. A disputer deposits another 1,000 USDC; createDisputeRootBundle increments currentBondAmount to 2,000 USDC.

3. resolveDispute receives a correct bundle matching the original proposal and leaves currentBondAmount at 2,000 USDC.

4. After liveness, the proposer calls withdrawFunds and receives 2,000 USDC, while the protocol treasury receives none of the disputer's 1,000 USDC bond.

**Recommendation:**
Adjust only the original-wins branch:

```solidity
if (matchesOriginal) {
    treasuryAmount += bondAmount;
    currentBondAmount = bondAmount;
    rootBundleProposals[bundleId].disputeStatus = Dispute.DISPUTE_LOST;
}
```

Prefer explicit accounting for each participant:

```solidity
uint256 proposerBond = bondAmount;
uint256 disputerBond = bondAmount;
currentBondAmount = proposerBond;
treasuryAmount += disputerBond;
```

---

---

#### M-01: Signed swaps do not snapshot the delegator hotkey
**Location:** `TaoAlphaSwapV2:setDelegatorHotkey:approximately 408-414`  
**Severity:** Medium | **Confidence:** 91%

**Root Cause:**
The intended behavior is for a signed swapFor() operation to execute according to the parameters authorized by the user, including the staking destination for alpha-output routes.

The signature covers SwapInstructions, but the alpha-output implementation ignores any operation-specific hotkey and reads the mutable global delegatorHotkey during execution. A routine setDelegatorHotkey() call between signing and submission therefore changes where the output is staked without invalidating the signature.

This creates a parameter-snapshotting problem: a valid signed operation can complete with materially different staking exposure or fail solely because configuration changed after authorization.

**Impact:**
A previously authorized swap can stake the user's resulting alpha under a different hotkey than the one configured when the operation was prepared, changing the user's staking exposure or causing execution to fail after a routine configuration rotation.

**Exploit Path:**
**Preconditions:** A valid swapFor() signature for an alpha-output route remains pending while DEFAULT_ADMIN_ROLE changes delegatorHotkey before execution.

1. The user signs swapFor() for an Erc20ForAlpha route while the configured delegatorHotkey is A.

2. Before the relayer submits the signature, DEFAULT_ADMIN_ROLE calls setDelegatorHotkey(B).

3. The relayer submits the unchanged, valid signature; _erc20ForAlpha() reads the current global value B.

4. The resulting alpha is staked using B rather than the configuration the user observed when authorizing the operation, or the swap reverts if B cannot service the route.

**Recommendation:**
Add the effective hotkey to the signed instructions and use it in every affected route:

```solidity
// Add to SwapInstructions and SWAP_INSTRUCTIONS_TYPEHASH:
bytes32 delegatorHotkey;

// Use the signed value:
amountOut = SubtensorStakingLib.addStakeOnBehalf(
    address(this),
    s.delegatorHotkey,
    s.netuid,
    _recipientColdkey(s),
    nativeNet,
    Math.max(s.minAlphaOut, s.minAmountOut)
);
```

If the hotkey must remain governance-controlled, reject stale signatures by signing and checking a configuration version:

```solidity
require(s.configVersion == delegatorHotkeyVersion, TaoAlphaSwapV2__InvalidCall());
```

---

---

#### M-02: Wst fill builder emits non-compatible direct approve calls
**Location:** `WstFillCallBuilder:buildWstTaoCalls:buildWstAlphaCalls:140-160`  
**Severity:** Medium | **Confidence:** 94%

**Root Cause:**
The intended behavior is for the generated batch to prepare the executor's token allowance and then execute the swap and destination fill atomically. The approval step must therefore work with tokens that require an allowance to be cleared before it is replaced.

The builder instead emits a single direct nonzero approval:

```solidity
function _approve(address token, address spender, uint256 amount)
    internal pure returns (SolverExecutor.Call memory)
{
    return SolverExecutor.Call({
        target: token,
        value: 0,
        data: abi.encodeCall(IERC20.approve, (spender, amount))
    });
}
```

For a USDT-style token with an existing nonzero executor allowance, this call reverts. Since SolverExecutor requires every inner call to succeed, the swap, vault deposit, approval to the settler, and fill are all aborted. The failure is a real compatibility defect for any deployment using such a token.

**Impact:**
WstTAO and wstAlpha fill batches can become unusable whenever the executor already has a nonzero allowance for the configured swap router and the configured input token requires zero-first approval.

**Exploit Path:**
**Preconditions:** The configured input token rejects direct nonzero-to-nonzero allowance changes, and the SolverExecutor already has a nonzero allowance for the configured swap router.

1. An executor previously used for a wstTAO fill retains a nonzero allowance to the configured swap router for the configured input token.

2. A caller invokes buildWstTaoCalls or buildWstAlphaCalls, producing a batch whose approval call is approve(router, usdcAmount).

3. The solver invokes SolverExecutor.execute with that batch; the token rejects the direct nonzero-to-nonzero approval.

4. SolverExecutor reverts at the approval call, so no swap or destination fill occurs and the generated fill path is unavailable until allowance state is repaired.

**Recommendation:**
Use a zero-first approval sequence in the generated calls:

```solidity
function _approveZero(address token, address spender)
    internal pure returns (SolverExecutor.Call memory)
{
    return SolverExecutor.Call({
        target: token,
        value: 0,
        data: abi.encodeCall(IERC20.approve, (spender, 0))
    });
}
```

Insert the zero approval immediately before the existing nonzero approval. Alternatively, add an executor helper using SafeERC20.forceApprove so the reset-and-set behavior is handled in one call.

---

---

#### M-03: Fee changes invalidate resolution of already-opened orders
**Location:** `FullSettlerV2:resolve:140-150, resolveFor:115-125, open:95-105`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The intended behavior is that resolve and resolveFor describe the same canonical order that open deposited, regardless of later governance configuration changes. In particular, the fee applied at opening must remain the fee reflected in inputAmount and orderId.

The actual code applies the mutable protocolFeeBps again during resolution. open uses the rate at deposit time, while resolve and resolveFor use the rate at query time:

```solidity
if (protocolFeeBps != 0) {
    uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
    orderData.inputAmount -= fee;
}
bytes32 orderId = _orderId(orderData);
```

Because inputAmount is part of OrderData and therefore part of the order hash, a legitimate fee change produces a different resolved orderId. Destination fill validation rejects that data even though the original order is valid and funded.

**Impact:**
Orders opened before a protocol fee update can resolve to a different orderId and net input amount than the on-chain deposited order. Solvers using resolve or resolveFor may submit fills that fail the destination _orderId check, while the original escrow remains locked until refund.

**Exploit Path:**
**Preconditions:** An order must remain open across a protocolFeeBps update, and a solver or integrator must use resolve or resolveFor after the update to construct the fill data.

1. With protocolFeeBps = 500, a user opens an order whose gross input is 10,000; the stored canonical inputAmount is 9,500 and the orderId hashes that value.

2. The administrator legitimately changes protocolFeeBps to 1,000.

3. A solver calls resolve with the original order data; resolve computes a net inputAmount of 9,000 and a new orderId.

4. A fill using the resolved originData reverts at the destination because _orderId(order) is not the deposited orderId, leaving the original order unresolved until refund.

**Additional context:**

- Gasless resolveFor can return an identifier that does not match the identifier used by openFor after a protocol-fee change, disrupting relayers and settlement infrastructure.
- Also affects: `FullSettlerV2:resolveFor`.
- Also affects: `setProtocolFeeBps`.
- Also impacts: Existing orders can resolve to different order identifiers and minimum-received values after an administrative fee change. This creates inconsistent off-chain order identity and economic metadata, potentially causing fills or repayment processing to be based on stale or incorrect resolution data.

**Recommendation:**
Persist the fee snapshot or canonical net amount when opening and use it in resolution. For example, store a mapping keyed by the user/order inputs or expose canonical data from the Open event:

```solidity
mapping(bytes32 => uint256) public openedNetInput;

// During open, after computing orderId:
openedNetInput[orderId] = orderData.inputAmount;
```

Alternatively, remove the mutable fee deduction from resolve and require callers to use the canonical inputAmount emitted in Open:

```solidity
// resolve must not apply the current protocolFeeBps
orderData.inputAmount = canonicalOpenedAmount;
bytes32 orderId = _orderId(orderData);
```

---

---

#### M-04: Sub-rao Subtensor orders can become unrefundable after aggregate escrow bridging
**Location:** `FullSettlerV2:sendFundsToSettlementChain/refund:approximately 276-304, TaoFullSettlerV2:_collectNativeOutputAmount/_mintGamma:approximately 210-224`  
**Severity:** Medium | **Confidence:** 94%

**Root Cause:**
The intended behavior is that every accepted order remains either fillable before its deadline or refundable after the deadline. Subtensor native outputs must therefore be representable in the runtime's rao denomination, and escrow bridging must preserve the liability for every still-deposited order.

The actual validation accepts sub-rao native outputs. Destination execution later performs integer division by `1e9` and rejects the resulting zero amount, making the order deterministically unfillable. At the same time, aggregate bridging removes escrow without recording which deposited orders remain backed.

After expiry, the refund path still debits the individual order from the aggregate counters. If the bridge has already consumed the available balance, the refund reverts or relies on unrelated users' remaining funds, leaving the deposited order stuck and its escrow unavailable through the normal lifecycle.

**Impact:**
A validly accepted order can become permanently unable to complete or refund after normal aggregate bridging, stranding the user's escrow or requiring administrative recovery. The issue is a protocol-accounting and liveness failure affecting orders with sub-rao native outputs.

**Exploit Path:**
**Preconditions:** A deposited AlphaStake or GammaMint order has `0 < outputAmount < 1e9` wei, and the normal BRIDGER_ROLE workflow bridges aggregate escrow before the order is refunded.

1. Open a Subtensor AlphaStake or GammaMint order with `outputAmount = 1` wei and otherwise valid metadata.

2. The order is accepted and marked `Deposited`, but every fill reverts because `1 / 1e9 == 0` and the destination requires a nonzero rao amount.

3. The authorized bridger transfers aggregate escrow while the order remains deposited.

4. After the deadline, `refund` cannot safely debit and transfer the order's gross escrow from the reduced aggregate balance, so the user's funds remain stranded.

**Recommendation:**
Add a denomination-aware minimum during open validation:
```solidity
if (operationType == 1 || operationType == 3) {
    require(inputOrderData.outputAmount >= 1e9, FullSettler__InvalidAmount());
}
```

Alternatively, reject such values at the operation-specific fill validation boundary, but doing so during `open` is preferable because it prevents accepting an order that can never complete.

---

---

#### M-05: Live registry rotation can invalidate pending vault-delivery orders
**Location:** `TaoFullSettlerV2:_sendVaultOft:213-220`  
**Severity:** Medium | **Confidence:** 97%

**Root Cause:**
The intended behavior is for a delivery order to remain fillable using the output vault that was committed when the order was opened. The order identifier includes the selected outputToken, so later registry changes should not silently change the asset required for that order.

The actual completion path performs a fresh registry lookup. `_sendVaultOft` requires the committed token to satisfy `_isWstVault`, and `_isWstVault` requires the token to equal `vaultFor(i_netuid())` at fill time:

```solidity
address vault = order.outputToken;
require(_isWstVault(vault), FullSettler__InvalidCall());
...
return netuid != 0 && i_wstAlphaRegistry.vaultFor(netuid) == token;
```

A routine registry rotation therefore invalidates pending orders without changing their stored order data or providing an alternate fill path. This creates a temporal availability failure and forces affected users to wait for refund processing.

**Impact:**
Pending delivery orders can become unfillable after a routine vault migration. Users cannot receive the intended cross-chain vault asset during the fill window and must wait for refund eligibility.

**Exploit Path:**
**Preconditions:** A pending delivery order commits a wstAlpha vault that is valid at opening, and the registry is later rotated to a replacement vault before the order is filled.

1. A user opens a delivery order with `outputToken = vaultA`, where the registry currently returns `vaultA` for the relevant netuid.

2. Before the order is filled, the registry is updated so `vaultFor(netuid)` returns `vaultB`.

3. A solver calls `fill` with the original `originData` and order ID.

4. `_sendVaultOft` rejects `vaultA` through `_isWstVault`, so the order cannot be filled and remains refundable only after the deadline.

**Recommendation:**
Store and validate a per-order vault registration snapshot rather than requiring the address to remain the current registry entry.

```solidity
mapping(bytes32 => address) public orderVault;

// During open, after validating the selected vault:
orderVault[orderId] = inputOrderData.outputToken;

// During delivery:
require(orderVault[orderId] == order.outputToken, FullSettler__InvalidCall());
require(_isKnownVaultForOrder(order.outputToken), FullSettler__InvalidCall());
```

A simpler operational fix is to retain retired vaults as valid until all orders created under them have expired, while continuing to use the registry only for newly opened orders.

---

---

#### M-06: Direct WTAO fills for AlphaStake and GammaMint outputs always revert
**Location:** `TaoFullSettlerV2.sol:_collectNativeOutputAmount:210-224`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The direct fill path for Subtensor staking and gamma minting should accept either native TAO supplied as `msg.value` or WTAO supplied by the solver when the order's output token is the wrapped native token.

The current implementation only initializes the received amount from `msg.value`. It handles token-based funding only through the swap branch, which is skipped when `swapData` is empty:

```solidity
receivedNativeAmount = msg.value;
if (fillerData.length > 0) {
    require(msg.value == 0, FullSettler__InvalidAmount());
    _swapTokens(order, solver, fillerData);
    receivedNativeAmount = i_WETH.balanceOf(address(this)) - wtaoBefore;
    i_WETH.withdraw(receivedNativeAmount);
}
require(receivedNativeAmount == order.outputAmount, FullSettler__InvalidAmount());
```

As a result, a direct WTAO fill with zero native value always measures zero and reverts. The open-time validator does not prevent this combination, because WTAO is explicitly allowed for AlphaStake and GammaMint outputs.

**Impact:**
Valid AlphaStake and GammaMint intents requesting WTAO cannot be filled directly by solvers holding WTAO inventory. Solvers must instead use a swap filler path or native value, otherwise the order remains deposited until it can be refunded.

**Exploit Path:**
**Preconditions:** The order is an AlphaStake or GammaMint order with WTAO output and a positive amount; the solver attempts a direct fill with empty swap data and zero native value.

1. A user opens an AlphaStake order with `outputToken = address(i_WETH)` and `outputAmount = 10 ether`.

2. The solver approves `TaoFullSettlerV2` for 10 WTAO and calls `fill` with encoded `FillData` containing empty `swapData` and `msg.value = 0`.

3. `_executeFill` invokes `_collectNativeOutputAmount`; the function skips `_swapTokens` and records `receivedNativeAmount = 0`.

4. The zero amount fails the equality check against 10 WTAO, so the order is not filled.

**Additional context:**

- The issue is also described as a mismatch between the validator-approved output forms and the available fill routes, forcing solvers to use a router swap or causing order expiry.
- The issue is also shown to affect direct wrapped-native fulfillment for both AlphaStake and GammaMint through the same empty-fillerData path.
- The issue is also characterized as bypassing the base settler's direct wrapped-native handling, leaving the measured amount at zero.
- The issue is also characterized as increasing execution cost and potentially causing expiry when no suitable swap route exists.
- The failure is described as a supported-order settlement denial that occurs before the staking or gamma operation.
- The issue is specifically reachable for both AlphaStake and GammaMint orders whose swap data is empty.

**Recommendation:**
Before:
```solidity
    function _collectNativeOutputAmount(
        OrderData memory order,
        address solver,
        bytes memory fillerData
    ) private returns (uint256 receivedNativeAmount) {
        receivedNativeAmount = msg.value;
        if (fillerData.length > 0) {
            require(msg.value == 0, FullSettler__InvalidAmount());
            uint256 wtaoBefore = i_WETH.balanceOf(address(this));
            _swapTokens(order, solver, address(this), fillerData);
            receivedNativeAmount = i_WETH.balanceOf(address(this)) - wtaoBefore;
            i_WETH.withdraw(receivedNativeAmount);
        }
        require(receivedNativeAmount == order.outputAmount, FullSettler__InvalidAmount());
    }
```

After:
```solidity
    function _collectNativeOutputAmount(
        OrderData memory order,
        address solver,
        bytes memory fillerData
    ) private returns (uint256 receivedNativeAmount) {
        receivedNativeAmount = msg.value;
        if (fillerData.length == 0 && order.outputToken == address(i_WETH)) {
            require(msg.value == 0, FullSettler__InvalidAmount());
            IERC20(address(i_WETH)).safeTransferFrom(solver, address(this), order.outputAmount);
            i_WETH.withdraw(order.outputAmount);
            receivedNativeAmount = order.outputAmount;
        } else if (fillerData.length > 0) {
            require(msg.value == 0, FullSettler__InvalidAmount());
            uint256 wtaoBefore = i_WETH.balanceOf(address(this));
            _swapTokens(order, solver, address(this), fillerData);
            receivedNativeAmount = i_WETH.balanceOf(address(this)) - wtaoBefore;
            i_WETH.withdraw(receivedNativeAmount);
        }
        require(receivedNativeAmount == order.outputAmount, FullSettler__InvalidAmount());
    }
```

---

---

#### M-07: WST input redemption ignores minimum TAO output
**Location:** `TaoFullSettlerV2:_redeemWstToUsdc:247-271`  
**Severity:** Medium | **Confidence:** 86%

**Root Cause:**
The intended behavior is to redeem the user's vault shares only when the underlying TAO proceeds satisfy the user's slippage tolerance, then convert that TAO to the required USDC amount. The current open path does not provide a redemption-level minimum.

Both vault integrations explicitly disable their minimum checks:

```solidity
_nativeFrom = vault;
if (vault == address(i_wstTao)) {
    i_wstTao.redeem(units, address(this), 0, 0);
} else {
    require(!IWstAlpha(vault).taoRecoveryMode(), FullSettler__InvalidCall());
    IWstAlpha(vault).redeemToTao(units, address(this), 0);
}
_nativeFrom = address(0);
```

Although the subsequent WTAO-to-USDC swap has amountOutMinimum equal to the order's inputAmount, that is only a final floor. It does not compensate for or reject a poor vault redemption, so a sufficiently permissive order can complete with a materially reduced escrow amount.

**Impact:**
A user opening an order with wstTAO or wstAlpha can receive materially less USDC credit than the fair redemption value if the underlying redemption rate is manipulated or otherwise worsens before execution. The resulting loss is capped by the user's final inputAmount floor but is not prevented by the redemption call.

**Exploit Path:**
**Preconditions:** A wstTAO or wstAlpha input order is opened, the redemption rate can change between submission and execution, and the encoded final USDC minimum is low enough to accept a degraded redemption.

1. The user submits open() with inputTokenToSwapFrom set to a current wstAlpha vault, inputAmountToSwapFrom set to the share amount, and inputAmount set to a tolerated USDC minimum.

2. Before inclusion, the underlying subnet or vault redemption rate moves adversely.

3. _redeemWstToUsdc calls redeemToTao with minTaoOut = 0, accepts the reduced TAO amount, wraps it, and swaps to USDC.

4. If the USDC result remains above inputAmount, the order is deposited with the reduced post-redemption amount; otherwise the transaction reverts, but no redemption-specific protection exists.

**Recommendation:**
Add a redemption minimum to the signed/open order data and pass it to the vault:

```solidity
uint256 minTaoOut = orderData.minRedeemTaoOut;
if (vault == address(i_wstTao)) {
    i_wstTao.redeem(units, address(this), 0, minTaoOut);
} else {
    IWstAlpha(vault).redeemToTao(units, address(this), minTaoOut);
}
```

If changing the order ABI is not possible, compute a conservative minimum from a trusted quote and reject when the measured TAO proceeds fall below it before performing the USDC swap.

---

---

#### M-08: Vault OFT delivery does not support approval-requiring OFT adapters
**Location:** `TaoFullSettlerV2:_sendVaultOft:233-264`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
The intended behavior is for TaoFullSettlerV2 to accept the solver's vault tokens and send them through the configured OFT to the delivery beneficiary, supporting both direct OFTs and adapter-based OFTs.

The actual implementation pulls tokens into the settler and immediately invokes send without configuring the allowance required by an adapter:

```solidity
IERC20(vault).safeTransferFrom(solver, address(this), order.outputAmount);
MessagingFee memory fee = IOFT(vault).quoteSend(sendParam, false);
require(msg.value >= fee.nativeFee, FullSettlerV2__InsufficientNativeFee());
IOFT(vault).send{value: fee.nativeFee}(sendParam, fee, solver);
```

When the OFT requires approval, the adapter cannot debit the settler and the fill reverts. This is a real compatibility failure in an in-scope cross-chain delivery path, not an attacker-dependent fund theft.

**Impact:**
Slow-buy delivery orders using an approval-requiring OFT adapter cannot be filled. Solver funds and origin escrow remain protected by transaction atomicity, but the order remains unfilled until expiry and the user must wait for refund or recovery.

**Exploit Path:**
**Preconditions:** The configured output vault is an approval-requiring OFT/adapter, and a valid slow-buy delivery order targets that vault. The solver has approved the settler for the initial transfer and supplies the LayerZero fee.

1. A user opens an order with a wst vault output and a nonzero deliveryBeneficiary for a remote endpoint.

2. The solver approves TaoFullSettlerV2 and calls fill with the required output tokens and native messaging fee.

3. _sendVaultOft transfers the output tokens from the solver to TaoFullSettlerV2 but does not approve the OFT adapter.

4. IOFT.send attempts the adapter transfer, fails on insufficient allowance, and reverts the fill; the order remains unfilled until expiry.

**Additional context:**

- The issue is also described as supporting both native OFTs and approval-based adapters, with the fill reverting only for the latter.
- The issue is also described as a slow-buy route compatibility failure where the preliminary transfer rolls back because the entire fill transaction reverts.
- The failure is presented as affecting both direct OFTs and adapter-based OFTs, whose debit-token semantics may differ.
- The issue is a normal-path compatibility failure rather than an attacker-dependent asset theft.
- Also impacts: Cross-chain vault-delivery fills fail for OFT implementations that require the sender to approve the adapter, delaying or preventing settlement of otherwise valid orders.

**Recommendation:**
before:
    function _sendVaultOft(
        OrderData memory order,
        address solver,
        bytes memory fillerData
    ) private {
        require(fillerData.length == 0, FullSettler__InvalidCall());
        address vault = order.outputToken;
        require(_isWstVault(vault), FullSettler__InvalidCall());
        require(IOAppCore(vault).peers(order.deliveryEid) != bytes32(0), FullSettler__InvalidCall());

        IERC20(vault).safeTransferFrom(solver, address(this), order.outputAmount);

        uint256 rate = 10 ** uint256(IERC20Metadata(vault).decimals() - IOFT(vault).sharedDecimals());
        uint256 amountSent = (order.outputAmount / rate) * rate;
        require(amountSent != 0, FullSettler__InvalidAmount());

        SendParam memory sendParam = SendParam({
            dstEid: order.deliveryEid,
            to: order.deliveryBeneficiary,
            amountLD: order.outputAmount,
            minAmountLD: amountSent,
            extraOptions: bytes(""),
            composeMsg: bytes(""),
            oftCmd: bytes("")
        });
        MessagingFee memory fee = IOFT(vault).quoteSend(sendParam, false);
        require(msg.value >= fee.nativeFee, FullSettlerV2__InsufficientNativeFee());
        IOFT(vault).send{value: fee.nativeFee}(sendParam, fee, solver);

        uint256 dust = order.outputAmount - amountSent;
        if (dust != 0) IERC20(vault).safeTransfer(solver, dust);
        if (msg.value > fee.nativeFee) {
            (bool ok,) = payable(solver).call{value: msg.value - fee.nativeFee}("");
            require(ok, FullSettlerV2__RefundFailed());
        }
    }

after:
    function _sendVaultOft(
        OrderData memory order,
        address solver,
        bytes memory fillerData
    ) private {
        require(fillerData.length == 0, FullSettler__InvalidCall());
        address vault = order.outputToken;
        require(_isWstVault(vault), FullSettler__InvalidCall());
        require(IOAppCore(vault).peers(order.deliveryEid) != bytes32(0), FullSettler__InvalidCall());

        IERC20(vault).safeTransferFrom(solver, address(this), order.outputAmount);
        if (IOFT(vault).approvalRequired()) {
            IERC20(IOFT(vault).token()).forceApprove(vault, order.outputAmount);
        }

        uint256 rate = 10 ** uint256(IERC20Metadata(vault).decimals() - IOFT(vault).sharedDecimals());
        uint256 amountSent = (order.outputAmount / rate) * rate;
        require(amountSent != 0, FullSettler__InvalidAmount());

        SendParam memory sendParam = SendParam({
            dstEid: order.deliveryEid,
            to: order.deliveryBeneficiary,
            amountLD: order.outputAmount,
            minAmountLD: amountSent,
            extraOptions: bytes(""),
            composeMsg: bytes(""),
            oftCmd: bytes("")
        });
        MessagingFee memory fee = IOFT(vault).quoteSend(sendParam, false);
        require(msg.value >= fee.nativeFee, FullSettlerV2__InsufficientNativeFee());
        IOFT(vault).send{value: fee.nativeFee}(sendParam, fee, solver);

        uint256 dust = order.outputAmount - amountSent;
        if (dust != 0) IERC20(vault).safeTransfer(solver, dust);
        if (msg.value > fee.nativeFee) {
            (bool ok,) = payable(solver).call{value: msg.value - fee.nativeFee}("");
            require(ok, FullSettlerV2__RefundFailed());
        }
    }

---

---

#### M-09: Cross-chain OFT precision dust is refunded to the solver
**Location:** `TaoFullSettlerV2:_sendVaultOft:269-296`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is that the destination beneficiary receives the `outputAmount` committed in the order, while the solver receives settlement only for supplying that output. OFT shared-decimal conversion may require rounding, but that rounding must be reflected in the order constraints and settlement accounting.

The actual implementation rounds the bridged amount down and returns the remainder to the solver:

```solidity
uint256 amountSent = (order.outputAmount / rate) * rate;
IOFT(vault).send{value: fee.nativeFee}(sendParam, fee, solver);
uint256 dust = order.outputAmount - amountSent;
if (dust != 0) IERC20(vault).safeTransfer(solver, dust);
```

This lets a successful fill deliver less than the committed amount while the solver retains the residual and remains entitled to the original settlement. The issue is particularly material for small orders, where one shared-decimal unit can represent a significant percentage of the requested output.

**Impact:**
The beneficiary loses up to one local-to-shared-decimal unit per slow-buy fill, while the solver receives both the full settlement entitlement and the unbridged remainder.

**Exploit Path:**
**Preconditions:** A supported vault OFT has a local-to-shared decimal conversion that truncates amounts, and the order output is not divisible by that conversion rate.

1. A user opens a slow-buy order requesting `1.000000123456` vault tokens, represented as `1000000123456000000` local units.

2. The solver transfers the full requested amount to the destination settler and calls `fill`.

3. `_sendVaultOft` rounds the bridge amount down to `1000000000000000000` and computes `dust = 123456000000`.

4. The beneficiary receives only the rounded amount, while the solver receives the dust and can still claim settlement for the original order.

**Additional context:**

- The invalid amount remains locked until the deadline and refund path because every delivery fill reaches the zero-amount rejection.
- A successful fill can deliver less than the committed output while the solver receives the residual dust and retains the original settlement entitlement.
- Sub-quantum orders are accepted into escrow but every fill reverts because the rounded transferable amount is zero.

**Recommendation:**
Reject non-representable output amounts during order validation:

```solidity
uint256 rate = 10 ** uint256(IERC20Metadata(vault).decimals() - IOFT(vault).sharedDecimals());
require(order.outputAmount % rate == 0, FullSettler__InvalidAmount());
uint256 amountSent = order.outputAmount;
```

Alternatively, if truncation is intentional, set the canonical output and solver liability to `amountSent` before the order is opened, and do not transfer the residual to the solver without corresponding accounting.

---

---

#### M-10: IntentFilled emits mutated order data with a different order ID
**Location:** `TaoFullSettlerV2:_executeFill:175-226`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is that the order emitted by Open, the order validated by fill, and the order represented by IntentFilled all identify the same canonical order. The fill record should remain addressable from the order data published by the protocol.

Actual execution records the original order ID, but TaoFullSettlerV2 mutates the OrderData passed into _executeFill by replacing the user-provided minimum amount with the measured AlphaStake or GammaMint result. The later event therefore contains different bytes:

```solidity
subtensorData.amount = measuredAmount;
order.subtensorData = abi.encode(subtensorData);
...
emit IntentFilled(solver, fillData.payTo, order);
```

Any consumer that derives an ID from IntentFilled.order obtains a different hash from the ID under which fillRecords and the deposited order are stored. This is a real canonical-data inconsistency even though the underlying fill and fund movement may succeed.

**Impact:**
Event consumers that derive the order ID from IntentFilled.order can associate the fill with a nonexistent or different order, causing accounting and monitoring inconsistencies and requiring transaction-level reconstruction.

**Exploit Path:**
**Preconditions:** A valid TaoFullSettlerV2 AlphaStake or GammaMint order must execute with an actual measured amount different from the committed amount/minimum.

1. A user opens an AlphaStake order whose subtensorData.amount is 100, producing order ID H(order with amount 100).

2. A solver calls fill(orderId = H(order with amount 100), ...); validation succeeds and fillRecords[H(...)] is written.

3. addStakeOnBehalf returns 120 alpha, and TaoFullSettlerV2 rewrites subtensorData.amount to 120 in the OrderData memory object.

4. IntentFilled emits the rewritten order; hashing its payload produces H(order with amount 120), which does not identify the recorded fill.

**Additional context:**

- The AlphaStake and GammaMint execution branches both overwrite the encoded minimum with measured output, affecting event-based reconciliation for either operation.
- The addStakeOnBehalf path specifically causes the emitted amount to differ from the amount committed in the original order.
- The mismatch can prevent downstream repayment processing from matching the event payload to the fill record.
- The issue is also framed as a failure for event consumers that hash emitted orders to associate fills with Open events or fill records.
- The issue is also characterized as a mismatch between the canonical order and a modified in-memory order returned by the Subtensor fill implementation.
- The issue is also specifically described as rehashing IntentFilled.order failing to reproduce the orderId verified during filling.
- The emitted order can no longer reproduce the identifier used to associate the fill with the Open event or repayment record.
- The inconsistency affects both AlphaStake and GammaMint execution branches, where the measured amount replaces the user-provided amount.
- Also impacts: Successful AlphaStake and GammaMint fills can emit IntentFilled data that does not hash to the order ID used for validation and fill-record tracking. Event-driven indexers and refund or repayment automation can fail to associate the fill with the original order, causing operational disruption and po

**Recommendation:**
Preserve the canonical order for validation, storage identity, and event emission, and store measured results separately.

```solidity
OrderData memory canonicalOrder = order;
_executeFill(order, solver, recipientAddress, fillData.swapData);
emit IntentFilled(solver, fillData.payTo, canonicalOrder);
```

Alternatively, remove the mutation from TaoFullSettlerV2 and add a separate event parameter for the measured Alpha/Gamma amount.

---

---

#### M-11: GammaMint orders below one rao are accepted but unfillable
**Location:** `TaoFullSettlerV2:_mintGamma:210-224`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The intended behavior is that every order accepted by the origin settler can be fulfilled using the exact output amount committed in the order, or can otherwise be cleanly rejected before user funds are escrowed.

The actual GammaMint fill floors native wei to rao and rejects zero:

```solidity
uint256 receivedNativeAmount = _collectNativeOutputAmount(order, solver, fillerData);
uint256 amountRao = receivedNativeAmount / 1e9;
require(amountRao != 0 && amountRao <= type(uint64).max,
    FullSettler__InvalidAmount());
```

Open validation checks the GammaMint minimum and metadata but not the output conversion quantum. A positive sub-rao order therefore enters escrow even though every fill must revert, creating a temporary lock and reliance on the refunder role.

**Impact:**
A GammaMint order with a positive native output below one rao is permanently unfillable. The escrow remains locked until the fill deadline and a privileged refunder processes the refund.

**Exploit Path:**
**Preconditions:** A GammaMint order targets the Subtensor chain, contains valid GammaMint metadata, and specifies `0 < outputAmount < 1e9` native wei.

1. Open a GammaMint order with `outputToken = NATIVE_TOKEN`, valid metadata, and `outputAmount = 500000000` wei.

2. Open validation accepts the order and records the user's escrow.

3. A solver calls `fill` and supplies exactly 500000000 wei; `_collectNativeOutputAmount` accepts the exact amount.

4. `_mintGamma` computes `amountRao = 0` and reverts, so the order cannot be filled before refund processing.

**Additional context:**

- The fill-side truncation occurs in _collectNativeOutputAmount and can leave already-opened orders dependent on the refund path even after the invalid sub-rao amount has been committed.
- Amounts below one rao always revert during fill and can remain locked until the refunder processes the order.
- Non-rao-aligned amounts can also succeed while leaving the truncated native remainder held by the settler rather than converted or refunded.

**Recommendation:**
Add a route-specific open-time check in `_validateSubtensorDataForOpen`:

```solidity
if (operationType == 3) {
    require(inputOrderData.outputToken == NATIVE_TOKEN, FullSettler__InvalidCall());
    require(inputOrderData.outputAmount >= 1e9, FullSettler__InvalidAmount());
}
```

Also enforce the same invariant in the fill path as defense in depth:

```solidity
require(order.outputAmount >= 1e9, FullSettler__InvalidAmount());
uint256 amountRao = order.outputAmount / 1e9;
```

---

---

#### M-12: Registry replacement disables direct redemption of legacy wstAlpha vault tokens
**Location:** `TaoFullSettlerV2:_isWstVault:294-303`  
**Severity:** Medium | **Confidence:** 80%

**Root Cause:**
The settler should continue to recognize every vault token that users can legitimately redeem, including a prior vault version during a migration period. Recognition should not depend exclusively on the registry's latest vault pointer.

The current implementation validates a wstAlpha token by requiring registry.vaultFor(i_netuid()) to equal that token. Once the registry points to a replacement vault, the old token is rejected as a vault and the direct redeem-to-TAO path is bypassed.

The only remaining path treats the old vault as a generic ERC-20 swap input. That is not an equivalent recovery mechanism and can fail completely when no suitable market exists, leaving legacy positions unusable through the settler.

**Impact:**
Users holding tokens from a replaced wstAlpha vault can lose the settler's direct redemption path and may be unable to convert those tokens to USDC through the intended flow. This can freeze legacy liquidity unless a separate liquid market or migration mechanism exists.

**Exploit Path:**
**Preconditions:** The registry must point a subnet to a replacement vault while users still hold the prior vault token. The prior token must lack a viable router liquidity path for the desired USDC conversion.

1. V1 is the registered wstAlpha vault for netuid 7, and a user holds V1 tokens.

2. The registry is updated so vaultFor(7) returns V2 while V1 remains redeemable by its holders.

3. The user supplies V1 as inputTokenToSwapFrom in a USDC order; _isWstVault(V1) observes netuid 7 but compares V1 against V2 and returns false.

4. The settler attempts the generic router path instead of V1 redemption; with no V1/USDC route meeting the requested amount, the transaction reverts and the legacy position remains inaccessible through the settlement flow.

**Recommendation:**
Maintain a legacy-vault mapping checked alongside the current registry:

```solidity
function _isWstVault(address token) private view returns (bool) {
    if (token == address(i_wstTao)) return true;
    uint256 netuid;
    try IWstAlpha(token).i_netuid() returns (uint256 n) { netuid = n; }
    catch { return false; }
    return netuid != 0
        && (i_wstAlphaRegistry.vaultFor(netuid) == token || legacyVaults[netuid][token]);
}
```

Alternatively, add a migration function that explicitly redeems or converts legacy vault balances before removing the old vault from accepted inputs.

---

---

#### M-13: OFT delivery can revert for unsupported decimal gaps
**Location:** `TaoFullSettlerV2:_sendVaultOft:420-425`  
**Severity:** Medium | **Confidence:** 93%

**Root Cause:**
The delivery path should convert local-decimal amounts to the OFT's shared-decimal granularity and send a rounded amount without reverting for a supported vault configuration. The conversion factor must therefore be representable and the local decimals must not be below the shared decimals.

Instead, `_sendVaultOft` directly evaluates `10 ** uint256(decimals - sharedDecimals())` without checking either operand relationship or exponent size. Checked subtraction reverts when shared decimals exceed local decimals, and checked exponentiation reverts for sufficiently large gaps.

Consequently, a vault whose metadata is accepted by the registry can still make all delivery fills revert. This is a demonstrated liveness failure for the slow OFT delivery flow, not merely a cosmetic metadata issue.

**Impact:**
A configured OFT with an invalid or extreme local/shared-decimal relationship makes the slow vault-delivery fill path unusable. Orders relying on that delivery leg cannot be completed until the configuration or contract code is corrected.

**Exploit Path:**
**Preconditions:** A recognized vault/OFT must return an extreme or invalid local/shared-decimal relationship: sharedDecimals > decimals, or decimals - sharedDecimals >= 78. The order must use the vault delivery path.

1. Configure a registered OFT vault whose `decimals()` is 18 and whose `sharedDecimals()` is 78, or whose shared decimals exceed 18.

2. Open an order with that vault as `outputToken` and a nonzero `deliveryBeneficiary`/`deliveryEid`.

3. Call `TaoFullSettlerV2.fill()` with sufficient output tokens and native messaging fee.

4. `_sendVaultOft()` reverts while computing the rate, preventing the vault output from being delivered.

**Additional context:**

- A sufficiently large decimal gap causes checked exponentiation to overflow before the bridge call, deterministically blocking slow OFT delivery.
- Also affects: `src:sol`.

**Recommendation:**
Reject invalid metadata and bound the exponent before exponentiation:

```solidity
uint8 localDecimals = IERC20Metadata(vault).decimals();
uint8 sharedDecimals = IOFT(vault).sharedDecimals();
require(localDecimals >= sharedDecimals, FullSettler__InvalidCall());
uint256 gap = uint256(localDecimals) - uint256(sharedDecimals);
require(gap <= 77, FullSettler__InvalidCall());
uint256 rate = 10 ** gap;
```

Alternatively, validate and cache the factor when registering/configuring each supported vault, so fills cannot reach this arithmetic with invalid metadata.

---

---

#### M-14: Delivery orders do not validate that outputToken is a supported wst vault
**Location:** `TaoFullSettlerV2:_sendVaultOft:274-286`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The intended behavior is for deliveryBeneficiary to select the cross-chain wst vault delivery path only when the requested output token is compatible with that path.

The actual opening validation treats delivery fields as sufficient without checking outputToken. At fill time, TaoFullSettlerV2 gives delivery precedence over all ordinary payout logic and sends the output through _sendVaultOft, which rejects any token that is not recognized as a wst vault.

This mismatch allows a valid-looking order to enter Deposited state with no executable fill path. The committed delivery fields prevent the solver from choosing ordinary ERC-20 settlement instead.

**Impact:**
An order using an ordinary output token with OFT delivery becomes unfillable and locks the user’s escrow until the deadline and refund process.

**Exploit Path:**
**Preconditions:** The order targets the configured Subtensor chain, sets a nonzero deliveryBeneficiary and deliveryEid, leaves subtensorData empty, and uses an outputToken that is not a current wst vault.

1. The user opens an order for the Subtensor chain with deliveryBeneficiary != 0, deliveryEid != 0, empty subtensorData, and outputToken = an ordinary ERC-20.

2. _validateOpenOrder accepts the delivery fields and does not inspect whether outputToken is a wst vault.

3. A solver calls fill with the canonical order.

4. TaoFullSettlerV2 calls _sendVaultOft, _isWstVault returns false, and the fill reverts permanently for that order.

**Additional context:**

- Also affects: `FullSettlerV2:_validateOpenOrder`.

**Recommendation:**
Add a delivery-specific output validation during opening:

```solidity
if (inputOrderData.deliveryBeneficiary != bytes32(0)) {
    require(inputOrderData.destinationChainId == i_subtensorChainId, FullSettlerV2__InvalidDelivery());
    require(inputOrderData.subtensorData.length == 0, FullSettlerV2__InvalidDelivery());
    require(_isWstVault(inputOrderData.outputToken), FullSettlerV2__InvalidOutputToken());
}
```

The helper should use the same wstTAO and registry checks as _sendVaultOft, so opening and filling share identical token eligibility rules.

---

---

#### M-15: Gasless native-input orders are accepted but cannot be opened
**Location:** `FullSettlerV2:openFor:127-152`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior of `openFor` is to open a gasless order by pulling ERC-20 input from the signed user while the relayer pays only transaction gas. Native currency cannot be pulled from the user through an allowance, so native-input orders require a separate, explicit value-handling design.

The actual validation path accepts `NATIVE_TOKEN` as `inputTokenToSwapFrom`, but `openFor` is nonpayable. The native branch then requires a positive `msg.value` equal to the signed amount:

```solidity
if (orderData.inputTokenToSwapFrom == NATIVE_TOKEN) {
    require(orderData.inputAmountToSwapFrom != 0);
    require(msg.value == orderData.inputAmountToSwapFrom);
    i_WETH.deposit{value: msg.value}();
}
```

This makes the accepted signed order impossible to open through `openFor`: zero value fails inside the branch, while nonzero value is rejected at the nonpayable entry point. The result is a broken settlement path and potentially delayed user refunds, although a relayer cannot lose funds through the specific value-supplying path claimed.

**Impact:**
Gasless orders signed with native-token input are unexecutable through `openFor`. This causes failed settlement attempts and may leave users waiting until the order's deadline or requiring an alternate non-gasless flow.

**Exploit Path:**
**Preconditions:** A user has signed a gasless order with `inputTokenToSwapFrom == NATIVE_TOKEN` and a positive `inputAmountToSwapFrom`.

1. A user signs a gasless order with a positive native input and `inputTokenToSwapFrom = NATIVE_TOKEN`.

2. A relayer calls `openFor(order, signature, "")` without value.

3. `_transferInputTokens` requires `msg.value == inputAmountToSwapFrom` and reverts.

4. Supplying the required value is not an alternative because `openFor` is nonpayable; the order remains unopened and cannot enter settlement through this path.

**Additional context:**

- ResolveFor can expose and describe a gasless native-input order even though the corresponding openFor execution path can never succeed.
- The defect is a schema/execution mismatch that allows signed orders which no relayer can submit.
- The failure occurs after signature and decoding acceptance, so users may believe the order is supported until opening.
- Also impacts: Valid gasless orders that require native currency to be wrapped and swapped cannot be executed, causing the associated user intent to fail until a new compatible order is created.

**Recommendation:**
Reject native input in the gasless path:

```solidity
function _decodeGasless(
    GaslessCrossChainOrder calldata order,
    bytes calldata originFillerData
) internal view returns (InputOrderData memory data, bytes32 settler) {
    // existing decoding...
    require(data.inputTokenToSwapFrom != NATIVE_TOKEN, FullSettler__InvalidCall());
}
```

Alternatively, if native relayer-funded orders are intentionally supported, make `openFor` payable and document that the relayer supplies the signed native amount. That changes the economic model and should not be enabled accidentally.

---

---

#### M-16: Fee-only bridge transfers use a zero minimum received amount
**Location:** `FullSettlerV2:_bridgeFundsToSettlementChain:555-573`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
The intended bridge behavior is to transfer both solver-payment liquidity and protocol-fee liquidity while enforcing an appropriate minimum amount received. The bridge request currently derives its minimum only from the payment component:

```solidity
uint256 totalAmount = paymentAmount + feeAmount;
SendParam memory sendParam = SendParam({
    dstEid: i_bridgeDstEid,
    to: i_rootSettlerAddress.toBytes32(),
    amountLD: totalAmount,
    minAmountLD: paymentAmount,
    extraOptions: LZComposeOptions.buildComposeOptions(lzComposeGasLimit),
    composeMsg: composeMsg,
    oftCmd: ""
});
```

When the transfer contains only fees, the minimum is zero. The root-side shortfall logic then permits the entire expected fee amount to be missing because fee shortfalls are treated as absorbable, and the transfer is marked accounted despite no fee liquidity being credited.

**Impact:**
Accrued protocol fees can be bridged with no minimum-received protection and can be written off at the root when the bridge delivers less than the expected fee amount, including a complete fee shortfall if the external bridge permits it.

**Exploit Path:**
**Preconditions:** A fee-only bridge transfer is initiated with `paymentAmount == 0` and `feeAmount > 0`; the configured bridge path must deliver less than the requested amount, which is an external bridge condition enabled by the zero minimum.

1. The bridger calls `sendFundsToSettlementChain(bundleId, 0, 50_000e6)`.

2. The origin decrements `balanceInFees` by 50,000 USDC and submits a bridge request with `amountLD = 50,000e6` and `minAmountLD = 0`.

3. The external bridge delivers an amount below 50,000e6, potentially zero if its implementation permits that outcome under the zero floor.

4. `RootSettler._accountIncomingFunds` accepts the shortfall because it is no greater than `expectedFeeAmount`, credits reduced or zero fee liquidity, and marks the transfer key accounted.

**Recommendation:**
before:
function _bridgeFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount,
        uint256 value
    ) internal virtual {
        IStargate stargate = IStargate(i_stargateAdapter);
        uint256 totalAmount = paymentAmount + feeAmount;

        if (stargate.approvalRequired()) {
            IERC20(i_usdcAddress).forceApprove(i_stargateAdapter, totalAmount);
        }

        bytes memory composeMsg = abi.encode(block.chainid, bundleId_, block.timestamp, paymentAmount, feeAmount);
        SendParam memory sendParam = SendParam({
            dstEid: i_bridgeDstEid,
            to: i_rootSettlerAddress.toBytes32(),
            amountLD: totalAmount,
            minAmountLD: paymentAmount,
            extraOptions: LZComposeOptions.buildComposeOptions(lzComposeGasLimit),
            composeMsg: composeMsg,
            oftCmd: ""
        });

        MessagingFee memory fee = stargate.quoteSend(sendParam, false);
        require(value >= fee.nativeFee, FullSettlerV2__InsufficientNativeFee());
        stargate.send{value: fee.nativeFee}(sendParam, fee, payable(msg.sender));

        if (stargate.approvalRequired()) {
            IERC20(i_usdcAddress).forceApprove(i_stargateAdapter, 0);
        }

        if (value > fee.nativeFee) {
            (bool success,) = payable(msg.sender).call{value: value - fee.nativeFee}("");
            require(success, FullSettlerV2__RefundFailed());
        }
    }

after:
function _bridgeFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount,
        uint256 value
    ) internal virtual {
        IStargate stargate = IStargate(i_stargateAdapter);
        uint256 totalAmount = paymentAmount + feeAmount;

        if (stargate.approvalRequired()) {
            IERC20(i_usdcAddress).forceApprove(i_stargateAdapter, totalAmount);
        }

        bytes memory composeMsg = abi.encode(block.chainid, bundleId_, block.timestamp, paymentAmount, feeAmount);
        SendParam memory sendParam = SendParam({
            dstEid: i_bridgeDstEid,
            to: i_rootSettlerAddress.toBytes32(),
            amountLD: totalAmount,
            minAmountLD: totalAmount,
            extraOptions: LZComposeOptions.buildComposeOptions(lzComposeGasLimit),
            composeMsg: composeMsg,
            oftCmd: ""
        });

        MessagingFee memory fee = stargate.quoteSend(sendParam, false);
        require(value >= fee.nativeFee, FullSettlerV2__InsufficientNativeFee());
        stargate.send{value: fee.nativeFee}(sendParam, fee, payable(msg.sender));

        if (stargate.approvalRequired()) {
            IERC20(i_usdcAddress).forceApprove(i_stargateAdapter, 0);
        }

        if (value > fee.nativeFee) {
            (bool success,) = payable(msg.sender).call{value: value - fee.nativeFee}("");
            require(success, FullSettlerV2__RefundFailed());
        }
    }

---

---

#### M-17: Permissionless disputes can pause claims and root-bundle progression
**Location:** `RootSettler:createDisputeRootBundle:315-339`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
Disputes should provide a bounded challenge period that allows the protocol to evaluate an alternative root without making solver repayments and future bundle publication depend indefinitely on a privileged operator.

Here, any caller can submit a different repayment root and move the active bundle to IN_DISPUTE after posting the configured bond. Both claims and new bundle proposals reject this status, and resolveDispute is restricted to DISPUTE_RESOLVER_ROLE.

Therefore, a bond-funded permissionless action can block all claims for the current bundle and prevent root progression until the resolver acts. The bond makes the attack costly but does not provide an on-chain liveness guarantee.

**Impact:**
An account that posts the dispute bond can suspend claims for the current root bundle and prevent later root proposals until privileged resolution. The disruption is temporary in normal operation but has no on-chain timeout.

**Exploit Path:**
**Preconditions:** The active bundle is within its challenge period, has status NOT_DISPUTED, and the contract is not paused. The caller can approve and transfer bondAmount to RootSettler.

1. During the challenge window, an account approves bondAmount and calls `createDisputeRootBundle` with a distinct nonzero repayment root.

2. RootSettler records `IN_DISPUTE`, stores the caller's dispute bundle, and increases currentBondAmount.

3. A solver calls `claim`, or a proposer calls `proposeRootBundle`; both calls revert because the active bundle is disputed.

4. The pause persists until a `DISPUTE_RESOLVER_ROLE` holder calls `resolveDispute`, because no timeout or public cancellation path exists.

**Additional context:**

- The dispute mechanism can block both claims and publication of later root bundles until a public expiry function clears IN_DISPUTE.
- The freeze can be triggered by submitting an arbitrary alternative root without substantive evidence, making the bond alone an insufficient liveness guarantee.
- The missing recovery path affects both solver repayments and creation of future bundles.
- The challenge flow lacks both an evidence requirement and a resolution deadline, allowing arbitrary roots to enter the blocking state.
- The permissionless entry point accepts an unverified root, so an evidence-gated dispute mechanism would also reduce arbitrary administrative freezes.
- The dispute deadline must be associated with each bundle so expiry cannot affect the wrong active proposal.
- The freeze duration depends entirely on trusted resolver availability even after the challenge has been opened.
- The active bundle is written to IN_DISPUTE before any substantive validity check, so a bonded caller can halt settlement without proving the competing root.
- A bounded deadline and public fallback are needed even though the dispute bond creates an economic cost.
- The fallback must also prevent repeated immediate disputes from continuously keeping the bundle unavailable.
- Claims and future proposals both remain inaccessible because they independently reject IN_DISPUTE.
- Also impacts: All valid solver claims against the active bundle can be blocked for an unbounded period by a permissionless challenger. The attack requires capital for the bond and does not steal funds, but it can halt repayment availability and bundle progression until administrative resolution.

**Recommendation:**
Implement a public expiry function that can be called after a resolver deadline and that applies the documented bond outcome.

```solidity
function expireDispute() external {
    require(block.timestamp >= disputeDeadline, RootSettler__DisputeStillActive());
    require(rootBundleProposals[bundleId].disputeStatus == Dispute.IN_DISPUTE);
    rootBundleProposals[bundleId].disputeStatus = Dispute.DISPUTE_LOST;
    delete disputeRootBundle;
}
```

Alternatively, make the dispute status automatically non-blocking after the challenge period while retaining bond accounting for later resolver review.

---

---

#### M-18: Dispute bonds use the mutable bond amount instead of the proposal's snapshotted bond
**Location:** `RootSettler.sol:createDisputeRootBundle:315-340`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The protocol should require the proposer and any disputer for a bundle to post the bond amount associated with that bundle. Changing the global bond configuration should affect only future proposals and disputes, not an already active proposal.

Currently, proposeRootBundle() transfers the then-current bond and stores only the aggregate in currentBondAmount. createDisputeRootBundle() instead transfers the newly configured global bondAmount and adds it to the aggregate:

```solidity
rootBundleProposals[bundleId].disputeStatus = Dispute.IN_DISPUTE;
i_bondToken.safeTransferFrom(msg.sender, address(this), bondAmount);
unchecked {
    currentBondAmount += bondAmount;
}
```

This lets a disputer post a smaller or larger amount than the proposer and causes the combined collateral to be refunded or slashed under inconsistent economic assumptions.

**Impact:**
A disputer may risk substantially less capital than the proposer while receiving the proposer's bond if successful, and may also create inconsistent collateral requirements and economic incentives during the challenge window.

**Exploit Path:**
**Preconditions:** An active proposal must have been created under a different bondAmount, and governance must legitimately change bondAmount before the dispute. The caller must supply the currently configured dispute bond and submit a valid alternative root bundle.

1. A proposer calls proposeRootBundle() while bondAmount is 5,000e6; the contract transfers 5,000e6 and sets currentBondAmount to 5,000e6.

2. Governance calls setBond(650e6) while the proposal remains challengeable.

3. A disputer calls createDisputeRootBundle() and transfers only 650e6; currentBondAmount becomes 5,650e6.

4. If the dispute wins, the disputer becomes the active proposer and can receive the full 5,650e6 when the next proposal refunds the previous proposer.

**Additional context:**

- The mismatch can make a challenger post either a smaller or larger bond than the proposer, weakening or distorting the intended dispute economics.
- Also impacts: A challenger can dispute a proposal with a materially smaller bond than the proposer posted, potentially reducing the deterrent against disruptive or frivolous disputes and placing the proposal into the blocking IN_DISPUTE state.

**Recommendation:**
Add a bond snapshot to RootBundle and use it when opening a dispute:

```solidity
struct RootBundle {
    bytes32 repaymentRoot;
    bytes32 slowRelayRoot;
    address proposer;
    uint32 challengePeriodEndTimestamp;
    Dispute disputeStatus;
    uint256 bondAmount;
}
```

```solidity
uint256 proposalBond = rootBundleProposals[bundleId].bondAmount;
i_bondToken.safeTransferFrom(msg.sender, address(this), proposalBond);
currentBondAmount += proposalBond;
``` 

Initialize bondAmount from the global parameter when the proposal is created, and require it to be nonzero for legacy or active bundles.

---

---

#### M-19: Immutable LayerZero compose source prevents OApp migration
**Location:** `RootSettler:constructor:124-130 and lzCompose:172-180`  
**Severity:** Medium | **Confidence:** 82%

**Root Cause:**
The intended behavior is for RootSettler to accept compose deliveries from the currently configured trusted settlement OApp and continue accounting incoming bridge funds throughout supported protocol migrations.

The actual behavior permanently binds the root settler to the constructor-supplied OApp address. `lzCompose` rejects any legitimate delivery from a replacement address:

```solidity
if (msg.sender != i_layerZeroEndpoint) revert RootSettler__InvalidLayerZeroEndpoint();
if (from_ != i_trustedComposeOApp) revert RootSettler__InvalidComposeFrom();
...
_processCompose(_guid, composeFrom, composeMsg, actualReceived);
```

As a result, an OApp migration creates a settlement-accounting outage. Funds may arrive at the root token balance, but the normal compose callback cannot credit them, leaving solver repayment liquidity unavailable until manual recovery or redeployment.

**Impact:**
Cross-chain settlement funds can arrive at the root chain without being credited to payment and fee accounting. Solver claims and fee processing for affected transfers stop until each transfer is manually recovered or the system is redeployed.

**Exploit Path:**
**Preconditions:** The trusted LayerZero OApp must be replaced or redeployed at a different address while this RootSettler instance remains in use.

1. Governance deploys a replacement LayerZero OApp and configures the source settlement path to use its new address.

2. A source settler bridges USDC with a compose payload targeting RootSettler.

3. LayerZero invokes `lzCompose` with `from_` equal to the replacement OApp, which differs from immutable `i_trustedComposeOApp`.

4. RootSettler reverts before `_accountIncomingFunds`, so the transfer is not credited and downstream solver claims cannot use it.

**Recommendation:**
Use a mutable trusted-source address with restricted rotation:

```solidity
address public trustedComposeOApp;

function setTrustedComposeOApp(address next) external onlyRole(DEFAULT_ADMIN_ROLE) {
    require(next != address(0), RootSettler__InvalidValue());
    trustedComposeOApp = next;
}
```

Then compare `from_` against `trustedComposeOApp` in `lzCompose` and emit an event on every rotation. A timelock or two-step acceptance can reduce accidental source changes.

---

---

#### M-20: Open-time recipient validation permits unfillable ordinary orders
**Location:** `FullSettlerV2:_validateOpenOrder:approximately 670-710`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is that the recipient representation accepted at open time must be sufficient for the selected fill branch. Ordinary EVM payouts require a nonzero EVM address, while specialized Subtensor or delivery flows may derive their destination elsewhere.

The current generic validator accepts zero and does not inspect whether the order has a specialized destination:

```solidity
function _validateDestination(bytes32 destination) internal pure {
    if (destination == bytes32(0)) return;
    require(destination == destination.toAddress().toBytes32(), FullSettler__NonCanonicalRecipient());
}
```

The ordinary execution path later calls `_requireEvmRecipient`, which rejects the same value. Thus the order can be recorded as Deposited even though every ordinary fill reverts.

**Impact:**
Users can create ordinary orders that are accepted and funded but cannot be filled. This causes a temporary escrow lock and creates operational dependence on the refunder role.

**Exploit Path:**
**Preconditions:** An ordinary order with no Subtensor operation or delivery beneficiary is opened with `recipient == bytes32(0)` and otherwise valid parameters.

1. The user calls `open` with `recipient = bytes32(0)`, empty `subtensorData`, and no delivery beneficiary.

2. `_validateDestination` returns successfully, input tokens are collected, and the order is marked Deposited.

3. A solver calls `fill`; the recipient decodes to address zero and `_requireEvmRecipient` reverts.

4. The order cannot be filled with different recipient data because the recipient is part of the signed/order-ID data, so the user must wait for refund handling after the deadline.

**Additional context:**

- The invalid recipient is incorporated into the order ID, so replacing it with a valid recipient requires creating a different order rather than repairing the deposited one.
- The validation can be applied conditionally for ordinary EVM payouts if Subtensor routes require zero as a special value.
- The zero-recipient failure is specifically exposed through the ordinary destination payout check, where address(0) is rejected after the order has already been deposited.
- The zero recipient is accepted in canonical bytes32 form but later becomes address(0) and fails _requireEvmRecipient.
- The defect can lock ordinary orders in Deposited status until deadline and refund.
- The issue is explicitly framed as a normal-order validation failure with special Subtensor paths requiring separate treatment.
- The validation must distinguish ordinary EVM payouts from specialized Subtensor or delivery flows so that zero recipient values remain permitted only where another destination mechanism is used.
- Also affects: `FullSettlerV2:_validateDestination`.
- Also affects: `FullSettlerV2:_validateOpenOrder`.
- Also impacts: A user can lock funds in an individual malformed order until the fill deadline. The funds are not stolen and other orders are unaffected, but the order requires the privileged refund path for recovery.

**Recommendation:**
Add a pre-escrow check for ordinary orders.

```solidity
bool specialized = inputOrderData.subtensorData.length != 0
    || inputOrderData.deliveryBeneficiary != bytes32(0);
if (!specialized) {
    require(inputOrderData.recipient != bytes32(0), FullSettler__InvalidRecipient());
}
_validateDestination(inputOrderData.recipient);
```

The stronger alternative is to make `_validateDestination` reject zero by default and introduce an explicit specialized-recipient validator for the Subtensor and delivery branches.

---

---

#### M-21: AlphaForWstAlpha ignores the vault's actual alpha consumption
**Location:** `TaoAlphaSwapV2:_alphaForWstAlpha:612-635`  
**Severity:** Medium | **Confidence:** 84%

**Root Cause:**
The intended behavior is that the full alpha amount debited from the user is either converted into wstAlpha shares or explicitly returned and accounted for.

The actual route transfers all requested alpha to the swap contract before calling the external vault, but it ignores the vault's `alphaAdded` result and derives output only from the wstAlpha share balance increase. A successful vault call that consumes less than the requested amount therefore leaves residual alpha under the swap contract's coldkey without returning it to the user.

This creates a real ownership and accounting mismatch: the user's stake decreases by the full input, while the user receives value corresponding only to the vault's consumed portion. The residual is not naturally picked up by later routes and has no user-specific recovery mechanism.

**Impact:**
A partial vault deposit can leave a user's alpha stake stranded in the swap contract while the user receives only the shares corresponding to the consumed amount. The issue is conditional on the configured vault returning less than the requested alpha amount and can accumulate across swaps.

**Exploit Path:**
**Preconditions:** The configured wstAlpha vault must be able to consume less alpha than the requested `amountIn` while returning successfully. The user must have sufficient stake and allowance for `transferStakeFrom`.

1. The user calls `swap` for `AlphaForWstAlpha` with `amountIn = 1,000` alpha and approves the required transfer.

2. `transferStakeFrom` moves all 1,000 alpha to the swap contract's mapped coldkey.

3. The vault accepts the call but reports or effects consumption of only 999 alpha and mints the corresponding shares.

4. `_deliverWst` transfers those shares to the user, leaving 1 alpha on the swap contract's coldkey with no automatic refund.

**Recommendation:**
Enforce exact consumption using the vault return value:

```solidity
(uint256 units, uint256 alphaAdded) = vault.deposit(
    s.amountIn, address(this), s.minUnitsOut
);
require(alphaAdded == s.amountIn, TaoAlphaSwapV2__InvalidAmount());
```

If partial consumption must be supported, record the pre/post stake balances and transfer the residual alpha back to the original payer before delivering the shares.

---

---

#### M-22: Under-burned Alpha Remains Unrecoverable on Arbitrary Delegator Hotkeys
**Location:** `TaoAlphaSwapV2.sol:_alphaForGamma:514-554`  
**Severity:** Medium | **Confidence:** 94%

**Root Cause:**
The intended AlphaForGamma flow transfers the user's alpha to the swap contract, separates the protocol fee, burns the net amount to mint gamma, and leaves only explicitly accounted fee value under the contract. Any rounding residual should therefore be included in accounting or moved to a position that can later be withdrawn.

The actual flow permits a one-alpha under-burn. GammaMintLib accepts `burned == alphaAmount - 1`, but `_alphaForGamma` does not measure or recover the residual left on `s.delegatorHotkey`; it only moves `feeAlpha` to `i_feeHotkey`.

Because fee claiming inspects only `i_feeHotkey` and no function unstakees arbitrary delegator hotkeys, repeated normal swaps can strand alpha permanently under the protocol coldkey. This is an accounting and recovery defect even though the residual per swap may be small.

**Impact:**
Each qualifying swap can leave residual alpha controlled by the swap contract's Subtensor coldkey on the user's selected delegator hotkey. The residual is not included in fee accounting and cannot be recovered through the exposed contract interfaces, causing cumulative protocol-owned value to become stranded.

**Exploit Path:**
**Preconditions:** A reachable AlphaForGamma swap must produce a runtime burn of netAlpha - 1 rather than exactly netAlpha, and the swap must use a delegator hotkey other than i_feeHotkey.

1. A user calls `swap` with `SwapKind.AlphaForGamma`, a delegator hotkey H1, and an amount that the Subtensor runtime transfers to the swap contract.

2. `_alphaForGamma` moves `feeAlpha` from H1 to `i_feeHotkey` and calls `mintStakeAndTransfer` for `netAlpha` on H1.

3. The gamma precompile burns `netAlpha - 1`; GammaMintLib accepts this measured burn and completes the gamma transfer.

4. One alpha remains on H1 under the contract coldkey, while `claimAlphaFees` later checks only `i_feeHotkey`, leaving the residual inaccessible.

**Recommendation:**
Measure the residual stake after the mint and move it into the fee hotkey or another explicitly accounted position:

```solidity
uint256 before = getStake(stakeHotkey, selfColdkey, netuid);
uint256 credited = _mintStake(...);
uint256 afterStake = getStake(stakeHotkey, selfColdkey, netuid);
uint256 residual = afterStake - beforeAfterTransfer;
if (residual != 0) {
    moveStake(stakeHotkey, i_feeHotkey, netuid, netuid, residual);
}
```

Alternatively, add a restricted recovery function that validates the contract owns the specified hotkey and unstakees its complete residual position, with events and accounting for the recovered amount.

---

---

#### M-23: Minimum Gross Output Is Overestimated for Fee-Deducted Swaps
**Location:** `TaoAlphaSwapV2:_minGrossForNet:625-630`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The intended behavior is to pass Uniswap a gross-output minimum that is no larger than necessary to guarantee the user's net minimum after the protocol fee. Since the fee calculation floors fractional units, the exact integer inequality must preserve that rounding behavior.

The actual `_minGrossForNet` uses a continuous ceiling and returns 102 for a net minimum of 100 at a 1% fee. However, `_takeFee(101)` charges only 1 unit, leaving a net amount of 100. The pool minimum is therefore stricter than the contract's own final-output check requires.

This produces false reverts whenever a pool returns one of the valid gross amounts excluded by the overestimated minimum. It is a repeatable broken-functionality issue rather than a value-extraction path.

**Impact:**
Valid swaps can revert when the pool output is between the mathematically sufficient gross amount and the overestimated minimum. This causes avoidable execution failures and can prevent users from completing trades that satisfy their stated net minimum.

**Exploit Path:**
**Preconditions:** A swap route using `_minGrossForNet`, a nonzero feeBps, and integer values for which the floored fee makes the sufficient gross amount smaller than the continuous ceiling.

1. Governance sets `feeBps` to 100 and a user submits a swap with `minAmountOut = 100`.

2. `_minGrossForNet(100)` returns 102 and passes it as Uniswap's `amountOutMinimum`.

3. The pool computes a gross output of 101; `_takeFee(101)` would charge 1 and leave 100.

4. Uniswap reverts because 101 is below 102, so the valid swap cannot complete.

**Additional context:**

- At low denominations, the overestimated minimum can reject a one-unit gross output even though the actual fee rounds to zero and the requested net minimum is already satisfied.
- The same issue can require 102 gross units when 101 gross units produce the requested 100-unit net amount under the actual fee calculation.
- The defect also appears at very small values: with a one-unit minimum and a one-percent fee, the helper returns two even though one unit already satisfies _takeFee.
- Also impacts: Some small or precision-sensitive exact-input swaps revert even though their post-fee output meets minAmountOut. No funds are lost because the transaction reverts, making this a low-severity availability and quoting defect.

**Recommendation:**
Use an exact integer boundary calculation and validate the result against `_takeFee`:

```solidity
uint256 gross = (minNet * 10_000) / (10_000 - feeBps);
while (_takeFee(gross).net < minNet) ++gross;
while (gross > 0 && _takeFee(gross - 1).net >= minNet) --gross;
return gross;
```

At minimum, reduce the current result when the preceding gross amount still satisfies `_takeFee(gross - 1).net >= minNet`.

---

---

#### M-24: Erc20ForErc20 route rejects non-WTAO ERC-20 pairs
**Location:** `TaoAlphaSwapV2:_erc20ForErc20:565-611`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The intended Erc20ForErc20 behavior is to exchange one supported ERC-20 asset for another through the configured V3 router, regardless of whether either asset is WTAO. Native and WTAO routes may use specialized wrapping or unwrapping logic, but they should not be the only valid ERC-20 pairings.

The actual implementation rejects every pair where neither side is the native sentinel nor WTAO. After the specialized branches, execution ends with:

```solidity
} else if (s.tokenIn == address(i_WTAO)) {
    // WTAO to tokenOut
} else {
    revert TaoAlphaSwapV2__InvalidCall();
}
```

Consequently, a valid USDC/USDT or similar pool cannot be used through the advertised route. This prevents intended swaps and reduces route coverage, although the failure is atomic and does not directly steal user funds.

**Impact:**
Users cannot execute direct swaps between two non-WTAO ERC-20 tokens through the Erc20ForErc20 route, even when the configured router and pool support the pair. The transaction reverts before funds are taken, so this is a broken functionality issue rather than a direct fund-loss exploit.

**Exploit Path:**
**Preconditions:** The router is configured and a valid V3 pool exists for two non-WTAO ERC-20 tokens.

1. Configure router and provide a valid USDC/USDT V3 pool.

2. Approve TaoAlphaSwapV2 to spend USDC and call swap with kind Erc20ForErc20, tokenIn=USDC, tokenOut=USDT.

3. _erc20ForErc20 finds neither token is native or WTAO and reverts with InvalidCall.

4. No swap occurs, even though the router could execute the pair.

**Recommendation:**
Add a generic branch for ordinary ERC-20 pairs:

```solidity
} else {
    require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
    IERC20(s.tokenIn).safeTransferFrom(_payer(), address(this), s.amountIn);
    uint256 gross = _swapExactInput(
        s.tokenIn, s.tokenOut, s.amountIn,
        _minGrossForNet(s.minAmountOut), s.poolFee, address(this)
    );
    (amountOut, fee) = _deliverErc20(s.tokenOut, gross, s.minAmountOut);
}
```

Alternatively, reject the route explicitly in the public validation layer and expose a separate generic ERC-20 route, but that would preserve the current limitation rather than implement the advertised behavior.

---

---

#### M-25: Token-controlled balance delta bypasses swap output accounting
**Location:** `TaoAlphaSwapV2:_swapExactInput:1260-1290`  
**Severity:** Medium | **Confidence:** 93%

**Root Cause:**
The intended behavior is for _swapExactInput to establish how much output token the swap actually produced and for _deliverErc20 to transfer exactly the promised net amount to the user. The minimum-output protection should represent a real asset delivery, not merely a value returned by the token contract.

Instead, _swapExactInput trusts tokenOut.balanceOf(address(this)) before and after the router call. A token can fabricate the post-call balance, and _deliverErc20 only checks whether the token call reports success:

```solidity
uint256 before = IERC20(tokenOut).balanceOf(address(this));
router.exactInputSingle(params);
uint256 amountOut = IERC20(tokenOut).balanceOf(address(this)) - before;
require(amountOut >= amountOutMinimum);
_safeTransferToUser(amountOut);
```

Consequently, an untrusted token can satisfy the accounting and transfer checks without delivering the promised value. This is especially material when a solver uses a token it controls as the output of a settlement swap and later receives real escrowed assets.

**Impact:**
A malicious or otherwise untrusted output token can make a swap appear to satisfy its minimum output while withholding the promised asset from the user. In settlement flows, this can allow a solver controlling such a token to obtain the escrowed input value in exchange for a fabricated output.

**Exploit Path:**
**Preconditions:** A reachable swap uses an output token whose balanceOf and/or transfer implementation is not honest, and the configured router has a pool for that token.

1. A user calls a route that swaps a genuine input token into an attacker-controlled token with a nonzero minimum output.

2. The malicious token returns a fabricated increased balance for the contract after the router call.

3. The token's transfer function returns success while transferring less than the requested amount to the user.

4. The minimum-output check and SafeERC20 call succeed, but the user receives less or no usable output while the input has been consumed.

**Recommendation:**
Prefer an allowlist for settlement and swap output tokens:

```solidity
require(allowedToken[tokenOut], TaoAlphaSwapV2__InvalidCall());
uint256 before = IERC20(tokenOut).balanceOf(address(this));
uint256 routerOut = router.exactInputSingle(params);
uint256 received = IERC20(tokenOut).balanceOf(address(this)) - before;
require(routerOut == received && received >= amountOutMinimum);
```

For delivery, verify the recipient's balance delta where the token class permits it:

```solidity
uint256 recipientBefore = IERC20(token).balanceOf(recipient);
IERC20(token).safeTransfer(recipient, amount);
require(IERC20(token).balanceOf(recipient) - recipientBefore == amount);
```

---

---

#### M-26: AlphaForGamma fee parking fails when the fee hotkey position is below the stake-creation minimum
**Location:** `TaoAlphaSwapV2:_alphaForGamma:728-769`  
**Severity:** Medium | **Confidence:** 86%

**Root Cause:**
The intended behavior is for AlphaForGamma to deduct the configured protocol fee, park that fee for later collection, and mint gamma from the remaining alpha. Small trades should either execute under the same fee policy or be rejected before any external stake movement.

The actual implementation unconditionally parks every nonzero fee using moveStake:

```solidity
if (feeAlpha != 0) {
    SubtensorStakingLib.callPrecompile(
        ISTAKING_ADDRESS,
        abi.encodeWithSelector(
            IStakingPrecompile.moveStake.selector,
            s.delegatorHotkey, i_feeHotkey,
            uint256(s.netuid), uint256(s.netuid), feeAlpha
        ), 0
    );
}
```

If i_feeHotkey has no position and feeAlpha is below the Subtensor stake-creation minimum, the precompile rejects the call. The gamma mint is therefore unavailable for an ordinary class of small AlphaForGamma swaps, despite the route accepting arbitrary nonzero amountIn.

**Impact:**
Small AlphaForGamma swaps fail on subnets where the fee hotkey has no existing stake position. This is a limited functionality denial and is appropriately Medium severity.

**Exploit Path:**
**Preconditions:** feeBps > 0, i_feeHotkey has no existing stake position on the target subnet, and feeAlpha = amountIn * feeBps / 10,000 is below the Subtensor minimum for creating that position.

1. Configure feeBps to a nonzero value and use a subnet where i_feeHotkey has zero stake.

2. A user calls swap with kind = AlphaForGamma and amountIn small enough that feeAlpha is below the stake-position minimum.

3. transferStakeFrom moves the user's alpha into the swap contract, then moveStake attempts to create the i_feeHotkey position with feeAlpha.

4. Subtensor rejects the below-minimum destination position, so the transaction reverts and no gamma is minted.

**Recommendation:**
Handle sub-minimum fees without creating a new stake position, for example by retaining the fee in an EVM-side accounting balance or adding it to an already-existing fee position only when valid:

```solidity
if (feeAlpha != 0 && feeAlpha >= MIN_STAKE) {
    _moveFeeToHotkey(s.delegatorHotkey, s.netuid, feeAlpha);
} else {
    fee = 0; // or record feeAlpha in an EVM-side accumulator
}
```

Alternatively, reject the trade before transferring stake so the failure is explicit and does not rely on a downstream precompile error:

```solidity
require(
    feeAlpha == 0 || feeAlpha >= MIN_STAKE,
    TaoAlphaSwapV2__InvalidAmount()
);
```

---

---

#### M-27: WstAlphaForWstAlpha charges the fee in source shares instead of the final asset
**Location:** `TaoAlphaSwapV2:_wstAlphaForWstAlpha:580-590`  
**Severity:** Medium | **Confidence:** 95%

**Root Cause:**
The intended fee policy is to charge most swaps in the final asset, while explicitly documented exceptions charge the claimable asset before a mint, stake, or redeem operation.

`WstAlphaForWstAlpha` instead deducts the fee from the source vault units before redeeming them. The remaining source units are converted to TAO and deposited into the destination vault, and the resulting destination shares are delivered without a final-asset fee deduction. The retained fee is therefore source wstAlpha, not destination wstAlpha.

This produces a concrete accounting and integration mismatch: the configured fee destination and amount do not follow the documented policy, and event consumers or fee accounting systems that expect final-asset fees will misclassify the retained value.

**Impact:**
Users receive a destination-vault amount calculated from source units after the fee, rather than a final-asset amount reduced by the configured fee. The contract retains source wstAlpha as fee inventory, and event consumers expecting final-asset fee accounting observe an incorrect asset and potentially incorrect amount.

**Exploit Path:**
**Preconditions:** The route uses two valid, distinct wstAlpha vaults and `feeBps > 0`; the swap otherwise satisfies the route's vault, slippage, allowance, and deadline checks.

1. A user calls `swap` with kind `WstAlphaForWstAlpha`, distinct source and destination netuids, and `feeBps > 0`.

2. `_pullWst` receives the source shares and `_takeFee` removes whole source vault units before redemption.

3. Only the net source units are redeemed to TAO and deposited into the destination vault; the destination shares are then transferred to the user without another fee deduction.

4. The source wstAlpha fee remains on the contract, so the actual fee asset and amount differ from the documented final-asset fee behavior.

**Recommendation:**
Charge the fee after conversion, in destination shares:

```solidity
uint256 grossShares =
    IERC20(s.vaultOut).balanceOf(address(this)) - sharesBefore;
uint256 netShares;
(netShares, fee) = _takeFee(grossShares);
require(netShares >= s.minAmountOut, TaoAlphaSwapV2__SwapAmountTooLow());
IERC20(s.vaultOut).safeTransfer(_payer(), netShares);
```

If source-unit charging is intentional, update the route documentation and event semantics to identify `WstAlphaForWstAlpha` as an explicit pre-redeem exception, including that `fee` is denominated in source wstAlpha units.

---

---

#### M-28: No-op token transferFrom permits protocol-held token balances to fund swaps
**Location:** `TaoAlphaSwapV2:_pullAndUnwrapToNative:773-785`  
**Severity:** Medium | **Confidence:** 94%

**Root Cause:**
The input-pull path should establish that the swap contract actually received the tokens it is about to approve to the router. SafeERC20 only checks the external call's success and return encoding; it does not prove that balances changed by the requested amount.

A token can therefore report a successful transferFrom from the caller without transferring anything. _pullAndUnwrapToNative then approves the router for amountIn, and the router can draw that amount from TaoAlphaSwapV2's pre-existing token balance.

Because the contract retains protocol fees in ERC-20 balances, a malicious token and a permissionless swap call can convert those balances into WTAO, native TAO, or another delivered asset for the attacker.

**Impact:**
An attacker-controlled token implementation can cause TaoAlphaSwapV2 to spend its existing balance of that token without receiving input from the attacker. The resulting WTAO or native output is delivered to the attacker, draining protocol-held fee inventory for that asset.

**Exploit Path:**
**Preconditions:** TaoAlphaSwapV2 holds a balance of a token accepted as tokenIn, and the router has a usable pool for that token and WTAO. The token must return successful transferFrom results without debiting the attacker while permitting the router's transfer from the swap contract.

1. A previous swap leaves an attacker-controlled ERC-20 token as TaoAlphaSwapV2's retained fee balance.

2. The attacker calls a token-in route with amountIn within that retained balance.

3. transferFrom from the attacker returns true but does not move tokens; the router is nevertheless approved for amountIn.

4. The router transfers TaoAlphaSwapV2's retained tokens, produces WTAO, and the route delivers the resulting value to the attacker.

**Additional context:**

- The resulting stolen pre-existing token balance can flow through the native-output conversion path and be paid out as real native TAO.
- Also affects: `_swapExactInput`.

**Recommendation:**
Before:
```solidity
    function _pullAndUnwrapToNative(
        address tokenIn,
        uint256 amountIn,
        uint24 poolFee
    ) private returns (uint256 nativeAmount) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(tokenIn != address(0), TaoAlphaSwapV2__InvalidCall());
        if (tokenIn == address(i_WTAO)) {
            IERC20(address(i_WTAO)).safeTransferFrom(_payer(), address(this), amountIn);
            i_WTAO.withdraw(amountIn);
            return amountIn;
        }
        IERC20(tokenIn).safeTransferFrom(_payer(), address(this), amountIn);
        uint256 wBefore = i_WTAO.balanceOf(address(this));
        _swapExactInput(tokenIn, address(i_WTAO), amountIn, 0, poolFee, address(this));
        nativeAmount = i_WTAO.balanceOf(address(this)) - wBefore;
        require(nativeAmount > 0, TaoAlphaSwapV2__InvalidAmount());
        i_WTAO.withdraw(nativeAmount);
    }
```

After:
```solidity
    function _pullAndUnwrapToNative(
        address tokenIn,
        uint256 amountIn,
        uint24 poolFee
    ) private returns (uint256 nativeAmount) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(tokenIn != address(0), TaoAlphaSwapV2__InvalidCall());
        if (tokenIn == address(i_WTAO)) {
            IERC20(address(i_WTAO)).safeTransferFrom(_payer(), address(this), amountIn);
            i_WTAO.withdraw(amountIn);
            return amountIn;
        }
        uint256 beforeBal = IERC20(tokenIn).balanceOf(address(this));
        IERC20(tokenIn).safeTransferFrom(_payer(), address(this), amountIn);
        uint256 received = IERC20(tokenIn).balanceOf(address(this)) - beforeBal;
        require(received == amountIn, TaoAlphaSwapV2__InvalidAmount());
        uint256 wBefore = i_WTAO.balanceOf(address(this));
        _swapExactInput(tokenIn, address(i_WTAO), amountIn, 0, poolFee, address(this));
        nativeAmount = i_WTAO.balanceOf(address(this)) - wBefore;
        require(nativeAmount > 0, TaoAlphaSwapV2__InvalidAmount());
        i_WTAO.withdraw(nativeAmount);
    }
```

---

---

#### M-29: Gasless AlphaStake input orders to non-Subtensor destinations are rejected
**Location:** `FullSettlerV2:_decodeGasless:400-410`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
Gasless AlphaStake exit orders should be accepted when Alpha is unstaked on the origin chain, converted to the escrow asset, and delivered to a different destination chain. The destination chain does not determine whether AlphaStake is being used as an input or an output.

The shared `_decodeGasless` implementation instead rejects operation type 1 whenever the destination is not the configured Subtensor chain. This check runs before `TaoFullSettlerV2._transferInputTokens` can execute its origin-side Alpha unstake path.

As a result, all gasless AlphaStake exits from Subtensor to other chains are unexecutable through `openFor`, creating a deterministic availability failure in that supported settlement path.

**Impact:**
Gasless users cannot use AlphaStake positions as input for cross-chain orders from Subtensor to another destination chain. The failure is deterministic and affects the gasless flow, although a user may still use a separate on-chain `open` path if available.

**Exploit Path:**
**Preconditions:** A `TaoFullSettlerV2` is deployed on the Subtensor origin chain, and a user signs a gasless AlphaStake input order whose destination chain differs from `i_subtensorChainId`.

1. A user signs a gasless order on Subtensor with `subtensorData.operationType = 1` and `destinationChainId = 1` for Ethereum.

2. A relayer submits the order to `TaoFullSettlerV2.openFor` with the valid user signature.

3. `_decodeGasless` reads operation type 1 and requires the destination to equal `i_subtensorChainId`.

4. The requirement fails, so the order reverts before Alpha is unstaked, swapped, or escrowed.

**Additional context:**

- The rejected flow specifically covers unstaking on a Subtensor origin and settling the resulting escrowed asset on Ethereum or another supported remote chain.
- The restriction blocks all gasless AlphaStake exits from Subtensor to external chains.
- The failure occurs before TaoFullSettlerV2 can execute its origin-side unstake and swap logic.
- Also affects: `FullSettlerV2`.

**Recommendation:**
Remove the destination-based rejection from the shared gasless decoder and validate the operation in the concrete settler:
```solidity
// FullSettlerV2._decodeGasless: decode and validate canonical data only.
// TaoFullSettlerV2 override or hook:
if (operationType == uint256(SubtensorOperation.AlphaStake)) {
    // Permit origin-side AlphaStake exits to any valid destination.
    // Apply output-staking checks only when this settler is processing an output path.
}
```

Alternatively, encode an explicit direction field in `SubtensorData` and require the direction to match the origin-side or destination-side execution path.

---

---

#### M-30: Variable bridge deductions can make previously escrowed orders unbridgeable
**Location:** `FullSettlerV2:_bridgeFundsToSettlementChain:1088-1120`  
**Severity:** Medium | **Confidence:** 87%

**Root Cause:**
The intended behavior is for every opened cross-chain order to remain bridgeable when its escrow is later sent to the settlement chain. The protocol should reserve enough token-denominated bridge buffer to preserve the principal or should explicitly handle any route deduction without blocking accounting.

The actual code fixes the principal and fee balances at collection time, but the bridge's received amount is determined later. The send uses the principal as its minimum receipt and the selected fee amount as the only extra buffer. Root accounting rejects any shortfall larger than that buffer, while the origin has no order-level mechanism to add additional token liquidity for the route.

A route whose later effective deduction exceeds the available buffer can therefore leave escrow stranded and prevent solver repayment liquidity from being credited. This is a protocol-availability and accounting issue, not a direct permissionless theft path.

**Impact:**
Cross-chain escrow can remain stranded when the bridge's effective token deduction exceeds the available fee buffer. Solver repayment liquidity is delayed until another source of fee liquidity or an administrative recovery path is used.

**Exploit Path:**
**Preconditions:** A cross-chain route can deliver less than `amountLD`, and the resulting token shortfall exceeds the `feeAmount` available for the batch.

1. Cross-chain orders are opened with principal recorded in `balanceEscrowed` and zero or minimal amounts recorded in `balanceInFees`.

2. Before bridging, the selected Stargate route produces a token-denominated deduction larger than the available fee buffer.

3. The bridger calls `sendFundsToSettlementChain`; the bridge either fails its `minAmountLD = paymentAmount` requirement or delivers a shortfall exceeding `feeAmount`.

4. Root accounting reverts or the bridge call fails, leaving the origin escrow uncredited at RootSettler and delaying solver claims.

**Additional context:**

- The failure is especially apparent when feeAmount is zero, because any positive token-denominated bridge deduction makes receipt fall below paymentAmount on a Stargate route.
- The failure can leave an already-filled order unbridgeable because the repayment transfer is attempted independently after settlement.
- The accounting impact also appears in RootSettler, where a shortfall is accepted only when expectedFeeAmount can absorb it.
- The zero-fee case makes the failure immediate because amountLD and minAmountLD are identical.
- The issue also affects orders whose later route deduction exceeds the nominal fee buffer even when feeAmount is nonzero.
- Zero protocol fees and integer fee truncation make the zero-buffer state part of normal operation.
- The defect can prevent an already-filled order from being bridged when the configured route charges token-denominated fees.
- The defect is deterministically exposed when protocolFeeBps is zero, because no token-denominated fee buffer exists to absorb any positive bridge deduction.
- Also affects: `_bridgeFundsToSettlementChain:bridge SendParam construction`.
- Also impacts: Filled orders with zero fee buffer can remain unbridgeable on fee-charging routes. Solver repayment is delayed or blocked until unrelated fee-bearing liquidity subsidizes the transfer or an operational recovery is performed.
- Also impacts: Cross-chain settlement transfers can fail when Stargate applies a token-denominated delivery reduction larger than the supplied fee buffer. The escrow accounting rolls back with the reverted transaction, but solver repayment liquidity is delayed and the normal settlement path cannot complete for tha

**Recommendation:**
Reserve or validate a route-specific buffer before sending:

```solidity
uint256 requiredBuffer = quoteBridgeTokenBuffer(paymentAmount, feeAmount);
require(feeAmount >= requiredBuffer, FullSettler__InsufficientBridgeBuffer());
uint256 totalAmount = paymentAmount + requiredBuffer;
```

Alternatively, change root accounting to credit the actual payment amount and separately record a bounded shortfall, rather than reverting `lzCompose` whenever the bridge deduction exceeds the nominal protocol fee.

---

---

#### M-31: Native-output swap to the settler address leaves WETH stranded
**Location:** `FullSettlerV2:_swapTokens:512-516`  
**Severity:** Medium | **Confidence:** 97%

**Root Cause:**
A native-output order should deliver exactly `order.outputAmount` of native currency to the canonical recipient after the destination swap.

When the router path is used, the router sends WETH to FullSettlerV2 because the router cannot directly deliver native currency. The code should therefore unwrap that WETH and forward the resulting native value. Instead, it skips both operations when the recipient happens to equal the settler contract.

The order is still marked as filled, so the user cannot retry it and the output remains as WETH in the settler. No shown accounting bucket or recovery function assigns that WETH to the recipient.

**Impact:**
A valid order whose recipient is the FullSettlerV2 contract can be marked filled without delivering its native output. The output WETH remains in protocol custody and is not included in the ordinary refund or fee accounting.

**Exploit Path:**
**Preconditions:** An order is opened with native output and `recipient == address(fullSettler).toBytes32()`, and the solver fills through the exact-output swap path.

1. The user opens an order with `outputToken = NATIVE_TOKEN` and `recipient = bytes32(uint256(uint160(address(fullSettler))))`.

2. The solver calls `fill` with valid `FillData` and swap data; the router sends the exact output as WETH to FullSettlerV2.

3. `_swapTokens` observes native output but skips `i_WETH.withdraw` because `recipientAddress == address(this)`.

4. `fill` completes and records the order as filled, while the user receives no native funds and the WETH remains in the settler.

**Additional context:**

- For native-output swaps, WETH can remain stranded because the unwrap and forwarding branch is skipped when the recipient is the settler.

**Recommendation:**
Reject self-recipient orders during opening:

```solidity
require(
    inputOrderData.recipient != address(this).toBytes32(),
    FullSettler__InvalidRecipient()
);
```

Alternatively, remove the address comparison and always unwrap and send the native output:

```solidity
if (isOutputNative) {
    i_WETH.withdraw(order.outputAmount);
    (bool success,) = payable(recipientAddress).call{
        value: order.outputAmount
    }("");
    require(success, FullSettler__TransferFailed());
}
```

---

---

#### M-32: Zero-address native outputs are accepted but cannot be filled
**Location:** `FullSettlerV2:_executeFill:869-901`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is that the token representation emitted in the resolved ERC-7683 order is the same representation used by the destination settler to determine how payment is made. A zero token address is the standard native-output convention used by the interface, so an order accepted with that value must be executable as a native transfer.

The actual code accepts outputToken == address(0) and advertises it in _getResolvedOrder, but _executeFill recognizes only the separate NATIVE_TOKEN sentinel:

```solidity
bool isNativeOutput = order.outputToken == NATIVE_TOKEN;
bool isWethOutput = order.outputToken == address(i_WETH);
require(isNativeOutput || isWethOutput, FullSettler__InvalidCall());
```

Thus, native value cannot satisfy the order and the fallback ERC-20 branch targets address(0). This creates accepted orders that no solver can fill, locking the user's escrow until deadline and refund processing.

**Impact:**
Orders using the ERC-7683 zero-address native-token convention become unfillable and remain escrowed until the fill deadline, after which a role-authorized refund is required.

**Exploit Path:**
**Preconditions:** None beyond a reachable order whose outputToken is address(0), inputAmount and outputAmount are nonzero, and the destination chain is configured.

1. A user calls open with inputToken == i_usdcAddress, a nonzero inputAmount, outputToken == address(0), and a nonzero outputAmount.

2. _validateOpenOrder accepts the order and _getResolvedOrder publishes a zero-address output token.

3. A solver calls fill with msg.value == outputAmount; _executeFill rejects because address(0) is not NATIVE_TOKEN or WETH.

4. The order remains deposited until fillDeadline and can only be recovered through the authorized refund path.

**Recommendation:**
Normalize the zero address to the internal sentinel during order mapping, or recognize both representations in every native-output branch. For example:

```solidity
bool isNativeOutput =
    order.outputToken == NATIVE_TOKEN || order.outputToken == address(0);
bool isWethOutput = order.outputToken == address(i_WETH);
require(isNativeOutput || isWethOutput, FullSettler__InvalidCall());
```

The same normalization must also be applied when constructing resolved outputs and when validating native-output-specific Subtensor operations.

---

---

#### M-33: Protocol fee is deducted from the swap minimum after the minimum is enforced
**Location:** `FullSettlerV2:_swapOnRouter:530-565`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The origin swap should guarantee the amount that remains after protocol fees are deducted. The configured input amount is used as the swap's minimum output and should therefore represent the required post-fee escrow, or the code should explicitly distinguish gross and net amounts.

The current implementation checks the minimum before charging the fee. `_swapOnRouter` accepts an output equal to `orderData.inputAmount`, while `_collectInputTokens` later reduces that amount by `protocolFeeBps` before crediting escrow.

Consequently, an order can be opened with a net escrow below its requested minimum. This creates an accounting and pricing mismatch for users and leaves less liquidity available for solver settlement than the order parameters imply.

**Impact:**
Users can open swapped-input orders with less net escrow than the amount supplied as the USDC minimum. This reduces the amount available to fund the solver's eventual repayment and makes the minimum amount semantics inconsistent.

**Exploit Path:**
**Preconditions:** A nonzero protocol fee is configured and accepted by the order's `maxProtocolFeeBps`. The order uses the router input path and the swap returns exactly, or close to, the configured minimum.

1. Configure `protocolFeeBps = 100` and open a router-based order with `inputAmount = 100 USDC`.

2. The V3 router returns exactly 100 USDC, satisfying `amountOutMinimum`.

3. `_collectInputTokens` calculates a 1-USDC fee and changes the accounted input amount to 99 USDC.

4. The order is recorded and emitted with 99 USDC of escrow, despite the 100-USDC minimum having passed.

**Recommendation:**
Gross up the router minimum when `inputAmount` represents the desired net escrow:
```solidity
uint256 feeBps = protocolFeeBps;
uint256 grossMinimum = feeBps == 0
    ? orderData.inputAmount
    : Math.ceilDiv(orderData.inputAmount * 10_000, 10_000 - feeBps);

amountOut = router.exactInputSingle(
    paramsWithMinimum(grossMinimum)
);
```

Alternatively, retain the current gross minimum semantics but rename and document the field so callers do not treat it as a post-fee floor. The preferred fix is to enforce the net minimum directly.

---

---

#### M-34: Successful fills leave orderStatus in Deposited state
**Location:** `FullSettlerV2:fill:140-160 and OftFullSettlerV2:_settleSameChain:1-10`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The intended lifecycle is Deposited for an open order, Claimed after a successful fill, and Refunded after an expired unfilled order is refunded. Both the fill and refund paths should update the same canonical orderStatus field.

The fill path instead writes only fillRecords. Neither FullSettlerV2.fill nor OftFullSettlerV2._settleSameChain assigns OrderStatus.Claimed, so orderStatus remains Deposited after the order has been paid and marked filled.

Although fillRecords prevents a later refund, it is a separate sentinel and does not correct the stale lifecycle state. This creates a demonstrated state inconsistency for every successful fill and can cause future status-based logic or off-chain accounting to treat settled orders as still outstanding.

**Impact:**
The canonical order status is incorrect after every successful fill. Any status-based accounting, monitoring, or future contract logic that treats Deposited as outstanding can misclassify already-settled orders.

**Exploit Path:**
**Preconditions:** A valid order must be opened and successfully filled through FullSettlerV2.fill; same-chain settlement additionally requires the OftFullSettlerV2 path.

1. A user calls open; orderStatus[orderId] becomes Deposited.

2. A solver with SOLVER_ROLE calls fill for the order; fillRecords[orderId] is set and the recipient receives the output.

3. Same-chain settlement, if applicable, moves principal and fees but does not modify orderStatus.

4. orderStatus[orderId] still returns Deposited, while refund is blocked only because fillRecords is nonzero.

**Additional context:**

- Also affects: `FullSettlerV2`.
- Also impacts: Successfully filled orders remain in the Deposited status, creating inconsistent on-chain state and misleading consumers that rely on orderStatus rather than fillRecords.

**Recommendation:**
Update the status in fill after execution and settlement succeed.

```solidity
_executeFill(order, solver, recipientAddress, fillData.swapData);
if (order.originChainId == order.destinationChainId) {
    _settleSameChain(order, fillData.payTo);
}
orderStatus[orderId] = OrderStatus.Claimed;
```

If cross-chain fills are intentionally not meant to use this status, document and enforce that model consistently; otherwise apply the same transition to all successful fill paths.

---

---

#### M-35: Order identity omits the origin settler address
**Location:** `FullSettlerV2:_orderId:740-744`  
**Severity:** Medium | **Confidence:** 95%

**Root Cause:**
An order identifier should uniquely identify an order across all origin settler instances that can target the same destination settler. Including only the origin chain ID is insufficient when multiple settler contracts can operate on that chain.

The current identifier hashes `OrderData` without the origin settler address. Because each origin settler maintains its own `orderNonce`, two contracts can independently assign the same nonce and create identical `OrderData` values. Their order IDs and destination calldata are then indistinguishable.

The destination's single `fillRecords` mapping accepts only the first fill for that shared ID. The second escrowed order cannot be filled normally, creating a cross-instance accounting and liveness inconsistency during ordinary coexistence or migration.

**Impact:**
Two independently escrowed orders can share one destination order ID. After one is filled, the other cannot be filled because `fillRecords[orderId]` is already set, leaving one funded order dependent on manual recovery or refund handling.

**Exploit Path:**
**Preconditions:** Two V2 origin settlers must be active on the same chain, point to the same destination settler, and produce identical canonical order fields with matching local nonces. Both orders must be funded before the destination fill is attempted.

1. Origin settler A opens an order with canonical data D and local nonce N, producing order ID X and escrow liability A.

2. Origin settler B opens the same canonical data D with its own local nonce N, also producing X and escrow liability B.

3. A solver fills X through the shared destination settler; `fillRecords[X]` is set.

4. The second order attempts to fill using the same X and reverts as already executed, leaving one independently funded order unfilled.

**Additional context:**

- The collision can arise during ordinary coexistence or migration of multiple origin settler instances, causing the second escrowed order to lose its normal fill path.
- The destination rejects the second order with FillAlreadyExecuted even though its origin escrow and status are independent.
- The collision is described as two origin settlers contending for the same destination fillRecords entry even when their otherwise identical orders are independently valid.
- The same cross-deployment collision is illustrated using equal local nonces and a shared destination, with the second order becoming dependent on delayed refund processing.
- The collision can occur when multiple origin settler instances operate on the same chain and independently reuse local nonces.
- The destination's single fillRecords entry lets filling one legitimate order block the other.

**Recommendation:**
Bind the origin settler address into the identifier.

```solidity
function _orderId(OrderData memory order) internal view returns (bytes32) {
    return keccak256(abi.encode(address(this), order));
}
```

Update all paths that reconstruct or verify IDs, including `resolve`, `fill`, `refund`, and off-chain order construction, to use the same domain-separated hash.

---

---

#### M-36: Zero-output orders can enter Deposited state and cannot be filled
**Location:** `FullSettlerV2:_validateOpenOrder:754-787`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
Order creation should accept only intents that have a meaningful destination obligation and can reach the normal fill path. In particular, outputAmount should be nonzero whenever inputAmount is nonzero.

_validateOpenOrder currently checks only the input amount:

```solidity
require(inputOrderData.inputAmount != 0, FullSettler__InvalidAmount());
_validateEscrowToken(inputOrderData);
_validateOpenOrder(...);
```

The fill path later applies an independent `require(order.outputAmount != 0, ...)`. Consequently, zero-output orders are recorded as Deposited even though every fill reverts, leaving the order dependent on expiry and refund processing.

**Impact:**
Users can create orders that no solver can fill. Their escrow remains locked until the fill deadline and subsequent refund processing, while solvers and relayers may waste gas attempting the impossible fill.

**Exploit Path:**
**Preconditions:** A user or signed gasless order supplies a nonzero inputAmount and outputAmount == 0 in otherwise valid order data.

1. A user calls open with valid order data, nonzero inputAmount, and outputAmount == 0.

2. _validateOpenOrder succeeds, the input is escrowed, and orderStatus[orderId] becomes Deposited.

3. A solver calls fill for the emitted order, but fill reverts on require(order.outputAmount != 0).

4. The escrow remains locked until fillDeadline and must then be refunded by REFUNDER_ROLE.

**Additional context:**

- The zero-output condition is explicitly framed as a user-selected invalid value that causes a temporary escrow lock rather than a third-party denial of service.
- The defect causes a deposited order to remain unfillable until the fill deadline and refund.
- The issue is presented as a direct origin-versus-destination state-consistency failure.
- The same missing check is described using the explicit origin validation location.
- The order ID commits the zero output amount, so filler-controlled data cannot repair it.
- Highlights the resulting escrow lock until the deadline and privileged refund process; the order remains unavailable despite having been accepted and funded.
- Also affects: `_validateOpenOrder:input-amount`.
- Also affects: `deadline checks`.

**Recommendation:**
Add the same nonzero output invariant to _validateOpenOrder.

```solidity
require(inputOrderData.inputAmount != 0, FullSettler__InvalidAmount());
require(inputOrderData.outputAmount != 0, FullSettler__InvalidAmount());
_validateEscrowToken(inputOrderData);
```

The check should occur before _collectInputTokens so invalid orders never transfer funds or enter Deposited state.

---

---

#### M-37: AlphaStake orders accept a zero delegator hotkey and become unfillable
**Location:** `FullSettlerV2.sol:_validateSubtensorDataForOpen:400-438`  
**Severity:** Medium | **Confidence:** 97%

**Root Cause:**
An AlphaStake order should contain a registered, nonzero delegator hotkey so the destination settler can add stake to the intended Subtensor position. Open-time validation should reject malformed staking metadata before accepting user funds.

The current validation checks the operation type, output asset, netuid, and recipient coldkey, but omits the delegatorHotkey field. An order with a zero delegator hotkey therefore passes open(), transfers USDC into escrow, and is marked Deposited. During fulfillment, TaoFullSettlerV2 forwards that zero hotkey to the staking precompile, which rejects the call.

This leaves the order unfillable and keeps the user's escrow locked until the deadline and subsequent privileged refund operation. The resulting delay is a temporary fund freeze rather than a direct theft.

**Impact:**
A malformed AlphaStake order can lock the user's escrowed USDC until its fill deadline expires and a privileged refunder processes the refund. The order is not fillable because the destination staking call uses an invalid zero hotkey.

**Exploit Path:**
**Preconditions:** The order targets the Subtensor chain and contains operationType == AlphaStake with delegatorHotkey == bytes32(0). The user must supply or sign the malformed order and escrow input tokens.

1. Submit an AlphaStake order to open() with operationType = 1, delegatorHotkey = bytes32(0), a valid netuid, a nonzero recipientColdkey, and a valid USDC input.

2. _validateSubtensorDataForOpen accepts the payload, _collectInputTokens escrows the USDC, and orderStatus[orderId] becomes Deposited.

3. A solver calls fill(); TaoFullSettlerV2 invokes addStakeOnBehalf with the zero delegatorHotkey, causing the 0x805 staking precompile call to revert.

4. The order cannot be filled and remains escrowed until fillDeadline, after which REFUNDER_ROLE must call refund().

**Additional context:**

- The invalid hotkey is forwarded to addStakeOnBehalf and causes the destination staking precompile to revert.
- The resulting escrow remains unavailable until deadline and refund despite the malformed staking metadata being detectable at open.
- The destination fill path can also defensively reject a zero hotkey before invoking `addStakeOnBehalf`, protecting orders created before the origin-side validation is deployed.
- Also affects: `_validateSubtensorDataForOpen:approximately 700-760`.
- Also impacts: Users can create accepted AlphaStake orders that cannot be filled. Their escrow remains deposited until the fill deadline and subsequent authorized refund processing, creating a temporary lock and operational burden without providing an attacker with direct theft.

**Recommendation:**
Reject a zero delegator hotkey when validating AlphaStake metadata:

```solidity
if (operationType == 1) {
    bytes32 delegatorHotkey;
    assembly ("memory-safe") {
        delegatorHotkey := mload(add(subtensorData, 96))
    }
    require(delegatorHotkey != bytes32(0), FullSettler__InvalidCall());
}
```

The same invariant can also be enforced in TaoFullSettlerV2 before calling addStakeOnBehalf, providing destination-side protection for orders created by older deployments.

---

---

#### M-38: Gasless settlement and swap authorization do not support EIP-1271 wallets
**Location:** `FullSettlerV2:_verifyGaslessSignature:650-676`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The gasless order path should accept any authorization validly issued by the order's user, including authorization from an EIP-1271 smart-contract wallet. The wallet address is the logical user and may hold the input tokens and approvals.

The actual implementation only accepts an ECDSA signature whose recovered EOA exactly equals order.user. It never checks EIP-1271 isValidSignature, so a wallet-controlled signature is rejected when the recovered signer is an owner EOA rather than the wallet contract.

This prevents smart-contract-wallet users from entering relayer-submitted order and swap flows. The same incompatibility exists independently in TaoAlphaSwapV2.swapFor.

**Impact:**
Contract-wallet users cannot use relayer-submitted gasless orders or swapFor authorizations, even when their wallet validly authorizes the exact EIP-712 digest and holds the required assets. This is a real compatibility and functionality failure without direct fund theft.

**Exploit Path:**
**Preconditions:** A user relies on an EIP-1271 smart-contract wallet for a gasless openFor or swapFor authorization.

1. A smart-contract wallet W approves the settler and authorizes a gasless order whose order.user is W.

2. A relayer calls FullSettlerV2.openFor with the wallet authorization.

3. _verifyGaslessSignature computes the digest and ECDSA.recover returns the wallet owner's EOA, not W.

4. The equality check fails and the order is never opened; swapFor has the same failure mode for relayed swaps.

**Additional context:**

- The corresponding TaoAlphaSwapV2._verifySwapForSignature path must receive the same EIP-1271-compatible verification change.
- The incompatibility also affects TaoAlphaSwapV2.swapFor, not only FullSettlerV2 gasless orders.
- Valid smart-contract-wallet orders revert before escrow or nonce state changes, excluding those users from relayed settlement without enabling unauthorized transfers.
- TaoAlphaSwapV2.swapFor preserves the nonce, domain separator, and complete instruction hash correctly; only the ECDSA-only signer validation prevents ERC-1271 authorizations.
- Also affects: `_verifyGaslessSignature:~370-390`.
- Also affects: `TaoAlphaSwapV2:_verifySwapForSignature`.
- Also affects: `TaoAlphaSwapV2:swapFor`.

**Recommendation:**
Add a common validator that supports EOAs and EIP-1271 wallets.

```solidity
function _isValidSignature(address signer, bytes32 digest, bytes calldata sig)
    internal
    view
    returns (bool)
{
    if (signer.code.length == 0) return ECDSA.recover(digest, sig) == signer;
    (bool ok, bytes memory ret) = signer.staticcall(
        abi.encodeWithSignature("isValidSignature(bytes32,bytes)", digest, sig)
    );
    return ok && ret.length >= 4 && bytes4(ret) == 0x1626ba7e;
}
```

Replace the direct ECDSA equality checks in both verification functions with this validator.

---

---

#### M-39: Gasless order resolution incorrectly requires the order to be the user's current nonce
**Location:** `FullSettlerV2:_decodeGasless:491-517`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is for resolveFor to provide a deterministic, read-only representation of a gasless order so solvers and external systems can inspect orders before deciding whether to submit them. Execution-specific checks such as whether the nonce is currently executable belong in openFor.

Actual behavior is that resolveFor delegates to _decodeGasless, which unconditionally applies the execution nonce check:

```solidity
require(order.nonce == userNonce[order.user], FullSettlerV2__InvalidNonce());

(inputOrderData, destinationSettler_) = _decodeAndValidateOrder(...);
```

Because openFor increments userNonce after consuming an order, the same order cannot be resolved after opening, and future sequential orders cannot be resolved before their turn.

This prevents normal off-chain solver workflows without providing any corresponding security benefit to the view function. The nonce check should remain on the state-changing path but not gate canonical resolution.

**Impact:**
Solvers, relayers, indexers, and quoting systems cannot resolve valid future or already-open gasless orders through resolveFor. This disrupts batching, pre-trade evaluation, and verification of in-flight orders.

**Exploit Path:**
**Preconditions:** None — permissionless, any reachable state.

1. The user signs gasless orders with nonce 0 and nonce 1; userNonce[user] is initially 0.

2. A solver calls resolveFor for nonce 1 to quote or batch the future order; _decodeGasless reverts because 1 != 0.

3. openFor executes nonce 0 and updates userNonce[user] to 1.

4. Any later resolveFor call for the already-open nonce-0 order reverts because 0 != 1, preventing ordinary indexing and fill verification.

**Additional context:**

- An already-opened order cannot be resolved because opening advances the user's nonce.
- Queued future-nonce orders cannot be resolved before their execution turn.
- Also affects: `FullSettlerV2:resolveFor`.

**Recommendation:**
Use a parameter or separate helper so only openFor performs the current-nonce check:

```solidity
function openFor(...) external {
    _decodeGasless(order, originFillerData, true);
    // consume nonce and open the order
}

function resolveFor(...) external view returns (...) {
    _decodeGasless(order, originFillerData, false);
}
```

```solidity
if (checkNonce) {
    require(order.nonce == userNonce[order.user], FullSettlerV2__InvalidNonce());
}
```

---

---

#### M-40: Root settlement events use receive time as sentAtTimestamp on the direct path
**Location:** `SettlementChainFullSettlerV2:_bridgeFundsToSettlementChain:20-25 and RootSettler:_accountIncomingFunds:580-610`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The `FundsReceived` event should expose a timestamp with one stable meaning across all settlement transports. In the LayerZero path, the timestamp is encoded by the source settler and carried through the compose payload as the origin send time.

The direct settlement-chain override instead calls `fundsReceived` with `block.timestamp`, which is the timestamp at which the direct transfer is processed on the settlement chain. RootSettler stores and emits this value under the same `sentAtTimestamp` name.

The result is a silent semantic mismatch: structurally identical events represent different points in time. Off-chain settlement, monitoring, and reconciliation systems that rely on this field can misattribute transfer timing and ordering for direct-path funds.

**Impact:**
Indexers and settlement tooling cannot consistently interpret `sentAtTimestamp` as the origin send time. Direct-path records are labeled with receive time, which can produce incorrect latency, ordering, attribution, and reconciliation data.

**Exploit Path:**
**Preconditions:** A settlement-chain deployment uses `SettlementChainFullSettlerV2`, and funds are credited through its direct `fundsReceived` path rather than the LayerZero compose path.

1. A bridger calls `sendFundsToSettlementChain` on `SettlementChainFullSettlerV2` with payment and fee amounts.

2. The override transfers USDC to RootSettler and calls `fundsReceived(..., block.timestamp, ...)`.

3. RootSettler forwards the supplied timestamp to `_accountIncomingFunds` and emits `FundsReceived`.

4. A consumer interprets the field as an origin send timestamp, although this record contains settlement-chain processing time, producing inconsistent timing data versus LayerZero records.

**Recommendation:**
Use separate fields for source and destination timing, or rename the direct-path argument to reflect its actual meaning.

```solidity
_accountIncomingFunds(
    transferKey,
    fromChain,
    bundleId_,
    0, // unknown source-send timestamp on the direct path
    paymentAmount,
    feeAmount,
    totalAmount,
    true
);
```

Preferably extend the event and internal function with both values:

```solidity
event FundsReceived(
    bytes32 key,
    uint256 fromChain,
    uint256 bundleId,
    uint256 sentAtTimestamp,
    uint256 receivedAtTimestamp,
    uint256 payment,
    uint256 fee,
    uint256 actualReceived
);
```

---

---

#### M-41: Gasless AlphaStake input orders are unreachable on the Subtensor settler
**Location:** `FullSettlerV2:_decodeGasless:690-716`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is for gasless and on-chain order-opening paths to accept the same valid AlphaStake input orders and apply the same destination constraints.

The actual gasless path applies two mutually exclusive checks. `_decodeAndValidateOrder` rejects a destination equal to `block.chainid`, while `_decodeGasless` later requires AlphaStake operation type 1 to use `i_subtensorChainId`. When the settler is deployed on Subtensor, those two chain IDs are equal, leaving no destination that satisfies both checks.

This is a reachable functionality failure rather than a fund-theft path: a user can sign the order and a permissionless relayer can submit it, but every such submission reverts before escrow or nonce advancement completes.

**Impact:**
Valid signed AlphaStake input orders cannot be opened through openFor on the Subtensor settler. The workflow reverts without moving funds, while the corresponding on-chain open path can reach the AlphaStake input logic.

**Exploit Path:**
**Preconditions:** TaoFullSettlerV2 is deployed on the configured Subtensor chain with i_subtensorChainId == block.chainid, and a user has a valid signed AlphaStake gasless order.

1. A user signs an AlphaStake gasless order with operationType 1 and destinationChainId equal to the configured Subtensor chain.

2. A relayer calls openFor; _decodeAndValidateOrder invokes _validateSameChain and reverts because destinationChainId equals block.chainid.

3. If the destination is changed to another chain, the later _decodeGasless check reverts because operationType 1 requires destinationChainId == i_subtensorChainId.

4. The order never reaches _collectInputTokens, so no escrow is created and the gasless AlphaStake workflow is unusable.

**Additional context:**

- The contradiction is specifically demonstrated on a Subtensor deployment, where requiring the Subtensor chain ID conflicts directly with the generic same-chain rejection.

**Recommendation:**
Use operation-aware same-chain validation so AlphaStake input orders are not rejected before the gasless routing check:

```solidity
function _validateSameChain(InputOrderData memory input) internal view virtual {
    if (input.subtensorData.length >= 32 && _operationType(input.subtensorData) == 1) {
        return;
    }
    require(input.destinationChainId != block.chainid, FullSettler__WrongChain(input.destinationChainId));
}
```

Alternatively, remove the duplicated AlphaStake destination rule from `_decodeGasless` and implement one shared validation rule used by both open paths.

---

---

#### M-42: resolve computes a fee-adjusted orderId while open stores a gross-input orderId
**Location:** `FullSettlerV2:resolve:390-400 and FullSettlerV2:open:180-195`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is that resolve/resolveFor expose the same canonical order and orderId that open/openFor store on-chain. The protocol fee should be deducted consistently before both resolution and order identification.

Currently, resolution computes the ID after subtracting the fee, but opening restores the gross amount after collection:

```solidity
uint256 earnedProtocolFee = _collectInputTokens(inputOrderData);
orderData.inputAmount = inputOrderData.inputAmount;
orderNonce++;
orderData.nonce = orderNonce;
bytes32 orderId = _orderId(orderData);
```

Because _collectInputTokens mutates only its memory parameter, inputOrderData remains gross. The resolved ID therefore differs from the stored ID whenever a fee is charged, and changing protocolFeeBps between calls creates an additional parameter-snapshot inconsistency.

**Impact:**
Solvers and integrators relying on resolve or resolveFor receive an order ID that does not match the ID stored by open or openFor when protocol fees are enabled. The corresponding fill fails, leaving the order deposited until refund processing.

**Exploit Path:**
**Preconditions:** protocolFeeBps is nonzero and an integrator uses resolve or resolveFor to derive the orderId for a subsequently opened order.

1. Set protocolFeeBps to 100 bps and resolve an order with inputAmount=1,000,000; resolve computes the ID using 990,000.

2. Open the order; _collectInputTokens credits the fee but open assigns the original 1,000,000 back to orderData.inputAmount.

3. open stores orderStatus under the ID computed from 1,000,000, not 990,000.

4. A solver fills using the ID returned by resolve; fill recomputes the gross-input ID mismatch and reverts with FullSettler__InvalidOrderId.

**Recommendation:**
before:
    function open(
        OnchainCrossChainOrder calldata order
    ) external payable virtual nonReentrant whenNotPaused {
        (InputOrderData memory inputOrderData, bytes32 destinationSettler_) = _decodeAndValidateOrder(order);

        // This check is done outside _decodeAndValidateOrder so we can reuse the validation on resolve.
        require(inputOrderData.user == msg.sender, FullSettler__InvalidOrderUser());

        OrderData memory orderData =
            _mapInputOrderDataToOrderData(inputOrderData, destinationSettler_, order.fillDeadline);

        uint256 earnedProtocolFee = _collectInputTokens(inputOrderData);

        orderData.inputAmount = inputOrderData.inputAmount;
        orderNonce++;
        orderData.nonce = orderNonce;
        bytes32 orderId = _orderId(orderData);

after:
    function open(
        OnchainCrossChainOrder calldata order
    ) external payable virtual nonReentrant whenNotPaused {
        (InputOrderData memory inputOrderData, bytes32 destinationSettler_) = _decodeAndValidateOrder(order);

        // This check is done outside _decodeAndValidateOrder so we can reuse the validation on resolve.
        require(inputOrderData.user == msg.sender, FullSettler__InvalidOrderUser());

        OrderData memory orderData =
            _mapInputOrderDataToOrderData(inputOrderData, destinationSettler_, order.fillDeadline);

        uint256 earnedProtocolFee = _collectInputTokens(inputOrderData);

        orderData.inputAmount = inputOrderData.inputAmount;
        if (protocolFeeBps != 0) {
            uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
            orderData.inputAmount -= fee;
        }
        orderNonce++;
        orderData.nonce = orderNonce;
        bytes32 orderId = _orderId(orderData);

---

---

#### M-43: Mutable compose gas limit can make already escrowed bridge messages unexecutable
**Location:** `FullSettlerV2:sendFundsToSettlementChain:140-145`  
**Severity:** Medium | **Confidence:** 88%

**Root Cause:**
The intended behavior is for every bridge delivery to provide enough LayerZero compose gas for RootSettler to validate the message and credit payment and fee accounting. A bridge batch should therefore remain executable regardless of later configuration changes once its settlement obligations have been created.

The actual code reads the mutable global value only when the bridge is sent:

```solidity
bytes memory composeMsg = abi.encode(...);
SendParam memory sendParam = SendParam({
    extraOptions: LZComposeOptions.buildComposeOptions(lzComposeGasLimit),
    composeMsg: composeMsg,
    ...
});
```

Consequently, an admin change between escrow and bridging changes the execution budget for funds already represented by the escrow counters. A sufficiently low value can make the destination callback fail and leave the delivered funds outside RootSettler's payment and fee buckets.

**Impact:**
A routine gas-limit change can strand settlement liquidity in an intermediate state and prevent solver payments and fee accounting until a retry or manual recovery occurs.

**Exploit Path:**
**Preconditions:** Escrowed balances exist and have not yet been sent to the settlement chain; an admin sets lzComposeGasLimit below the callback's required gas before BRIDGER_ROLE submits the bridge.

1. Users open orders, causing balanceEscrowed and balanceInFees to increase on the origin settler.

2. DEFAULT_ADMIN_ROLE calls setLzComposeGasLimit with a low but nonzero value such as 21,000.

3. BRIDGER_ROLE calls sendFundsToSettlementChain for those balances; the generated LayerZero options contain the new low gas limit.

4. The message reaches the destination but lzCompose cannot finish, so RootSettler does not credit totalAvailablePayment or totalAvailableFees and manual retry or orphan accounting is required.

**Recommendation:**
Enforce a deployment-tested minimum and reject unsafe updates:

```solidity
uint128 public constant MIN_COMPOSE_GAS = 200_000;

function setLzComposeGasLimit(uint128 value)
    external
    onlyRole(DEFAULT_ADMIN_ROLE)
{
    require(value >= MIN_COMPOSE_GAS, FullSettler__InvalidConfig());
    lzComposeGasLimit = value;
}
```

Alternatively, snapshot the selected gas limit per bridge bundle and use that immutable snapshot when constructing the corresponding send parameters, while retaining a safe lower bound for new bundles.

---

---

#### M-44: Exact-output fill rejects recipient-side token balance mutations
**Location:** `FullSettlerV2:_swapTokens:628-667`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
A swap-based fill should be able to pay any recipient that satisfies the protocol's address validation, including smart contracts. The swap output must be checked against the amount required by the order without assuming that the recipient's balance remains unchanged after receiving tokens.

The implementation instead sends the router output directly to the recipient and compares the recipient's final balance with a pre-swap snapshot:

```solidity
uint256 tokenBefore = IERC20(order.outputToken).balanceOf(recipientAddress);
amountIn = router.exactOutputSingle(params);
uint256 receivedToken = IERC20(order.outputToken).balanceOf(recipientAddress) - tokenBefore;
require(receivedToken == order.outputAmount);
```

A hook-enabled token, a recipient that immediately forwards or stakes tokens, or another balance-mutating behavior causes the measured delta to differ and reverts the entire fill. Because the transaction is atomic, the swap is undone and the order remains unfilled.

**Impact:**
Legitimate fills targeting compatible smart-contract recipients or tokens with recipient-side balance mutations can revert systematically, delaying settlement until refund eligibility and reducing composability with hook-enabled or balance-mutating token integrations.

**Exploit Path:**
**Preconditions:** The order uses nonempty swapData, a non-native output, and a contract recipient or token whose transfer can change the recipient's balance during the transfer. The order must otherwise pass normal fill validation.

1. A user opens an order with a canonical smart-contract recipient and an ERC-20 output token that invokes recipient-side logic on transfer.

2. The solver calls fill with SwapData; _swapTokens snapshots the recipient balance.

3. Uniswap V3 obtains order.outputAmount and transfers it to the recipient, whose token-receipt logic changes its balance before the call returns.

4. The final balance delta is not exactly order.outputAmount, so InvalidSwapWethOutput is raised and the fill reverts.

**Recommendation:**
--- before
    function _swapTokens(
        OrderData memory order,
        address solver,
        address recipientAddress,
        bytes memory fillerData
    ) internal returns (uint256 amountIn) {
        SwapData memory swapData = abi.decode(fillerData, (SwapData));
        require(swapData.inputToken != address(0) && swapData.inputAmount != 0, FullSettler__InvalidSwapData());
        require(block.timestamp <= swapData.swapDeadline, FullSettler__TimestampPassed());

        require(router != address(0), FullSettler__SwapRouterNotSet());
        IERC20(swapData.inputToken).safeTransferFrom(solver, address(this), swapData.inputAmount);
        IERC20(swapData.inputToken).forceApprove(router, swapData.inputAmount);

        bool isOutputNative = order.outputToken == NATIVE_TOKEN;
        uint256 tokenBefore;
        if (isOutputNative) {
            tokenBefore = i_WETH.balanceOf(address(this));
        } else {
            tokenBefore = IERC20(order.outputToken).balanceOf(recipientAddress);
        }
        amountIn = IV3SwapRouter(router)
            .exactOutputSingle(
                IV3SwapRouter.ExactOutputSingleParams({
                    tokenIn: swapData.inputToken,
                    tokenOut: isOutputNative ? address(i_WETH) : order.outputToken,
                    fee: swapData.poolFee,
                    recipient: isOutputNative ? address(this) : recipientAddress,
                    amountOut: order.outputAmount,
                    amountInMaximum: swapData.inputAmount,
                    sqrtPriceLimitX96: 0
                })
            );
        uint256 receivedToken;
        if (isOutputNative) {
            receivedToken = i_WETH.balanceOf(address(this)) - tokenBefore;
        } else {
            receivedToken = IERC20(order.outputToken).balanceOf(recipientAddress) - tokenBefore;
        }

        require(
            receivedToken == order.outputAmount, FullSettler__InvalidSwapWethOutput(receivedToken, order.outputAmount)
        );

        if (amountIn != swapData.inputAmount) {
            IERC20(swapData.inputToken).forceApprove(router, 0);
        }

        if (isOutputNative && recipientAddress != address(this)) {
            i_WETH.withdraw(order.outputAmount);
            (bool success,) = payable(recipientAddress).call{value: order.outputAmount}("");
            require(success, FullSettler__TransferFailed());
        }

        // Transfer back the leftover input amount to the refund address
        if (amountIn < swapData.inputAmount) {
            IERC20(swapData.inputToken).safeTransfer(swapData.refundAddress, swapData.inputAmount - amountIn);
        }
    }

--- after
    function _swapTokens(
        OrderData memory order,
        address solver,
        address recipientAddress,
        bytes memory fillerData
    ) internal returns (uint256 amountIn) {
        SwapData memory swapData = abi.decode(fillerData, (SwapData));
        require(swapData.inputToken != address(0) && swapData.inputAmount != 0, FullSettler__InvalidSwapData());
        require(block.timestamp <= swapData.swapDeadline, FullSettler__TimestampPassed());

        require(router != address(0), FullSettler__SwapRouterNotSet());
        IERC20(swapData.inputToken).safeTransferFrom(solver, address(this), swapData.inputAmount);
        IERC20(swapData.inputToken).forceApprove(router, swapData.inputAmount);

        bool isOutputNative = order.outputToken == NATIVE_TOKEN;
        uint256 tokenBefore;
        if (isOutputNative) {
            tokenBefore = i_WETH.balanceOf(address(this));
        } else {
            tokenBefore = IERC20(order.outputToken).balanceOf(address(this));
        }
        amountIn = IV3SwapRouter(router)
            .exactOutputSingle(
                IV3SwapRouter.ExactOutputSingleParams({
                    tokenIn: swapData.inputToken,
                    tokenOut: isOutputNative ? address(i_WETH) : order.outputToken,
                    fee: swapData.poolFee,
                    recipient: address(this),
                    amountOut: order.outputAmount,
                    amountInMaximum: swapData.inputAmount,
                    sqrtPriceLimitX96: 0
                })
            );
        uint256 receivedToken;
        if (isOutputNative) {
            receivedToken = i_WETH.balanceOf(address(this)) - tokenBefore;
        } else {
            receivedToken = IERC20(order.outputToken).balanceOf(address(this)) - tokenBefore;
        }

        require(
            receivedToken == order.outputAmount, FullSettler__InvalidSwapWethOutput(receivedToken, order.outputAmount)
        );

        if (amountIn != swapData.inputAmount) {
            IERC20(swapData.inputToken).forceApprove(router, 0);
        }

        if (isOutputNative && recipientAddress != address(this)) {
            i_WETH.withdraw(order.outputAmount);
            (bool success,) = payable(recipientAddress).call{value: order.outputAmount}("");
            require(success, FullSettler__TransferFailed());
        } else if (!isOutputNative) {
            IERC20(order.outputToken).safeTransfer(recipientAddress, order.outputAmount);
        }

        // Transfer back the leftover input amount to the refund address
        if (amountIn < swapData.inputAmount) {
            IERC20(swapData.inputToken).safeTransfer(swapData.refundAddress, swapData.inputAmount - amountIn);
        }
    }

---

---

#### M-45: Pending gasless orders do not commit the input-swap router
**Location:** `FullSettlerV2:openFor:140-160`  
**Severity:** Medium | **Confidence:** 92%

**Root Cause:**
The intended behavior is for openFor to execute the input conversion authorized by the user's gasless order, including its token, amount, pool fee, deadline and minimum output. A pending signed order should not silently depend on an unrelated later router update.

openFor verifies the user's signature and then calls _collectInputTokens. The router is not signed and is read only when the relayer submits the order:

```solidity
_verifyGaslessSignature(order, signature);
...
_openForUser = order.user;
uint256 earnedProtocolFee = _collectInputTokens(inputOrderData);
...
IERC20(tokenIn).forceApprove(router, amountIn);
IV3SwapRouter(router).exactInputSingle(params);
```

Accordingly, changing router between signing and submission changes the execution dependency without invalidating the signature. This can cause normal pending orders to fail and creates a more severe token-approval risk if the replacement is malicious.

**Impact:**
A router migration can make pending gasless orders fail, produce a different escrow amount subject to the signed minimum, or leave the order unfillable until refund. A malicious replacement router could misuse the temporary token approval, but the demonstrated temporal configuration inconsistency independently supports Medium severity.

**Exploit Path:**
**Preconditions:** A valid pending GaslessCrossChainOrder uses the router input path, and DEFAULT_ADMIN_ROLE changes router before openFor is submitted.

1. The user signs a gasless order whose inputTokenToSwapFrom is token A and whose minimum USDC output is encoded in orderData.

2. The administrator changes the global router from R1 to R2 before a filler submits openFor.

3. The filler submits the valid signature; openFor pulls token A from the user and _swapOnRouter approves and calls R2.

4. The order is executed using R2's behavior rather than the router configuration present when the user signed it, potentially reverting or producing an unintended escrow result.

**Recommendation:**
Add the router address to the signed order data and verify it before pulling tokens.

```solidity
require(inputOrderData.router == router, FullSettler__InvalidConfig());
```

Alternatively, sign a router configuration nonce and increment it in setRouter.

```solidity
routerConfigNonce++;
require(inputOrderData.routerConfigNonce == routerConfigNonce, FullSettler__InvalidConfig());
```

---

---

#### M-46: resolve computes a different order ID for swap-based orders
**Location:** `FullSettlerV2:resolve:140-155`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is for resolve() and the Open event to describe the same canonical order, including the input amount used in the order ID. For swap orders, open() first performs the router swap and then hashes the post-swap amount.

The view path cannot reproduce that transition. It hashes the original amount instead:

```solidity
OrderData memory orderData =
    _mapInputOrderDataToOrderData(inputOrderData, destinationSettler_, order.fillDeadline);
if (protocolFeeBps != 0) {
    uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
    orderData.inputAmount -= fee;
}
bytes32 orderId = _orderId(orderData);
```

As a result, resolve() and resolveFor() are not canonical for swap orders. This is a demonstrated state and integration inconsistency even though it does not itself authorize a direct fund transfer.

**Impact:**
Standardized resolution consumers, relayers, and solver tooling can track the wrong order ID for swap orders, causing reconciliation failures and missed or misaddressed fill attempts.

**Exploit Path:**
**Preconditions:** A swap-path order is used, and the router's actual output differs from the inputAmount encoded in the order; protocolFeeBps > 0 makes the fee asymmetry explicit.

1. A user creates an order with inputTokenToSwapFrom = TOKEN, inputAmountToSwapFrom = 100 TOKEN, and inputAmount = 1,000 USDC, while the actual router output is 950 USDC.

2. resolve() hashes the pre-swap 1,000 USDC amount, after applying its fee calculation.

3. open() executes the swap, changes inputAmount to 950 USDC, deducts the fee from 950 USDC, and hashes that post-swap value.

4. The ID returned by resolve() differs from the Open event ID and from the order ID used by fill(), causing solver and relayer reconciliation failures.

**Additional context:**

- A favorable or unfavorable swap execution can cause the resolver's order ID to differ from the ID emitted by open because the actual post-swap amount is hashed only during opening.
- A swap returning more than the minimum can make the resolved minReceived understated relative to the opened order.
- The inconsistency affects both the resolved order ID and the amount exposed to fillers.

**Recommendation:**
Do not expose a deterministic orderId from resolve for orders whose final input amount depends on execution:

```solidity
if (inputOrderData.inputTokenToSwapFrom != address(0)) {
    orderId = bytes32(0);
} else {
    orderId = _orderId(orderData);
}
```

Alternatively, require the canonical post-swap amount to be signed/encoded in the order and validate that the actual swap output equals it before hashing, so both resolve and open use the same amount.

---

---

#### M-47: Previously signed gasless orders cannot be invalidated before nonce consumption
**Location:** `FullSettlerV2:openFor:197-221`  
**Severity:** Medium | **Confidence:** 91%

**Root Cause:**
The intended behavior is that a user should be able to replace or revoke a gasless order before a relayer opens it, so that an older authorization cannot unexpectedly become the active escrowed order. Nonces should provide replay protection while also supporting a clear cancellation path for unexecuted signed orders.

Actual behavior is first-valid-execution-wins. `openFor` accepts any valid signature whose nonce equals the current `userNonce`, then immediately advances that nonce and pulls funds:

```solidity
require(order.nonce == userNonce[order.user], FullSettlerV2__InvalidNonce());
orderData.nonce = order.nonce;
userNonce[order.user] = order.nonce + 1;
_openForUser = order.user;
uint256 fee = _collectInputTokens(inputOrderData);
```

A newer same-nonce signature does not revoke the older one. A relayer can therefore front-run the replacement with the stale authorization, causing the replacement to fail and leaving the user with the older order's terms and lifecycle.

**Impact:**
A user cannot revoke an already signed but unexecuted gasless order. A stale order may therefore be opened under its previously signed terms, while a replacement with the same nonce fails and the user remains exposed to the stale order's deadline, swap parameters, and settlement terms.

**Exploit Path:**
**Preconditions:** The user has issued an unexecuted gasless signature for nonce N and approved the settler to pull the required input. A second same-nonce signature exists, and an untrusted relayer holding the older signature can call openFor before it is cancelled.

1. A user signs an order with nonce N and approves FullSettlerV2 to transfer the input token.

2. The user signs revised terms with the same nonce N after market conditions change, but no cancellation transaction is available.

3. A relayer submits `openFor` using the older signature first; the nonce advances to N+1 and the old order's input is pulled.

4. The revised `openFor` transaction reverts on the nonce check, leaving only the stale order active.

**Additional context:**

- An ordinary on-chain open does not advance the gasless nonce, so a prior signed authorization remains executable.
- A stale same-nonce signature can be consumed before a user's replacement signature, making the replacement fail.
- Also affects: `FullSettlerV2:open`.
- Also impacts: A relayer retaining a still-valid gasless signature can later open that signed order even after the user has opened a different on-chain order. The user must revoke token approval or wait for expiration because no cancellation operation exists in FullSettlerV2.

**Recommendation:**
Add a user-authorized nonce invalidation function:

```solidity
function invalidateNonce(uint256 newNonce) external {
    require(newNonce > userNonce[msg.sender], "nonce not increasing");
    userNonce[msg.sender] = newNonce;
}
```

Alternatively, sign and store an explicit order hash and expose a user-only cancellation mapping checked by `openFor`:

```solidity
mapping(address => mapping(bytes32 => bool)) public cancelled;
// openFor: require(!cancelled[order.user][orderHash]);
function cancel(bytes32 orderHash) external { cancelled[msg.sender][orderHash] = true; }
```

---

---

#### M-48: 100% protocol fee creates deposited orders with zero escrowed repayment
**Location:** `FullSettlerV2:_collectInputTokens:437-459`  
**Severity:** Medium | **Confidence:** 93%

**Root Cause:**
The protocol should never create a fillable deposited order whose net escrowed input is zero. Protocol fees may reduce the amount available for settlement, but a positive solver liability must remain backed by escrow.

When protocolFeeBps is 10,000, _collectInputTokens credits the complete user deposit to fee accounting and reduces the order's inputAmount to zero. No post-fee check rejects this state, and the order is still marked Deposited.

fill validates that outputAmount is nonzero but does not validate inputAmount or the associated escrow balance. A solver that accepts the order can therefore pay the user while receiving no escrow-backed repayment, producing a direct solver loss and an accounting invariant break.

**Impact:**
A solver that fills a 100%-fee order can provide the full destination output while the origin order contains no repayment escrow. The issue requires the configured fee to reach 10,000 bps and a solver or automation system to accept the zero-repayment order, so Medium severity is appropriate.

**Exploit Path:**
**Preconditions:** protocolFeeBps is configured to 10,000 and the order authorizes that fee through maxProtocolFeeBps. A solver or filler accepts and executes an order whose canonical inputAmount is zero.

1. Governance sets protocolFeeBps to 10,000, and a user opens a valid order with inputAmount > 0, outputAmount > 0, and maxProtocolFeeBps = 10,000.

2. _collectInputTokens transfers the input and assigns the entire amount to balanceInFees or pendingSameChainFees, leaving the canonical order inputAmount equal to zero.

3. The order is stored as Deposited, and a solver calls fill with valid originData and fillerData.

4. fill passes because outputAmount is nonzero, so the solver transfers the destination output while the order has no escrowed repayment.

**Recommendation:**
Reject zero net escrow immediately after fee deduction:
```solidity
if (protocolFeeBps != 0) {
    earnedProtocolFee = (orderData.inputAmount * protocolFeeBps) / 10_000;
    orderData.inputAmount -= earnedProtocolFee;
}
require(orderData.inputAmount > 0, FullSettler__InvalidAmount());
```

Also enforce the invariant at fill time:
```solidity
require(order.inputAmount > 0, FullSettler__InvalidAmount());
```

---

---

#### M-49: Native-to-alpha staking strands sub-rao value on the swap contract
**Location:** `SubtensorStakingLib:addStakeOnBehalf:310-315`  
**Severity:** Medium | **Confidence:** 87%

**Root Cause:**
The alpha staking routes should convert native wei into Subtensor rao without silently losing ownership of the sub-rao remainder. Any amount not representable in rao should be returned to the party that supplied the native value or otherwise recorded explicitly.

The current helper performs a floor conversion and passes only the quotient to the staking precompile:

```solidity
uint256 stakeRao = receivedNativeWei / 1e9;
require(stakeRao > 0, ...);
addStake(..., stakeRao, ...);
```

The remainder is not included in the alpha output, refunded, or placed in a fee bucket. It remains as native balance on the swap contract, creating a cumulative accounting imbalance across normal route execution.

**Impact:**
Alpha-output routes can retain sub-rao native dust on TaoAlphaSwapV2 and deliver alpha corresponding only to the floored native amount. Repeated normal swaps can accumulate untracked native value with no dedicated recovery or refund path.

**Exploit Path:**
**Preconditions:** An alpha-output route must produce a native amount whose wei value is not divisible by 1e9. No privileged role or attacker-controlled setup is required; this can arise from ordinary swap or vault-rate outputs.

1. Execute `swap` with an `Erc20ForAlpha` or `WstTaoForAlpha` instruction whose route produces `1_000_000_001` wei of native proceeds.

2. `addStakeOnBehalf` stakes exactly `1` rao, corresponding to `1_000_000_000` wei.

3. The recipient receives alpha generated from 1 rao, while 1 wei remains on TaoAlphaSwapV2.

4. Repeat with many non-whole-rao proceeds; the retained native balance grows without corresponding user or fee accounting.

**Additional context:**

- The route-level behavior can strand post-fee native proceeds intended for a selected recipient, while the protocol fee remains separately accounted for.
- A solver can supply an order output amount containing a sub-rao remainder, causing the fill to succeed while leaving that remainder in the settler.
- The resulting alpha amount can satisfy its minimum-output check even though part of the solver-supplied native value was never staked.
- The stranded remainder remains on the swap contract and may become available to a later fee-claimer withdrawal rather than being returned to the payer.
- Order validation or fill-time validation can prevent non-integral-rao output amounts before the staking helper accepts them.
- If remainder refunds are used instead of rejection, the transfer to the operation's defined recipient must be checked before the operation succeeds.
- Gamma minting can retain both sub-rao conversion dust and native value left unused by the permitted existential-deposit under-debit tolerance.
- The gamma route specifically leaves the conversion remainder on TaoAlphaSwapV2 after mintTaoAndTransfer consumes only whole rao.
- The alpha-out staking path retains the fractional-rao remainder after addStakeOnBehalf floors the post-fee native amount.
- The same alpha-output behavior is observable as deterministic accumulation of user-originated dust across successful swaps.
- The residual handling requirement also applies to gamma routes, where rejecting non-whole-rao amounts is an alternative to refunding the remainder.
- The _mintGammaWithTao route retains sub-rao native dust after gamma minting, so repeated gamma-with-TAO operations can accumulate the same uncredited remainder.
- The caller-level alpha-output route directly charges the user for the full native amount while only representing the quotient in the resulting stake, causing stranded balance to accumulate during normal swaps.
- Also affects: `TaoAlphaSwapV2:_erc20ForAlpha`.
- Also affects: `TaoAlphaSwapV2:_mintGammaWithTao`.
- Also impacts: Each affected swap can leave up to 999,999,999 wei of user-provided native currency in the swap contract. The amount is small per operation but accumulates as protocol-held value and is not attributed to the user.
- Also impacts: For each successful AlphaStake fill with a non-whole-rao native output, up to 999,999,999 wei remains in the settler rather than being represented in the recipient's stake or returned to the solver.

**Recommendation:**
Reject non-whole-rao amounts before staking:

```solidity
require(receivedNativeWei % 1e9 == 0, TaoAlphaSwapV2__InvalidAmount());
uint256 stakeRao = receivedNativeWei / 1e9;
```

Alternatively, refund the remainder after the stake operation, using the route payer or another explicit recipient:

```solidity
uint256 stakeRao = receivedNativeWei / 1e9;
uint256 remainder = receivedNativeWei % 1e9;
// stake stakeRao, then refund remainder to the appropriate payer
```

---

---

#### M-50: Global repayment liquidity allows claims to consume funds from other bundles
**Location:** `RootSettler:claim:265-310`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended accounting model is that solver repayment claims backed by a particular root bundle are paid from the settlement funds associated with that bundle. Funds for one bundle should not make claims under a different bundle appear solvent.

The implementation instead uses a global totalAvailablePayment balance. Incoming transfers credit that balance without a bundle allocation, while claim uses only the following global check:

```solidity
require(totalAvailablePayment >= amount, RootSettler__InsufficientBundleFunds());
claims[bundleId_][recipient] = true;
totalAvailablePayment -= amount;
i_bondToken.safeTransfer(recipient, amount);
```

The Merkle proof prevents unauthorized claims but does not protect liquidity belonging to another bundle. A valid claimant from an underfunded bundle can consume later-arriving funds, leaving the actually funded bundle unable to pay its own valid claimants.

**Impact:**
Claim ordering can determine which valid solver claims are paid. A funded bundle can become unable to pay because claimants from another bundle consumed the shared global liquidity.

**Exploit Path:**
**Preconditions:** At least two claimable bundles use the same RootSettler, and payment liquidity for one bundle arrives before payment liquidity for another. A claimant has a valid Merkle proof for the underfunded bundle and can call permissionless claim.

1. Bundle A passes its challenge period, but its expected payment transfer has not arrived; bundle B is also claimable and contributes 100 USDC to totalAvailablePayment.

2. A valid bundle-A claimant calls claim(100 USDC, bundleA, recipient, proofA); the global balance check succeeds.

3. RootSettler marks the A claim and reduces totalAvailablePayment from 100 USDC to zero.

4. A valid bundle-B claimant calls claim(100 USDC, bundleB, recipient, proofB), but the call reverts with InsufficientBundleFunds.

**Additional context:**

- The flaw can cause an earlier or underfunded bundle to consume liquidity that arrived for a different bundle.
- Later valid claims may revert or remain delayed even though the relevant bundle's own accounting should have been sufficient.
- The same issue is an attribution failure in addition to a solvency check failure: the Merkle proof authenticates eligibility but not the source of the liquidity.
- A disputed bundle can lose its reserved repayment liquidity to claims from unrelated bundles while its own claims are paused, causing valid post-dispute claims to revert.
- A permissionless caller can select a high-value claim from one bundle first and make later valid claims from other bundles fail when the shared pool is underfunded.
- The issue is also described as a later or underfunded bundle consuming liquidity needed by an earlier bundle.
- The issue explicitly highlights that a bundle can appear solvent even when it has received no payment transfer.
- Also affects: `RootSettler:createDisputeRootBundle`.

**Recommendation:**
Add a per-bundle payment balance and credit it when funds are attributed to a bundle:

```solidity
mapping(uint256 => uint256) public bundlePayment;

// During accounting, after validating the transfer attribution:
bundlePayment[bundleId_] += paymentCredit;

// In claim:
require(bundlePayment[bundleId_] >= amount, RootSettler__InsufficientBundleFunds());
bundlePayment[bundleId_] -= amount;
```

If transfers can legitimately aggregate multiple bundles, reserve liquidity through an explicit allocation mechanism before claims are enabled rather than using a single unallocated global balance.

---

---

#### M-51: RootSettler rejects valid in-flight messages from a replaced source settler
**Location:** `RootSettler:_processCompose:636-650`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is for every authenticated settlement message that was valid when sent to remain processable even if the source settler is later migrated. Cross-chain execution is asynchronous, so authorization cannot safely depend only on the current address.

The current code checks the compose sender against the mutable current mapping. Replacing the mapping causes an already-sent message from the former settler to fail before accounting:

```solidity
address chainSettler = chainSettlers[fromChain];
require(
    chainSettler != address(0) && composeFrom == chainSettler,
    RootSettler__InvalidLzComposeFrom()
);
```

The received tokens are not automatically credited to `totalAvailablePayment` or `totalAvailableFees`. Manual orphan accounting can recover the state, but normal settlement processing is disrupted.

**Impact:**
Settlement funds from messages sent before a source-settler migration are not credited when their compose callbacks execute after the rotation. Claims may lack liquidity until an administrator manually accounts for the orphan funds.

**Exploit Path:**
**Preconditions:** A legitimate bridge message from the currently registered old settler must remain pending while an administrator performs a normal source-settler rotation.

1. The old settler sends payment and fee funds, and its local escrow counters are decremented.

2. Before compose execution, governance replaces `chainSettlers[fromChain]` with the new settler address.

3. LayerZero invokes `lzCompose`; the embedded `composeFrom` is the old address and the mutable mapping contains the new address.

4. `_processCompose` reverts, leaving the root's accounting unchanged until manual orphan recovery.

**Additional context:**

- Rejected messages leave already-delivered tokens outside normal payment and fee accounting until an administrator uses orphan-funds recovery.
- Authorization can be retired after the maximum expected message delay, preserving migration safety without permanently accepting old settlers.

**Recommendation:**
Maintain an authorization set containing both current and retiring settlers during a migration:

```solidity
mapping(uint256 => mapping(address => bool)) public authorizedSettlers;

require(
    authorizedSettlers[fromChain][composeFrom],
    RootSettler__InvalidLzComposeFrom()
);
```

Add an admin-controlled retirement operation after the maximum expected message delay, and authorize the new settler before changing operational routing.

---

---

#### M-52: Blocklisted solver recipients have no alternate repayment path
**Location:** `RootSettler:claim:265-307`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
A finalized solver repayment should remain payable even if the originally designated address later becomes unable to receive USDC. The repayment proof identifies the allocation, but the protocol should provide a safe way to redirect payment when an external token restriction affects the recipient.

RootSettler.claim hashes recipient into the Merkle leaf and then transfers only to that same recipient. If USDC rejects the transfer because the recipient is blocklisted, the entire claim transaction reverts. Passing another recipient produces a different leaf and fails proof verification.

Consequently, the solver's allocation can remain trapped in RootSettler indefinitely despite sufficient payment liquidity. The existing blacklist-aware logic in withdrawFunds does not apply to claim and does not provide a recovery path for this repayment case.

**Impact:**
A solver's finalized repayment can remain permanently inaccessible when USDC blocklists the solver address. The affected allocation remains held by RootSettler, while the proof cannot be redirected to an unblocked address.

**Exploit Path:**
**Preconditions:** A finalized repayment leaf names an address that USDC later blocklists, while RootSettler itself remains able to transfer USDC to other recipients.

1. A finalized root bundle contains a valid leaf for solver A and amount X.

2. USDC blocklists A after the bundle is finalized, while transfers to B remain permitted.

3. A caller invokes claim(X, bundleId, A, proof); proof verification succeeds but safeTransfer to A reverts.

4. claim(X, bundleId, B, proof) fails because B is not part of the leaf, leaving X inaccessible through the public claim path.

**Additional context:**

- The failure is specifically framed as a finalized solver repayment becoming permanently trapped despite sufficient payment liquidity.
- The fallback can be restricted to a demonstrably blacklisted original recipient or an authorized recovery role.
- Also impacts: A solver's repayment can be temporarily or indefinitely frozen by an external USDC blacklist event, with no protocol-level redirection or recovery mechanism for the affected leaf.

**Recommendation:**
Add a controlled reassignment function that verifies the original leaf and transfers to an authorized replacement recipient only when the original transfer is rejected.

```solidity
function claimTo(
    uint256 amount,
    uint256 bundleId_,
    address original,
    address replacement,
    bytes32[] calldata proof,
    bytes calldata authorization
) external nonReentrant {
    // Verify original leaf, authorization by original, and bundle finality.
    // Mark the original allocation consumed only after a successful transfer.
    require(!claims[bundleId_][original], "claimed");
    claims[bundleId_][original] = true;
    totalAvailablePayment -= amount;
    i_bondToken.safeTransfer(replacement, amount);
}
```

The production implementation should use EIP-712 or EIP-1271 authorization and should verify the original leaf before allowing reassignment.

---

---

#### M-53: Output-unit fee rounding enables repeatable fee avoidance
**Location:** `TaoAlphaSwapV2:_takeFee:~1010-1013`  
**Severity:** Medium | **Confidence:** 94%

**Root Cause:**
The fee logic should preserve the configured percentage as closely as the token representation permits and should not allow splitting to eliminate fees. Fees are currently calculated using integer division in the output token's smallest unit.

For sufficiently small outputs, `_takeFee` returns zero even when `feeBps` is nonzero. Since the calculation is performed separately on every swap, a caller can split a larger conversion into multiple small conversions and avoid fees that would have been charged on the aggregate amount.

This causes a repeatable protocol-accounting loss for supported coarse-grained tokens. It does not directly steal user funds, but it defeats the configured fee policy and can compound over normal or batched usage.

**Impact:**
Users can repeatedly avoid configured swap fees for coarse-grained or low-decimal output tokens. The protocol loses the intended fee on each qualifying conversion; the economic impact depends on token unit value and transaction volume.

**Exploit Path:**
**Preconditions:** A nonzero `feeBps` is configured and a route produces an output token whose base-unit value makes sub-threshold outputs economically meaningful. The caller can split the desired conversion into multiple independently settled swaps.

1. The administrator sets `feeBps = 100` and a route supports an output token where one base unit has meaningful value.

2. A caller executes a swap that produces exactly 1 base unit; `_takeFee(1)` computes `1 * 100 / 10_000 = 0`.

3. `_deliverErc20` transfers the full unit and records no fee.

4. The caller repeats the conversion for many units, avoiding the 1% fee that would have been charged if the output had been settled as one aggregate amount.

**Additional context:**

- Also affects: `_takeFee:~925-929`.
- Also impacts: Repeated small swaps can collect less total swap fee than a single swap producing the same aggregate output.

**Recommendation:**
Require a minimum fee for nonzero swaps, subject to a documented dust policy:
```solidity
function _takeFee(uint256 amount) private view returns (uint256 net, uint256 fee) {
    if (feeBps == 0) return (amount, 0);
    fee = Math.max(1, (amount * feeBps) / 10_000);
    require(fee < amount, TaoAlphaSwapV2__InvalidAmount());
    return (amount - fee, fee);
}
```

Alternatively, maintain per-token fee remainders in higher precision and carry fractional fees across swaps instead of discarding them on every call.

---

---

#### M-54: Permissionless SolverExecutor sweep enables transaction-ordering griefing
**Location:** `SolverExecutor:sweep:44-52`  
**Severity:** Medium | **Confidence:** 93%

**Root Cause:**
The executor should preserve funds that an owner has committed to a pending execution until that execution either completes or is cancelled. Otherwise, prefunding creates a publicly observable and publicly drainable dependency for the next transaction.

`SolverExecutor.sweep` has no caller restriction and transfers the full token balance to `owner`. An observer can call it immediately before an owner-authorized `execute`, even though the sweep is not an authorized execution of the solver's intended batch.

The sweep does not steal value because the destination is the immutable owner, but it can remove the balance required by a time-sensitive fill. The resulting batch failure can delay or prevent settlement and is therefore a genuine availability/griefing issue.

**Impact:**
An attacker can invalidate a prefunded solver execution by sweeping its input tokens before `execute` runs. The owner retains the tokens, but the batch can fail, causing gas loss and potentially causing a time-sensitive intent to miss its fill deadline.

**Exploit Path:**
**Preconditions:** A SolverExecutor holds tokens required by a pending owner `execute` batch, and the batch does not atomically refill those tokens before spending them.

1. The solver transfers output tokens to its executor and submits an `execute` batch that spends those prefunded tokens.

2. An attacker observes the pending batch and calls `sweep(token)` with higher transaction priority.

3. `sweep` transfers the executor's entire token balance to the immutable owner.

4. The solver's batch executes with an empty balance and reverts, potentially missing the order's fill deadline.

**Recommendation:**
before:
    function sweep(
        address token
    ) external nonReentrant {
        uint256 balance = IERC20(token).balanceOf(address(this));
        if (balance == 0) return;
        IERC20(token).safeTransfer(owner, balance);
    }

after:
    function sweep(
        address token
    ) external nonReentrant onlyOwner {
        uint256 balance = IERC20(token).balanceOf(address(this));
        if (balance == 0) return;
        IERC20(token).safeTransfer(owner, balance);
    }

---

---

#### M-55: SolverExecutor ignores false ERC-20 call results
**Location:** `SolverExecutor:execute:44-52`  
**Severity:** Medium | **Confidence:** 93%

**Root Cause:**
The executor is intended to run every batch step only after the preceding step has succeeded. In particular, a funding transfer and token approval should establish the assets and allowance required by the later swap and fill calls.

Actual execution checks only the low-level call status and ignores return data. ERC-20 tokens are permitted to signal failure by returning false without reverting, so transferFrom and approve can fail while execute() proceeds to the next call.

This allows later batch steps to use residual executor balances or stale allowances. The owner is the party submitting the batch, but the executor's sequential safety invariant is still broken for supported ERC-20 behavior, and generated solver batches can spend unintended assets or fail in ways that are not detected at the funding step.

**Impact:**
A failed token transferFrom or approve can be silently accepted, allowing later batch operations to use pre-existing executor funds or permissions. This can cause unintended solver-asset spending and makes generated multi-step fills unreliable for false-returning ERC-20 tokens.

**Exploit Path:**
**Preconditions:** The executor has residual token balance or allowance, and a batch uses an ERC-20 that reports failure by returning false without reverting. The owner must submit a batch containing the failed token step followed by a spending step.

1. The solver executor holds 100 tokens from an earlier operation, and its owner submits a batch that attempts transferFrom(owner, executor, 50) followed by a router swap using 50 tokens.

2. The token returns false because the owner's allowance or balance is insufficient, but the low-level call returns ok == true.

3. SolverExecutor proceeds to the router call, which can use the executor's existing 100-token balance or an earlier allowance.

4. The batch may complete while spending residual solver assets even though the current funding operation failed.

**Recommendation:**
Validate the return data for token operations in the executor or use a dedicated SafeERC20 call wrapper:

```solidity
(bool ok, bytes memory ret) = calls[i].target.call{value: calls[i].value}(calls[i].data);
require(ok, SolverExecutor__CallFailed(i, ret));
if (ret.length != 0) {
    require(abi.decode(ret, (bool)), SolverExecutor__CallFailed(i, ret));
}
```

Alternatively, generate calls to a helper that invokes `SafeERC20.safeTransferFrom` and `SafeERC20.forceApprove`, so false-returning tokens revert before subsequent calls execute.

---

---

#### M-56: WTAO-to-native route cannot pay EVM recipients
**Location:** `TaoAlphaSwapV2:_erc20ForNative:404-419`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The native-token swap interface supports both EVM delivery and Substrate coldkey delivery: a zero recipientColdkey means the payer receives native funds on EVM, while a nonzero value identifies a Substrate destination.

The direct WTAO branch does not follow that convention. It requires a nonzero coldkey, unwraps the WTAO, and always calls the Subtensor balance-transfer precompile:

```solidity
require(s.recipientColdkey != bytes32(0));
IERC20(address(i_WTAO)).safeTransferFrom(_payer(), address(this), s.amountIn);
i_WTAO.withdraw(s.amountIn);
SubtensorStakingLib.transferTaoToSubstrate(s.recipientColdkey, s.amountIn);
```

Therefore, a WTAO-to-native request with recipientColdkey == 0 cannot pay the EVM caller and reverts before the transfer. This differs from the non-WTAO native route, which explicitly supports EVM delivery through _deliverNative.

**Impact:**
WTAO holders cannot use the standard ERC20-to-native route to unwrap WTAO and receive native TAO on an EVM address. The route is restricted to Substrate coldkey recipients despite the broader swap interface supporting EVM native delivery.

**Exploit Path:**
**Preconditions:** The caller has WTAO and allowance for the swap contract, and submits a valid WTAO-to-native instruction with recipientColdkey == bytes32(0) to request EVM delivery.

1. A user approves the swap contract to spend 10 WTAO and submits swap with tokenIn = i_WTAO, tokenOut = NATIVE_TOKEN, amountIn = 10 WTAO, and recipientColdkey = 0.

2. _route dispatches to _erc20ForNative because the output token is the native sentinel.

3. The WTAO-specific branch evaluates require(s.recipientColdkey != bytes32(0)) and reverts.

4. No WTAO is unwrapped and the user cannot receive native TAO on the EVM account through this route.

**Additional context:**

- The direct WTAO branch at the separately identified location also rejects EVM recipients before taking the user's WTAO.
- The route can be aligned with the generic native-output path by passing the unwrapped amount through _deliverNative, preserving existing fee and minimum-output semantics.
- The same recipient inconsistency is observable when comparing direct WTAO input with ERC-20 inputs that are converted to native TAO.

**Recommendation:**
Branch after unwrapping based on recipientColdkey:

```solidity
IERC20(address(i_WTAO)).safeTransferFrom(_payer(), address(this), s.amountIn);
i_WTAO.withdraw(s.amountIn);
if (s.recipientColdkey == bytes32(0)) {
    (bool ok,) = payable(_payer()).call{value: s.amountIn}("");
    require(ok, TaoAlphaSwapV2__TransferFailed());
} else {
    SubtensorStakingLib.transferTaoToSubstrate(s.recipientColdkey, s.amountIn);
}
```

Apply the same minimum-output and fee semantics consistently with the existing native-delivery helper.

---

---

#### M-57: ERC-20 to WTAO conversion disables intermediate slippage protection
**Location:** `TaoAlphaSwapV2.sol:_pullAndUnwrapToNative:1420-1435`  
**Severity:** Medium | **Confidence:** 92%

**Root Cause:**
Every ERC-20-to-native conversion should enforce a caller-authorized minimum amount of WTAO before continuing with the route. This prevents an intermediate Uniswap trade from accepting an arbitrary price merely because the final asset check is evaluated later.

The current helper transfers the input token and invokes `_swapExactInput` with `amountOutMinimum` equal to zero. The helper therefore accepts any positive or zero WTAO output, unwraps it, and continues. Although some routes later enforce a final `minAmountOut`, no check protects the intermediate conversion itself.

A pending transaction can consequently be sandwiched so that the ERC-20/WTAO leg receives materially less WTAO while still satisfying a permissive final minimum. The loss is user-dependent rather than an unconditional drain, but the missing slippage bound is a real value-extraction risk.

**Impact:**
An attacker can manipulate the ERC-20/WTAO pool around a pending swap and force the conversion to accept substantially less WTAO than expected, subject only to any later final-output minimum. The issue is not an unconditional theft of the entire input because the caller-controlled final minimum may still cause the transaction to revert.

**Exploit Path:**
**Preconditions:** The route must use a non-WTAO ERC-20 input and have a reachable Uniswap V3 pool. The caller's final minimum must allow the manipulated result to pass; a sufficiently strict final minimum can make the transaction revert.

1. A user calls an ERC-20 input route whose token is not WTAO and provides an amount and permissive final minimum.

2. `_pullAndUnwrapToNative` transfers the ERC-20 to the contract and calls `_swapExactInput` with `amountOutMinimum = 0`.

3. An attacker moves the ERC-20/WTAO pool price before the transaction, causing the swap to receive substantially less WTAO than the user expected.

4. The route unwraps the reduced WTAO and succeeds if its later final minimum still passes; the attacker reverses the pool movement and keeps the economic difference.

**Additional context:**

- The issue also affects callers using the helper at the alternate reported location, where only a positivity check is performed after the unprotected swap.
- A later final-output minimum may still revert some manipulated trades, but it does not protect transactions whose final bound accepts the degraded intermediate result.
- The unprotected leg can be exploited through sandwiching when the final route minimum is permissive.

**Recommendation:**
Add a minimum WTAO output to the route parameters and pass it through the helper:

```solidity
function _pullAndUnwrapToNative(
    address tokenIn,
    uint256 amountIn,
    uint256 minWtaoOut,
    uint24 poolFee
) private returns (uint256 nativeAmount) {
    // ...
    _swapExactInput(
        tokenIn, address(i_WTAO), amountIn,
        minWtaoOut, poolFee, address(this)
    );
```

All callers should derive or receive `minWtaoOut` from user-protected route data and retain the final output minimum as a second independent bound.

---

---

#### M-58: swapFor signatures do not snapshot the router used for execution
**Location:** `TaoAlphaSwapV2:swapFor:272-284`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
A signed `swapFor` operation should execute under the routing configuration that the user authorized, or it should fail cleanly when that configuration is no longer available. The signature currently commits route parameters but omits the router address, while `router` is mutable through an admin setter.

At execution time, the route reads the current storage value rather than a value committed by the signature:

```solidity
function setRouter(address newRouter) external onlyRole(DEFAULT_ADMIN_ROLE) {
    router = newRouter;
}

function _swapExactInput(...) private returns (uint256 amountOut) {
    require(router != address(0), TaoAlphaSwapV2__SwapRouterNotSet());
    IV3SwapRouter(router).exactInputSingle(...);
}
```

A router change between signing and submission therefore changes the semantics of an already authorized operation or makes it fail. This is a temporal parameter-snapshot defect, not merely the possibility of a malicious administrator setting an arbitrary fee.

**Impact:**
Pending signed swaps are not stable across normal router configuration changes. A user or relayer can experience an unexpected revert, and a signed swap can be executed against a newly configured router whose behavior and liquidity differ from the configuration observed when the signature was created.

**Exploit Path:**
**Preconditions:** A valid `swapFor` signature remains unused while the administrator performs a normal `setRouter` operation before a relayer submits it.

1. A user signs `swapFor` while router A is configured and the signature deadline remains valid.

2. The administrator calls `setRouter(address(0))` during maintenance, or updates it to router B.

3. A relayer submits the user's unchanged signature; signature and nonce checks still pass.

4. The route reads the new router, causing `SwapRouterNotSet` or executing through router B instead of the configuration present when the user signed.

**Additional context:**

- A pending signature can either fail after a normal router migration or execute through a malicious replacement if the administrator or router configuration is compromised.

**Recommendation:**
Add the expected router to the signed data and verify it has not changed.

```solidity
require(instructions.router == router, TaoAlphaSwapV2__InvalidConfig());
bytes32 structHash = keccak256(
    abi.encode(SWAP_FOR_TYPEHASH, user, nonce, hashInstructions(instructions))
);
```

The `SwapInstructions` struct and `hashInstructions` function must include the router field, and the signer must authorize the exact address. A versioned configuration nonce included in the signed hash is an alternative when multiple router configurations must be supported.

---

---

#### M-59: Vault deposit refunds remain trapped in TaoAlphaSwapV2
**Location:** `TaoAlphaSwapV2.sol:_wstTaoForWstAlpha:525-544`  
**Severity:** Medium | **Confidence:** 92%

**Root Cause:**
The intended behavior is that all native value produced by redeeming the input is either consumed to mint the requested vault shares or returned to the user as unused value. The route currently permits a vault refund but only accounts for the share output.

```solidity
uint256 nativeIn = address(this).balance - nativeBefore;
uint256 sharesBefore = IERC20(s.vaultOut).balanceOf(address(this));
_nativeFrom = s.vaultOut;
dest.depositFromTao{value: nativeIn}(address(this), s.minAlphaOut, s.minUnitsOut);
_nativeFrom = address(0);
(amountOut, fee) = _deliverWst(...);
```

Any native TAO sent back by the vault is accepted by receive and remains in the contract because no post-call balance delta is refunded. This converts user-owned deposit dust into withdrawable contract balance.

**Impact:**
Users lose any native TAO refunded by a vault deposit. Repeated deposits can accumulate protocol-held native dust, and the fee-claiming role can withdraw it despite it not being protocol fee revenue.

**Exploit Path:**
**Preconditions:** A supported wst vault's deposit or depositFromTao call returns unused native TAO to its caller, such as conversion or sub-unit dust.

1. A user calls a route such as WstTaoForWstAlpha, causing the contract to redeem the input into native TAO.

2. The route passes all nativeIn to dest.depositFromTao and enables _nativeFrom so the vault can send native TAO back.

3. The vault refunds unused conversion dust to TaoAlphaSwapV2, which accepts it, while _deliverWst transfers only the minted shares to the payer.

4. The refunded TAO remains in the contract and can later be withdrawn by the fee-claiming role instead of being returned to the user.

**Additional context:**

- The wstTAO deposit route also permits the vault to send native value through the receive guard, leaving the refund trapped while only share balance changes are measured.
- The AlphaForWstAlphaOther route also leaves native TAO refunded by depositFromTao trapped after measuring only the destination share increase.
- Also affects: `TaoAlphaSwapV2:_erc20ForWstTao`.
- Also affects: `TaoAlphaSwapV2:_alphaForWstAlphaOther`.
- Also impacts: If the destination vault refunds unused TAO, the swap contract retains that value while delivering only the minted wstAlpha shares. The affected user's output is understated and the residual native balance is not attributed to the swap or user.
- Also impacts: When a permitted wstTAO deposit returns native dust, the user receives only the minted shares and loses the returned native amount. The amount is generally bounded by vault precision, so severity is Low.

**Recommendation:**
Measure and refund the native balance delta around every vault deposit:

```solidity
uint256 balanceBefore = address(this).balance;
_nativeFrom = s.vaultOut;
dest.depositFromTao{value: nativeIn}(address(this), s.minAlphaOut, s.minUnitsOut);
_nativeFrom = address(0);
uint256 refund = address(this).balance - balanceBefore;
if (refund != 0) payable(_payer()).call{value: refund}("");
```

The call result must be checked, and the same pattern should be applied to all deposit/depositFromTao routes that permit vault-originated native refunds.

---

---

#### M-60: Whole-vault-unit rounding enables wst fee avoidance
**Location:** `TaoAlphaSwapV2:_deliverWst:696-704`  
**Severity:** Medium | **Confidence:** 93%

**Root Cause:**
The intended behavior is for `feeBps` to charge the configured proportion of the wst asset, subject only to an explicit and bounded denomination-rounding policy.

The implementation first truncates the token amount to whole vault units and only then calculates the fee:

```solidity
(uint256 netUnits, uint256 feeUnits) = _takeFee(shares / UNIT_SCALE);
amountOut = netUnits * UNIT_SCALE;
fee = feeUnits * UNIT_SCALE;
require(amountOut >= minNet, TaoAlphaSwapV2__SwapAmountTooLow());
IERC20(vault).safeTransfer(_payer(), amountOut);
```

At 1% fee, 50 units produce a zero fee because integer division truncates 0.5 unit to zero. Since fee calculation is performed independently for each permissionless swap, splitting a larger swap into multiple small operations can avoid the protocol fee altogether. The same mismatch affects wst alpha-out and gamma routes that apply `_takeFee` to whole vault units.

**Impact:**
Users can avoid or reduce protocol fees on wst vault operations by using amounts below the fee-rounding threshold or splitting a larger swap into multiple smaller swaps. At 1% fee, a 50-unit swap pays zero instead of the intended 0.5 vault units; repeated splitting can eliminate the fee entirely.

**Exploit Path:**
**Preconditions:** A wst route is active with `feeBps > 0`, and the user can submit an operation whose whole-vault-unit amount is below `10_000 / feeBps` or split a larger operation into such amounts.

1. The protocol configures `feeBps = 100` and a user submits a wst-output swap that produces 50 vault units.

2. `_deliverWst` converts the token balance to `50` whole units before fee calculation.

3. `_takeFee(50)` returns `feeUnits = 0` and `netUnits = 50`.

4. The user receives the full 50 units; alternatively, a larger trade can be split into multiple sub-100-unit swaps to avoid fees repeatedly.

**Recommendation:**
Compute the fee in token wei before reducing to whole vault units, then round according to the intended policy:

```solidity
uint256 rawFee = (shares * feeBps) / 10_000;
uint256 feeShares = (rawFee / UNIT_SCALE) * UNIT_SCALE;
uint256 netShares = shares - feeShares;
amountOut = netShares;
fee = feeShares;
```

If the protocol wants to prevent fee avoidance from denomination rounding, round the fee up to one vault unit whenever a nonzero raw fee exists:

```solidity
uint256 feeUnits = (units * feeBps) / 10_000;
if (feeBps != 0 && units != 0 && feeUnits == 0) feeUnits = 1;
```

---

---

#### M-61: AlphaForWstAlpha ignores the user's delegator hotkey
**Location:** `TaoAlphaSwapV2:_alphaForWstAlpha:506-537`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The AlphaForWstAlpha route should convert the user's stake on the requested subnet regardless of which validator hotkey currently holds that stake. The SwapInstructions structure includes delegatorHotkey specifically to identify the source position.

The implementation discards that field and substitutes the vault's hotkey:

```solidity
_requireSameNetuid(s.netuid, vault);
bytes32 hotkey = vault.hotkey();
transferStakeFrom(
    _payer(), address(this), hotkey,
    s.netuid, s.netuid, s.amountIn
);
```

Consequently, the staking precompile searches for the payer's amount on the vault validator rather than on the user's selected validator. A user delegated elsewhere receives a staking error and cannot reach the subsequent approval and vault deposit steps.

**Impact:**
Users with alpha delegated to a non-vault validator are unable to convert that stake directly into the corresponding wstAlpha vault position. The route reverts instead of using the caller-supplied source hotkey, forcing users through an alternative unstake-and-redeposit flow.

**Exploit Path:**
**Preconditions:** The user has stake on the requested subnet but it is delegated to a hotkey different from the configured vault.hotkey(). The user has granted the required staking allowance to the swap contract.

1. The user holds 100 alpha on subnet 1 under validator hotkey V_user and approves the swap contract for 100 alpha.

2. The user calls swap with AlphaForWstAlpha, netuid 1, vault = the subnet-1 vault, and delegatorHotkey = V_user.

3. _alphaForWstAlpha sets hotkey to vault.hotkey() and invokes transferStakeFrom for that hotkey.

4. The payer has no corresponding stake on the vault hotkey, so the precompile reverts and no wstAlpha is received.

**Recommendation:**
Use delegatorHotkey as the transfer source:

```solidity
bytes32 hotkey = s.delegatorHotkey;
require(hotkey != bytes32(0), TaoAlphaSwapV2__InvalidCall());
SubtensorStakingLib.callPrecompile(
    ISTAKING_ADDRESS,
    abi.encodeWithSelector(
        IStakingPrecompile.transferStakeFrom.selector,
        _payer(), address(this), hotkey,
        netuid, netuid, s.amountIn
    ),
    0
);
```

Keep vault.hotkey() only for checks or vault-specific operations where the vault hotkey is actually required.

---

---

#### M-62: Permissionless gamma deposit registration can lock a committed destination hotkey to another owner
**Location:** `GammaMintLib:_preflight:152-162`  
**Severity:** Medium | **Confidence:** 94%

**Root Cause:**
The intended behavior is that GammaMint can mint into the pool hotkey and transfer the resulting gamma into the recipient's committed deposit. A pre-existing deposit should be accepted only when it is owned by that recipient, while an unowned pair should be available for the recipient's first deposit.

The actual implementation leaves an unowned pair open to a third party. Once another coldkey creates the deposit, the protocol rejects it:

```solidity
(bool exists, bytes32 owner, uint64 bal,,,) =
    gamma.getGammaDeposit(netuid, depositHotkey);
if (exists && owner != recipientColdkey) {
    revert GammaMintLib__InvalidDeposit();
}
beforeBal = bal;
```

Because depositHotkey and recipientColdkey are committed in the order data or signed swap instructions, the solver cannot substitute a different destination. A front-runner can therefore convert a valid, fillable order into one that deterministically reverts until the deadline.

**Impact:**
An attacker can cheaply cause committed GammaMint orders or swaps to revert until their deadlines by claiming the target deposit hotkey under a different coldkey. This creates temporary settlement disruption and forces affected users to wait for refund or retry with a new order.

**Exploit Path:**
**Preconditions:** The target (netuid, depositHotkey) pair is not already owned, and the attacker can submit a permissionless gamma deposit-registration call before the destination fill.

1. A user opens an order with netuid 7, depositHotkey H, and recipientColdkey C_user; the Open event exposes H.

2. The attacker registers a 0.1-gamma deposit at (7, H) under C_attacker before the solver's fill transaction.

3. The solver submits the unchanged fill, and GammaMintLib._preflight detects that H is owned by C_attacker rather than C_user.

4. The fill reverts on every attempt using the committed order data, leaving the order to expire and requiring a later refund.

**Additional context:**

- The attack specifically converts an initially valid first-use destination into a permanently invalid destination because the solver cannot substitute another hotkey after the order is committed.
- The attack targets an already-open order by occupying the selected hotkey before fill, creating a repeatable denial of settlement.
- The issue is framed as a targeted availability failure that delays recovery until the order deadline and refund path.
- The opened-order path is vulnerable to occupation after escrow is accepted, so the reservation must remain valid between opening and the eventual fill.
- Also affects: `TaoFullSettlerV2:_mintGamma`.
- Also impacts: The escrowed order cannot be filled before its deadline and must follow the delayed refund path. This creates a permissionless griefing condition and temporarily locks the user's escrowed funds.

**Recommendation:**
Reserve the pair for the recipient at order creation or use a protocol-controlled reservation record checked before minting:

```solidity
mapping(uint16 => mapping(bytes32 => bytes32)) internal depositOwner;

function reserveDeposit(uint16 netuid, bytes32 hotkey, bytes32 recipient) internal {
    bytes32 current = depositOwner[netuid][hotkey];
    require(current == bytes32(0) || current == recipient, "reserved");
    depositOwner[netuid][hotkey] = recipient;
}
```

Then call reserveDeposit when constructing the order and require the stored reservation to match recipientColdkey in _preflight. A stronger alternative is to derive a protocol-specific hotkey or use a pre-registration mechanism that binds ownership before the public order is announced.

---

---

#### M-63: Gamma mint debit validation is coupled to an immutable 500-rao existential deposit
**Location:** `GammaMintLib.sol:23-28`  
**Severity:** Medium | **Confidence:** 86%

**Root Cause:**
The intended behavior is to accept the small native balance remainder that Subtensor deliberately preserves when debiting a mapped account. That tolerance must match the runtime's actual existential deposit.

GammaMintLib instead hardcodes the tolerance to 500 rao:

```solidity
uint256 internal constant EXISTENTIAL_DEPOSIT_WEI = 500 * 1e9;
...
if (debited == 0 || debited > requested || requested - debited > EXISTENTIAL_DEPOSIT_WEI) {
    revert GammaMintLib__DebitMismatch();
}
```

Because the runtime determines the preserved amount and the contract never reads it, a changed ED produces false debit-mismatch reverts or an overly permissive acceptance range. This affects every gamma mint path using _mintTao, including TaoFullSettlerV2 and related helper flows.

**Impact:**
A runtime configuration or upgrade that changes the effective existential deposit can make Tao and related gamma mint paths revert systematically, causing an operational freeze of those flows. The issue is an integration fragility rather than an attacker-controlled fund-theft path.

**Exploit Path:**
**Preconditions:** The external Subtensor runtime's effective Preservation existential deposit differs from 500 rao, and a gamma mint observes a residual debit difference outside the hardcoded 500-rao tolerance.

1. The contract is deployed with EXISTENTIAL_DEPOSIT_WEI fixed at 500 rao.

2. A Subtensor runtime upgrade changes the mapped-account ED to 1,000 rao.

3. mintGamma succeeds but leaves 600 rao preserved, so the measured debit is request minus 600 rao.

4. GammaMintLib rejects the successful mint and the gamma settlement transaction reverts.

**Recommendation:**
Use a deployment-configured tolerance rather than a compile-time constant.

```solidity
uint256 public immutable existentialDepositWei;

constructor(uint256 edWei) {
    existentialDepositWei = edWei;
}

if (requested - debited > existentialDepositWei) revert GammaMintLib__DebitMismatch();
```

Preferably, validate the configured value against a runtime accessor or a pinned Subtensor runtime version during deployment and migration.

---

---

#### M-64: Permissionless dust in the pool deposit blocks gamma mint forwarding
**Location:** `GammaMintLib:mintTaoAndTransfer:42-53`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
The intended invariant is that each gamma mint can create a temporary pool deposit, forward the newly minted gamma to the user's destination deposit, and leave no invalid residual balance in the pool deposit. GammaMintLib measures the new credit to avoid treating unrelated existing balance as minted output.

The actual forwarding step transfers only the measured credit:

```solidity
uint64 beforeBal = _preflight(gamma, netuid, depositHotkey, recipientColdkey);
uint64 credited = _mintTao(gamma, poolHotkey, netuid, amountRao, minOut);
// ...
gamma.transferGamma(
    recipientColdkey, true, poolHotkey, true, depositHotkey, netuid, credited
);
```

A pre-existing dust balance remains after the transfer. Because the Subtensor precompile rejects a nonzero origin deposit below its minimum remainder, the transaction reverts. The pool deposit is protocol-owned and deterministic, so a permissionless dust injection can put every later mint on that subnet into this failure state.

**Impact:**
A negligible permissionless dust transfer can temporarily deny all gamma mints using the affected pool hotkey. The issue is serious operationally but is recoverable by an authorized sweep, so the appropriate severity is Medium rather than High.

**Exploit Path:**
**Preconditions:** Attacker can call the gamma precompile and create a sub-minimum balance in the deployed contract's poolHotkey deposit; the affected pool hotkey is used for a subsequent gamma mint.

1. Attacker calls the permissionless gamma precompile to transfer one sub-minimum gamma unit to the deployed contract's mapped coldkey and poolHotkey deposit on a subnet.

2. A user invokes a gamma mint route, causing _mintTao or _mintStake to measure the pool balance before and after minting.

3. _transferAndMeasure transfers only the newly credited amount, leaving the attacker's dust in the pool deposit.

4. The gamma precompile rejects the nonzero sub-minimum remainder, reverting the mint and leaving subsequent gamma mints blocked until recovery.

**Recommendation:**
Ensure the pool deposit is empty before every mint, using an authorized cleanup path for any residual balance:

```solidity
uint64 poolBefore = _poolBalance(gamma, netuid, poolHotkey);
if (poolBefore != 0) {
    gamma.transferGamma(recoveryColdkey, true, poolHotkey, false, bytes32(0), netuid, poolBefore);
}
uint64 credited = _mintTao(gamma, poolHotkey, netuid, amountRao, minOut);
```

Alternatively, reject any pre-existing pool balance and expose an admin recovery function that clears it before users are allowed to mint:

```solidity
if (_poolBalance(gamma, netuid, poolHotkey) != 0) {
    revert GammaMintLib__InvalidDeposit();
}
```

---

---

#### M-65: Gamma stake minting rejects runtime burn deltas outside a ±1 tolerance
**Location:** `GammaMintLib:_mintStake:108-117`  
**Severity:** Medium | **Confidence:** 72%

**Root Cause:**
The intended behavior is to ensure that a gamma mint does not silently debit an unexpected amount of stake while tolerating the runtime's legitimate integer rounding. The tolerance must match the Subtensor precompile's share-pool conversion behavior.

The implementation accepts only a one-unit deviation from the requested alpha amount:

```solidity
uint256 burned = stakeBefore - getStake(stakeHotkey, selfColdkey, netuid);
if (
    burned == 0 ||
    burned + 1 < uint256(alphaAmount) ||
    burned > uint256(alphaAmount) + 1
) revert GammaMintLib__DebitMismatch();
```

A valid runtime mint whose measured burn differs by two or more units is rejected even if the precompile has successfully produced the requested gamma credit.

**Impact:**
Stake-to-gamma routes can revert for valid Subtensor pool states when runtime rounding causes the measured burn to differ from the requested amount by more than one unit. This creates a conditional denial of service for WstAlphaForGamma and AlphaForGamma.

**Exploit Path:**
**Preconditions:** A Subtensor gamma mint must validly burn a stake amount whose observed post-call delta differs from the requested alphaAmount by more than one unit.

1. User submits an AlphaForGamma swap with alphaAmount = 1,000,000.

2. gamma.mintGammaWithStake succeeds and the pool conversion reduces the contract's stake by 999,998.

3. _mintStake computes burned = 999,998 and compares it with the requested 1,000,000.

4. The lower-bound check fails and the complete swap reverts with DebitMismatch.

**Recommendation:**
Use a tolerance derived from the runtime's documented conversion precision rather than a fixed one-unit bound:

```solidity
uint256 burned = stakeBefore - getStake(stakeHotkey, selfColdkey, netuid);
require(burned != 0, GammaMintLib__DebitMismatch());
require(burned <= uint256(alphaAmount) + MAX_BURN_ROUNDING,
    GammaMintLib__DebitMismatch());
```

The safer design is to validate the credited gamma delta against minOut and rely on the precompile for the exact stake debit, while retaining a broad sanity cap against unexpected debits.

---

---

#### M-66: fundsReceived deduplication key collides for equal same-block transfers
**Location:** `RootSettler:fundsReceived:144-161`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The intended behavior is to deduplicate retries of the same settlement transfer while allowing distinct transfers for the same bundle and amount to be credited independently.

fundsReceived currently constructs its identity from fields that are not unique per transfer:

```solidity
bytes32 transferKey = keccak256(abi.encode(
    msg.sender, fromChain, bundleId_, sentAtTimestamp,
    paymentAmount, feeAmount
));
_accountIncomingFunds(transferKey, fromChain, bundleId_,
    sentAtTimestamp, paymentAmount, feeAmount,
    paymentAmount + feeAmount, true);
```

SettlementChainFullSettlerV2 supplies block.timestamp as sentAtTimestamp. Equal calls in the same block therefore collide. The second call reverts as a duplicate, and transaction atomicity rolls back its transfer, so a legitimate batch cannot be credited in that block.

**Impact:**
Legitimate equal-sized settlement batches for one bundle cannot both be processed in the same block. The affected batch remains in origin escrow and must be retried later, creating avoidable settlement disruption.

**Exploit Path:**
**Preconditions:** Two normal sendFundsToSettlementChain calls use the same bundleId, paymentAmount, and feeAmount and are included in the same block on the settlement chain. The calls are made through the same SettlementChainFullSettlerV2 instance.

1. The bridger calls sendFundsToSettlementChain for bundle 7 with paymentAmount 100 and feeAmount 5; the settlement-chain override transfers 105 USDC and calls fundsReceived with the current block timestamp.

2. RootSettler records accountedTransfers[key] = true and credits 100 payment units plus 5 fee units.

3. The bridger submits another call for bundle 7 with the same 100/5 amounts in the same block.

4. The same key is found, fundsReceived reverts with RootSettler__AlreadyAccounted, and the second transfer and escrow deductions roll back.

**Additional context:**

- The collision is specifically demonstrated for two identical sends from the same caller in one block, with the second transaction reverting atomically rather than silently losing funds.
- The issue is explicitly characterized as same-chain notification batching being unable to process equal transfers until a later retry.
- The issue is explicitly characterized as local same-chain transfers sharing block.timestamp and colliding in accountedTransfers.
- The issue proposes a caller-supplied unique transfer ID as an alternative when a source-controlled nonce cannot be added.
- The second same-block notification reverts atomically, so the defect causes processing delay rather than duplicate credit or direct fund theft.
- The collision occurs when sender, bundle, amounts, and timestamp are all equal, and the failed transfer must be retried in a later block.
- A source-side monotonic nonce is required even when equal-amount transfers share the same bundle attribution.
- The collision causes the second transaction to revert atomically, rolling back its source-side transfer rather than creating an unbacked credit.
- A source-side monotonically increasing nonce is proposed so retries retain the same identity while separate transfers receive different identities.
- Same-block collisions can cause a temporary settlement-liquidity delay when the rejected legitimate transfer must be retried with a different timestamp.
- Batching or splitting a bundle into equal tranches within one block is affected because separate authorized operations receive the same deduplication key.
- Local settlement batching can fail when a bundle is split into equal same-block tranches, even though each authorized bridge operation is a distinct transfer.
- Also affects: `SettlementChainFullSettlerV2:_bridgeFundsToSettlementChain`.
- Also impacts: A legitimate second same-chain funding transfer can revert even though its USDC transfer is distinct. When the transfer and notification are atomic, the second funding operation rolls back, causing settlement liveness disruption without directly stealing funds.
- Also impacts: A legitimate second transfer can fail to settle when it shares the first transfer's sender, bundle, amounts, and block timestamp. The transaction is atomic, so the second transfer is not irreversibly lost, but settlement is delayed and batched processing can fail.
- Also impacts: Two legitimate same-chain settlement sends with identical parameters in one block collide in RootSettler.accountedTransfers. The later send reverts and must be retried in a later block or with different parameters.

**Recommendation:**
Introduce a source-side monotonically increasing transfer nonce and include it in the notification payload:

```solidity
uint256 public nextTransferNonce;

uint256 nonce = nextTransferNonce++;
IRootSettler(root).fundsReceived(
    block.chainid, bundleId_, block.timestamp,
    paymentAmount, feeAmount, nonce
);
```

Update fundsReceived and the LayerZero compose payload to include the nonce in transferKey. If the interface cannot change, maintain a per-bundle transfer counter in the source settler and include that counter in the encoded attribution data.

---

---

#### M-67: Blacklisted previous proposer can block root-bundle rollover
**Location:** `RootSettler:proposeRootBundle:240-250`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is that a new root bundle can be proposed after the prior challenge period, with the previous proposer's refundable bond returned or recovered if the token blocks transfers to that proposer.

The actual rollover path always transfers currentBondAmount directly to previousProposer. A blacklistable token can reject that transfer, causing the complete proposeRootBundle call to revert and rolling back the new bundle state:

```solidity
if (currentBondAmount != 0 && previousProposer != address(0)) {
    i_bondToken.safeTransfer(previousProposer, currentBondAmount);
}
currentBondAmount = bondAmount;
```

This differs from withdrawFunds, which explicitly supports an admin override when the proposer is blacklisted. Without equivalent handling in proposeRootBundle, an external token blacklist creates a liveness failure in the normal bundle lifecycle.

**Impact:**
A blacklisted prior proposer can prevent subsequent root bundle proposals from being created. This can halt bundle progression, delaying solver claims and settlement finality until an administrator manually withdraws the bond through the separate recovery path.

**Exploit Path:**
**Preconditions:** An active bundle's challenge period must have ended, currentBondAmount must be nonzero, and the previous proposer must be blacklisted by the configured bond token.

1. Proposer P calls proposeRootBundle and deposits the configured bond; bundle N becomes active.

2. The challenge period expires, leaving P as previousProposer and currentBondAmount nonzero.

3. The bond token blacklists P, and a new authorized proposer calls proposeRootBundle.

4. safeTransfer(previousProposer, currentBondAmount) reverts, so bundle N+1 is not created and root settlement remains stuck until admin recovery.

**Additional context:**

- The failure is tied to an external blacklistable bond token and can be addressed by selecting a governance-controlled recovery recipient using the same condition as withdrawFunds.
- The failure occurs after the new proposer's bond is received, but the reverting refund atomically rolls back the entire new proposal.
- The failure is recoverable through a separate administrative withdrawal path, but that path requires manual intervention and does not preserve automatic proposal liveness.
- The existing blacklist-aware withdrawFunds path demonstrates that recovery is possible, but it is not invoked before the inline rollover refund blocks proposal creation.

**Recommendation:**
before:
        address previousProposer = rootBundleProposals[bundleId].proposer;

        unchecked {
            rootBundleProposals[++bundleId] = RootBundle({
                repaymentRoot: repaymentRoot,
                slowRelayRoot: slowRelayRoot,
                proposer: msg.sender,
                challengePeriodEndTimestamp: challengePeriodEndTimestamp,
                disputeStatus: Dispute.NOT_DISPUTED
            });
        }
        i_bondToken.safeTransferFrom(msg.sender, address(this), bondAmount);
        if (currentBondAmount != 0 && previousProposer != address(0)) {
            i_bondToken.safeTransfer(previousProposer, currentBondAmount);
        }
        currentBondAmount = bondAmount;

after:
        require(currentBondAmount == 0);

        unchecked {
            rootBundleProposals[++bundleId] = RootBundle({
                repaymentRoot: repaymentRoot,
                slowRelayRoot: slowRelayRoot,
                proposer: msg.sender,
                challengePeriodEndTimestamp: challengePeriodEndTimestamp,
                disputeStatus: Dispute.NOT_DISPUTED
            });
        }
        i_bondToken.safeTransferFrom(msg.sender, address(this), bondAmount);
        currentBondAmount = bondAmount;

---

---

#### M-68: Shared claim flag permanently blocks duplicate-recipient repayment leaves
**Location:** `RootSettler:claim:265-306`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is that each valid repayment leaf in a finalized Merkle root can be claimed once, while repeated claims of the same leaf are rejected.

The actual state key is claims[bundleId][recipient], although the verified leaf also contains amount. Consequently, claiming one valid amount marks every other amount for that recipient as already claimed:

```solidity
require(!claims[bundleId_][recipient], RootSettler__AlreadyClaimed());
require(MerkleProof.verify(proof, root, leaf), RootSettler__InvalidMerkleProof());
claims[bundleId_][recipient] = true;
totalAvailablePayment -= amount;
i_bondToken.safeTransfer(recipient, amount);
```

A permissionless caller can submit a valid smaller leaf first. The payment is delivered to the legitimate recipient, but the shared flag permanently prevents that recipient from claiming the remaining valid leaves.

**Impact:**
If a finalized bundle contains multiple repayment leaves for the same recipient, any caller can consume the shared claim flag with one valid leaf and permanently make the recipient's other valid repayments unclaimable. The first payment still goes to the intended recipient, so this is a denial of repayment rather than direct theft.

**Exploit Path:**
**Preconditions:** A finalized, undisputed bundle contains at least two distinct valid repayment leaves with the same recipient, and sufficient payment liquidity exists.

1. A finalized bundle contains valid leaves for `(solver, USDC, 100)` and `(solver, USDC, 900)`.

2. A third party calls `claim(100, bundleId, solver, proof100)`; the transfer succeeds and `claims[bundleId][solver]` becomes true.

3. The solver calls `claim(900, bundleId, solver, proof900)` with a valid proof.

4. The call reverts at `AlreadyClaimed`, leaving the 900-unit repayment stranded in the contract.

**Additional context:**

- The root can contain multiple repayment obligations for one recipient, and the first successful claim permanently blocks the remaining obligations.
- The same flaw is described as stranding solver repayments because the verified leaf contains amount while the replay state does not.
- The issue explicitly notes that duplicate identical leaves may require a unique index in the leaf and claim key.
- A permissionless caller can choose which valid amount-specific leaf is consumed first, permanently blocking the remaining allocation.
- The alternative fix of aggregating all obligations for a recipient into one total-amount leaf is explicitly identified.

**Recommendation:**
Key the claim status by the leaf hash rather than only by recipient:

```solidity
bytes32 leaf = keccak256(abi.encode(recipient, address(i_bondToken), amount));
require(!claims[bundleId_][leaf], RootSettler__AlreadyClaimed());
require(MerkleProof.verify(proof, rootBundleProposals[bundleId_].repaymentRoot, leaf), RootSettler__InvalidMerkleProof());
claims[bundleId_][leaf] = true;
totalAvailablePayment -= amount;
i_bondToken.safeTransfer(recipient, amount);
```

Alternatively, generate repayment roots with exactly one aggregate leaf per recipient and enforce that construction off-chain, but leaf-based tracking is the safer contract-level fix.

---

---

#### M-69: Resolving a dispute in favor of the original bundle does not end its challenge period
**Location:** `RootSettler:resolveDispute:366-377`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
Once a dispute is resolved in favor of the original root, the original proposal should become finalized immediately because the dispute resolver has already selected the correct bundle.

The original-wins branch only changes the dispute status and retains the timestamp:

```solidity
if (matchesOriginal) {
    rootBundleProposals[bundleId].disputeStatus = Dispute.DISPUTE_LOST;
}
```

Both claim() and proposeRootBundle() still require the current time to exceed challengePeriodEndTimestamp. Since that timestamp was set when the original proposal was created, it can remain in the future after resolution.

This creates a demonstrated temporal state inconsistency: the dispute is finalized but the bundle remains unusable for claims and successor proposals until the stale liveness deadline passes.

**Impact:**
Solver claims and subsequent root bundle proposals remain unavailable for the remainder of the original challenge period even after the dispute has been resolved, delaying settlement and locking repayment liquidity.

**Exploit Path:**
**Preconditions:** A root bundle is disputed and the authorized dispute resolver normally resolves the dispute in favor of the original proposal before the original challenge period expires.

1. A proposer creates bundle 1 with a challengePeriodEndTimestamp 24 hours in the future.

2. A user calls createDisputeRootBundle() before that timestamp, changing bundle 1 to IN_DISPUTE.

3. The dispute resolver calls resolveDispute() with the original repayment root; the status becomes DISPUTE_LOST, but the timestamp is unchanged.

4. A solver calls claim() or the proposer calls proposeRootBundle() before the old timestamp; each reverts with RootSettler__ChallengePeriodNotEnded().

**Additional context:**

- The unresolved timestamp creates a deterministic temporary freeze after a valid dispute is resolved in favor of the original root.
- The stale timestamp blocks both solver claims and successor root proposals until the original liveness period expires.
- The implementation already clears the timestamp in other resolution branches, making the missing reset specific to matchesOriginal.

**Recommendation:**
Reset the timestamp in the original-wins branch:

```solidity
if (matchesOriginal) {
    rootBundleProposals[bundleId].challengePeriodEndTimestamp = 0;
    rootBundleProposals[bundleId].disputeStatus = Dispute.DISPUTE_LOST;
}
```

The zero timestamp is already the mechanism used by the DISPUTE_WON and BOTH_WRONG branches to make finalized state immediately usable.

---

---

#### M-70: Recipient-collision replay state compounds global repayment depletion
**Location:** `RootSettler:claim:265-306`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
The intended behavior is for each amount-specific repayment authorization to be claimable once and for claims from separate bundles not to invalidate one another through an untracked shared reserve. A recipient may have multiple allocations, and each finalized allocation should remain independently payable.

The implementation uses a recipient-only replay flag and a single global totalAvailablePayment balance. The first leaf claimed for a recipient blocks all other leaves for that recipient, while claims from any bundle can consume the same payment pool.

Consequently, a permissionless caller can determine which allocation is paid first and can cause the remaining allocation to be permanently rejected. Under an underfunded global pool, subsequent claims from unrelated bundles can also revert, compounding the repayment shortfall.

**Impact:**
A valid first claim can make additional amount-distinct allocations for the same recipient permanently unclaimable, while unrelated claims can exhaust the global payment pool and cause other finalized repayments to revert.

**Exploit Path:**
**Preconditions:** A finalized root contains multiple valid leaves for the same recipient, and totalAvailablePayment is insufficient for all aggregate obligations. No privileged access is required; any caller can execute valid claims in a chosen order.

1. Bundle 7 contains valid leaves for recipient R in amounts 100 and 200; the global pool also has claims from bundle 8.

2. A caller claims R's 100-unit leaf, setting claims[7][R] and reducing totalAvailablePayment.

3. Claims from bundle 8 consume more of the same global balance.

4. R's 200-unit proof fails with AlreadyClaimed, and other claims can fail with InsufficientBundleFunds.

**Recommendation:**
Use the complete leaf as replay state and preserve independent allocations:
```solidity
mapping(uint256 => mapping(bytes32 => bool)) public claimedLeaf;
bytes32 leaf = keccak256(abi.encode(recipient, address(i_bondToken), amount));
require(!claimedLeaf[bundleId_][leaf], RootSettler__AlreadyClaimed());
claimedLeaf[bundleId_][leaf] = true;
```

Also maintain bundle-specific payment balances:
```solidity
mapping(uint256 => uint256) public availablePaymentByBundle;
// credit the appropriate bundle on receipt
availablePaymentByBundle[bundleId_] += paymentCredit;
// debit only that bundle during claim
require(availablePaymentByBundle[bundleId_] >= amount);
availablePaymentByBundle[bundleId_] -= amount;
```

---

---

#### M-71: Arbitrary-account force-settlement via claim with missing caller-binding
**Location:** `RootSettler:claim`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
The external claim function accepts an arbitrary recipient address and is callable by any external account. It has no msg.sender == recipient check, owner restriction, or reverting trusted-router gate; its modifiers only provide reentrancy and pause protection. The caller supplies a valid amount and proof, after which claim marks claims[bundleId_][recipient] true and executes i_bondToken.safeTransfer(recipient, amount). Because the claim state omits amount, an arbitrary caller can settle one valid leaf first and permanently prevent the recipient from claiming another valid leaf for a different amount. The recipient is therefore harmed through denial of the remaining repayment and stranded funds.

**Impact:**
An arbitrary caller can force-settle a third party's valid repayment leaf and consume the shared claims[bundleId_][recipient] flag. If the recipient has another valid leaf with a different amount, that later repayment becomes permanently unclaimable, stranding funds in RootSettler and denying the recipient the remaining repayment.

**Exploit Path:**
Exploit path not specified.

**Recommendation:**
Before:
```solidity
    function claim(
        uint256 amount,
        uint256 bundleId_,
        address recipient,
        bytes32[] calldata proof
    ) external nonReentrant whenNotPaused {
        require(
            uint32(block.timestamp) > rootBundleProposals[bundleId_].challengePeriodEndTimestamp,
            RootSettler__ChallengePeriodNotEnded()
        );

        require(rootBundleProposals[bundleId_].disputeStatus != Dispute.IN_DISPUTE, RootSettler__BundleInDispute());

        require(!claims[bundleId_][recipient], RootSettler__AlreadyClaimed());

        bytes32 leaf;
        // We are assuming bond token is same payment address. This is valid only on V1
        bytes32 bondTokenBytes = address(i_bondToken).toBytes32();

        assembly {
            let ptr := mload(0x40)

            mstore(ptr, recipient)
            mstore(add(ptr, 0x20), bondTokenBytes)
            mstore(add(ptr, 0x40), amount)

            leaf := keccak256(ptr, 0x60)
        }

        require(
            MerkleProof.verify(proof, rootBundleProposals[bundleId_].repaymentRoot, leaf),
            RootSettler__InvalidMerkleProof()
        );
        require(totalAvailablePayment >= amount, RootSettler__InsufficientBundleFunds());

        claims[bundleId_][recipient] = true;
        totalAvailablePayment -= amount;
        i_bondToken.safeTransfer(recipient, amount);

        emit Claim(recipient, bundleId_, amount);
    }
```

After:
```solidity
    function claim(
        uint256 amount,
        uint256 bundleId_,
        address recipient,
        bytes32[] calldata proof
    ) external nonReentrant whenNotPaused {
        require(msg.sender == recipient);
        require(
            uint32(block.timestamp) > rootBundleProposals[bundleId_].challengePeriodEndTimestamp,
            RootSettler__ChallengePeriodNotEnded()
        );

        require(rootBundleProposals[bundleId_].disputeStatus != Dispute.IN_DISPUTE, RootSettler__BundleInDispute());

        require(!claims[bundleId_][recipient], RootSettler__AlreadyClaimed());

        bytes32 leaf;
        // We are assuming bond token is same payment address. This is valid only on V1
        bytes32 bondTokenBytes = address(i_bondToken).toBytes32();

        assembly {
            let ptr := mload(0x40)

            mstore(ptr, recipient)
            mstore(add(ptr, 0x20), bondTokenBytes)
            mstore(add(ptr, 0x40), amount)

            leaf := keccak256(ptr, 0x60)
        }

        require(
            MerkleProof.verify(proof, rootBundleProposals[bundleId_].repaymentRoot, leaf),
            RootSettler__InvalidMerkleProof()
        );
        require(totalAvailablePayment >= amount, RootSettler__InsufficientBundleFunds());

        claims[bundleId_][recipient] = true;
        totalAvailablePayment -= amount;
        i_bondToken.safeTransfer(recipient, amount);

        emit Claim(recipient, bundleId_, amount);
    }
```

---

---

#### M-72: Disputes remain admissible at the exact challenge-period end timestamp
**Location:** `src/contracts/RootSettler.sol:287`  
**Severity:** Medium | **Confidence:** 97%

**Root Cause:**
The challenge period should have one consistent terminal boundary: once the current timestamp reaches the stored end timestamp, the bundle should no longer be disputable, while claims and subsequent proposals may proceed according to the same lifecycle rule.

`createDisputeRootBundle` instead uses `currentTime <= challengePeriodEndTimestamp`, so equality is accepted and the function records a dispute after the point where the other lifecycle functions consider the challenge period finished. This creates a one-timestamp state inconsistency.

Because dispute creation is permissionless and sets `disputeStatus` to `IN_DISPUTE`, a caller included at the exact boundary can temporarily block claims and new proposals until the dispute resolver acts.

**Impact:**
A dispute can be created at the exact timestamp at which claims and new proposals are otherwise considered unlocked, causing a temporary inconsistent state and potentially delaying settlement operations until the dispute is resolved.

**Exploit Path:**
**Preconditions:** An active, undisputed root bundle exists, and the transaction is included at exactly its `challengePeriodEndTimestamp`. The caller must approve `bondAmount` of the bond token; no privileged role is required.

1. A bundle is finalized with `challengePeriodEndTimestamp = T`, and no dispute currently exists.

2. At block timestamp `T`, an unprivileged caller invokes `createDisputeRootBundle` with a distinct nonzero repayment root and posts the required bond.

3. The `currentTime <= T` check passes, setting the bundle status to `IN_DISPUTE`.

4. `claim` and `proposeRootBundle` are blocked by their `timestamp > T`/dispute checks until administrative resolution, creating a temporary settlement DoS.

**Recommendation:**
Change the dispute boundary to strict less-than so equality is treated as the end of the challenge period:

```solidity
require(
    currentTime < rootBundleProposals[bundleId].challengePeriodEndTimestamp,
    RootSettler__ChallengePeriodEnded()
);
```

Alternatively, if equality is intended to remain disputable, change the corresponding claim and proposal guards to use `>=` and document that convention consistently.

---

---

#### M-73: Same-chain fills do not finalize order status or clear order fees
**Location:** `OftFullSettlerV2:_settleSameChain:80-90`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The intended behavior is that a successfully filled same-chain order transitions from Deposited to Claimed, its fee record is consumed, aggregate balances are updated, and the escrowed asset is paid to the settlement recipient.

The actual _settleSameChain implementation updates only the aggregate fee and principal balances and transfers the token. It reads orderFee[orderId] but never deletes it, and it never changes orderStatus[orderId]. Thus the order remains explicitly Deposited after its escrow has been released.

fillRecords prevents the stale status from directly enabling a second fill, but it does not repair the observable lifecycle state or remove the dangling fee liability. Integrations, accounting checks, and future contract logic that use these fields can consequently treat a settled order as still deposited.

**Impact:**
Successfully settled same-chain orders remain marked as Deposited and retain stale per-order fee records. This misstates outstanding liabilities and can break integrations or future lifecycle logic that relies on orderStatus or orderFee.

**Exploit Path:**
**Preconditions:** A same-chain wst-token order is opened through OftFullSettlerV2 and successfully filled.

1. User opens a same-chain wstTAO or wstAlpha order; orderStatus is Deposited and orderFee contains the protocol fee.

2. Solver calls fill with valid filler data and payTo.

3. _settleSameChain transfers order.inputAmount and moves the fee into balanceSameChainFees, but leaves orderStatus and orderFee unchanged.

4. orderStatus(orderId) still returns Deposited and orderFee(orderId) remains nonzero even though the order has been paid and fillRecords is set.

**Additional context:**

- The same stale state persists indefinitely even though the fee has been transferred from pending accounting into the aggregate realized-fee balance.
- The settlement path explicitly performs the token transfer and aggregate accounting but omits both lifecycle updates, leaving contradictory public state.
- The stale status and fee record remain after payment, while `fillRecords` and refund checks only prevent replay or refund and do not repair storage.
- A successful same-chain settlement remains marked `Deposited`; the fill record prevents replay but does not transition the order to `Claimed`.
- The stale per-order fee can cause future accounting, recovery, or reporting logic to treat an already-realized fee as still outstanding or count it in addition to the realized-fee aggregate.
- Also affects: `FullSettlerV2:fill`.

**Recommendation:**
Mark the order claimed and delete the consumed fee record during settlement.

```solidity
uint256 fee = orderFee[orderId];
delete orderFee[orderId];
orderStatus[orderId] = OrderStatus.Claimed;

pendingSameChainFees[order.inputToken] -= fee;
balanceSameChainFees[order.inputToken] += fee;
```

---

---

#### M-74: Protocol fees create non-unit wst token balances
**Location:** `OftFullSettlerV2.sol:_settleSameChain:80-92`  
**Severity:** Medium | **Confidence:** 97%

**Root Cause:**
The intended behavior is for wst OFT escrow, protocol fees, and solver payouts to remain compatible with the vault's unit-based redemption model. A wst balance paid to a solver should be redeemable through the supported settlement and swap routes.

The inherited collection code calculates fees directly in raw token units and does not preserve UNIT_SCALE alignment:

```solidity
uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
orderData.inputAmount -= fee;
pendingSameChainFees[orderData.inputToken] += fee;
balanceSameChain[orderData.inputToken] += orderData.inputAmount;
```

OftFullSettlerV2 then transfers the unaligned net amount to payTo. The protocol's downstream wst paths reject such amounts with `% 1e9 == 0`, so normal fee charging can produce balances that the supported redemption flows cannot process.

**Impact:**
Solvers can receive wst token balances that cannot be passed to the protocol's redemption and swap paths, while fee balances can also contain non-unit amounts that are incompatible with the intended vault-unit accounting.

**Exploit Path:**
**Preconditions:** A same-chain wst sell is enabled, protocolFeeBps > 0, and the fee calculation produces a post-fee amount that is not divisible by UNIT_SCALE (1e9).

1. Set protocolFeeBps to 100 and open a same-chain wstTao sell with inputAmount = 1,000,000,001,000,000,000 wei.

2. _collectInputTokens calculates a 1% fee of 10,000,000,010,000,000 wei and records net inputAmount = 990,000,000,990,000,000 wei.

3. The order is filled and _settleSameChain transfers that net amount to the solver while recording the fee separately.

4. The solver calls a supported wst redemption route, but _pullWst or _redeemWstToUsdc reverts because the amount modulo 1e9 is nonzero.

**Additional context:**

- A one-unit deposit can be split into a fractional fee and fractional payout, causing both resulting balances to fail whole-unit redemption requirements.
- The issue affects both the principal credited to the settlement balance and the fee credited to pending fee accounting; both should be represented at vault-unit granularity.
- The resulting fractional payout strands value in the solver's settlement asset until later aggregation, creating liquidity fragmentation even when accounting remains conserved.
- Specifically demonstrates that even a one-unit deposit can split into fractional principal and fee balances, creating a low-value usability and accounting failure in addition to the broader redemption incompatibility.
- Also affects: `FullSettlerV2:_collectInputTokens`.
- Also impacts: A same-chain wst sale can leave both the solver-paid principal and the protocol fee below the vault's minimum unit granularity. Each balance may be unusable for redemption unless it is later aggregated with compatible dust, creating persistent accounting and liquidity fragmentation.

**Recommendation:**
Require the post-fee principal to remain unit-aligned:

```solidity
uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
uint256 netAmount = orderData.inputAmount - fee;
require(netAmount % UNIT_SCALE == 0, FullSettler__InvalidAmount());
orderData.inputAmount = netAmount;
```

Alternatively, round the fee to UNIT_SCALE and explicitly account any remainder according to a documented policy, ensuring both the solver payout and fee balance remain redeemable.

---

---

#### M-75: OftFullSettlerV2 accepts same-chain delivery orders that its fill path rejects
**Location:** `OftFullSettlerV2:_validateSameChain:55-79`  
**Severity:** Medium | **Confidence:** 97%

**Root Cause:**
A same-chain wst OFT order should be accepted only when the configured settler has a fill implementation capable of delivering that order's output and handling all associated delivery metadata.

OftFullSettlerV2 accepts a same-chain order when exactly one of its input and output tokens is a recognized wst OFT. Separately, inherited validation permits a nonzero deliveryBeneficiary for a Subtensor destination with empty subtensorData. However, OftFullSettlerV2 inherits FullSettlerV2._executeFill, which rejects every nonzero deliveryBeneficiary:

```solidity
require(order.deliveryBeneficiary == bytes32(0), FullSettler__InvalidCall());
_requireEvmRecipient(recipientAddress);
if (fillerData.length > 0) {
    _swapTokens(order, solver, recipientAddress, fillerData);
}
```

Consequently, the order can be escrowed successfully but no fill can complete it. The user experiences a temporary lock until the refund deadline rather than receiving the configured output.

**Impact:**
Users can escrow funds into an order that no solver can fill. The funds remain locked until the fill deadline and subsequent refund operation becomes available, creating a temporary availability failure for the affected order class.

**Exploit Path:**
**Preconditions:** The OftFullSettlerV2 deployment runs on the configured Subtensor chain, has wst OFTs enabled, and accepts a same-chain order carrying a nonzero deliveryBeneficiary with empty subtensorData.

1. On a Subtensor-chain OftFullSettlerV2 deployment, open a same-chain order with USDC input, a wst OFT output, nonzero deliveryBeneficiary, matching deliveryEid, and empty subtensorData.

2. _validateSameChain and _validateOpenOrder accept the order, and _collectInputTokens credits same-chain escrow.

3. A solver calls fill with the canonical order data.

4. FullSettlerV2._executeFill reverts on the nonzero deliveryBeneficiary, so the order remains Deposited until it becomes refundable.

**Recommendation:**
before:
    function _validateSameChain(
        InputOrderData memory input
    ) internal view override {
        if (input.destinationChainId != block.chainid) {
            require(!_isWstOft(input.inputToken), FullSettler__InvalidInputToken());
            return;
        }

        bool inputIsWstOft = _isWstOft(input.inputToken);
        bool outputIsWstOft = _isWstOft(input.outputToken);
        require(!(inputIsWstOft && outputIsWstOft), FullSettlerV2__InvalidOutputToken());
        require(inputIsWstOft != outputIsWstOft, FullSettler__WrongChain(input.destinationChainId));
        if (!inputIsWstOft) return;

        require(input.inputTokenToSwapFrom == address(0), FullSettler__InvalidInputToken());
        require(
            input.outputToken == i_usdcAddress || input.outputToken == NATIVE_TOKEN, FullSettlerV2__InvalidOutputToken()
        );
    }

after:
    function _validateSameChain(
        InputOrderData memory input
    ) internal view override {
        if (input.destinationChainId != block.chainid) {
            require(!_isWstOft(input.inputToken), FullSettler__InvalidInputToken());
            return;
        }

        bool inputIsWstOft = _isWstOft(input.inputToken);
        bool outputIsWstOft = _isWstOft(input.outputToken);
        require(!(inputIsWstOft && outputIsWstOft), FullSettlerV2__InvalidOutputToken());
        require(inputIsWstOft != outputIsWstOft, FullSettler__WrongChain(input.destinationChainId));
        if (!inputIsWstOft) return;

        require(input.inputTokenToSwapFrom == address(0), FullSettler__InvalidInputToken());
        require(
            input.outputToken == i_usdcAddress || input.outputToken == NATIVE_TOKEN, FullSettlerV2__InvalidOutputToken()
        );
        require(input.deliveryBeneficiary == bytes32(0), FullSettlerV2__InvalidDelivery());
    }

---

---

#### M-76: Cross-chain orders can be funded with unsupported wst OFT inputs
**Location:** `OftFullSettlerV2:_validateSameChain:46-51`  
**Severity:** Medium | **Confidence:** 97%

**Root Cause:**
The intended behavior is to reject a cross-chain order whenever the asset supplied by the user is a supported wst OFT. Cross-chain settlement should only accept the supported escrow flow, while same-chain wst routes are handled separately.

The actual validation checks the wrong field. In the cross-chain branch, `input.inputToken` denotes the post-swap escrow token, while `input.inputTokenToSwapFrom` denotes the token pulled from the user:

```solidity
if (input.destinationChainId != block.chainid) {
    require(!_isWstOft(input.inputToken), FullSettler__InvalidInputToken());
    return;
}
```

A user can therefore set `inputToken` to USDC and `inputTokenToSwapFrom` to a wst OFT. The later transfer path pulls the OFT and swaps or redeems it into USDC, allowing the excluded cross-chain funding route to proceed.

**Impact:**
The route restriction is bypassed and unsupported cross-chain wst-OFT input orders can be created. This exposes the protocol to a flow it explicitly excludes and may cause operational or settlement incompatibilities if the associated OFT redemption, pricing, or liquidity assumptions are not valid for cross-chain orders.

**Exploit Path:**
**Preconditions:** The chain must have a supported wst OFT and a functioning redemption or swap path into USDC; the user must own and approve the wst OFT.

1. Set `inputTokenToSwapFrom = supportedWstOft`, `inputToken = i_usdcAddress`, provide a nonzero source amount, and choose a different destination chain.

2. Call `open` with valid deadlines, recipient, and destination settler data; `_validateSameChain` sees USDC and accepts the cross-chain route.

3. `_transferInputTokens` executes `safeTransferFrom` for the wst OFT and `_swapOnRouter` converts it to USDC.

4. The order enters `Deposited` status with cross-chain USDC escrow even though its actual funding token was an excluded wst OFT.

**Recommendation:**
Check the source token in the cross-chain branch:

```solidity
if (input.destinationChainId != block.chainid) {
    require(
        !_isWstOft(input.inputTokenToSwapFrom),
        FullSettler__InvalidInputToken()
    );
    return;
}
```

If direct USDC input is represented by `address(0)`, retain that convention and only apply `_isWstOft` when `inputTokenToSwapFrom` is nonzero.

---

---

#### M-77: Wst fill call builders generate filler data rejected by FullSettlerV2
**Location:** `WstFillCallBuilder.sol:buildWstTaoCalls:115-146`  
**Severity:** Medium | **Confidence:** 100%

**Root Cause:**
The intended behavior is for each call builder to produce a complete solver batch whose final fill call matches the destination settler's ABI and validation requirements.

The actual primary builders call _fill, which supplies bytes("") as fillerData. FullSettlerV2.fill requires at least 64 bytes, requires an ABI tuple offset of 32, and decodes a nonzero payTo address. Consequently, the final call generated by both primary builders always reverts before settlement.

Because SolverExecutor.execute requires every inner call to succeed, this failure rolls back the entire batch. The V2-specific builder functions avoid the issue by encoding FillData, but callers using the primary builders remain unable to execute these fills.

**Impact:**
The standard automated solver pipeline for wstTAO and wstAlpha fills is unusable. The preceding calls are rolled back atomically, so no funds are lost, but fills constructed through these builders cannot execute until corrected or bypassed.

**Exploit Path:**
**Preconditions:** A solver uses buildWstTaoCalls or buildWstAlphaCalls rather than the V2 builder variants or custom calldata. The target settler is a FullSettlerV2 implementation that enforces the shown FillData validation.

1. A solver calls buildWstTaoCalls or buildWstAlphaCalls and receives a batch whose final call uses _fill with fillerData = bytes("").

2. The solver invokes SolverExecutor.execute with that batch; the preparatory token, swap, unwrap, deposit, and approval calls run within the transaction.

3. The final call invokes FullSettlerV2.fill with zero-length fillerData.

4. FullSettlerV2.fill reverts at the length check, SolverExecutor reverts the batch, and the intent remains unfilled.

**Additional context:**

- Also affects: `WstFillCallBuilder:_fill`.
- Also impacts: Using the base builder functions against FullSettlerV2 causes every generated fill call to revert after the preceding asset-conversion calls, preventing settlement through that batch path.

**Recommendation:**
Use the existing V2 encoding for the primary builders and add payTo to their parameters:

```solidity
calls[6] = _fillV2(params.settler, params.orderId, params.originData, payTo);
```

For the Alpha builder:

```solidity
calls[8] = _fillV2(params.settler, params.orderId, params.originData, payTo);
```

The functions should reject payTo == address(0) and payTo == the settler if those are invalid for the settlement design.

---

---

#### M-78: WstAlpha fill builder does not reconcile dynamic alpha received from staking
**Location:** `WstFillCallBuilder.sol:buildWstAlphaCalls:101-140`  
**Severity:** Medium | **Confidence:** 93%

**Root Cause:**
The intended batch flow is to convert USDC into TAO, stake the TAO on the target subnet, wrap the alpha received from that stake into wstAlpha, and then fill the order. The amount passed to the wrapping step must therefore be consistent with the amount actually credited by Subtensor.

The actual builder uses the independently supplied params.alphaAmount for both the staking approval and the wstAlpha deposit, even though call 4 stakes a fixed TAO amount whose alpha output is determined at execution time. There is no balance measurement or adjustment between addStake and deposit:

```solidity
calls[4] = _addStake(params.minWtaoOut / RAO_PER_WEI, netuid);
calls[5] = _approve(params.wstAlpha, params.alphaAmount);
calls[6] = _deposit(params.alphaAmount, params.executor, params.minUnitsOut);
```

When actual alpha is lower than alphaAmount, the deposit cannot transfer the requested amount and SolverExecutor reverts the complete batch. This prevents otherwise valid wstAlpha fills whenever the off-chain quote is stale.

**Impact:**
A solver batch can deterministically revert when the alpha credited by addStake is below params.alphaAmount, preventing the fill and potentially causing the order to expire.

**Exploit Path:**
**Preconditions:** A solver uses buildWstAlphaCalls with params.alphaAmount greater than the alpha actually credited by the generated addStake call.

1. The solver generates buildWstAlphaCalls with minWtaoOut corresponding to 100 TAO and alphaAmount equal to the quoted output of 1,000 alpha.

2. Before execution, the dynamic subnet rate changes and addStake credits only 990 alpha to the SolverExecutor.

3. The batch approves and calls deposit for 1,000 alpha, exceeding the executor's actual alpha balance.

4. deposit reverts and SolverExecutor.execute reverts atomically, so the destination fill is not completed.

**Recommendation:**
Measure the executor's actual alpha balance after staking and pass the measured delta to the deposit call. The builder can use an executor helper that performs the stake, reads the balance, checks a minimum, and deposits that measured amount.

```solidity
uint256 beforeAlpha = IERC20(params.wstAlpha).balanceOf(params.executor);
// perform addStake(...)
uint256 actualAlpha = IERC20(params.wstAlpha).balanceOf(params.executor) - beforeAlpha;
require(actualAlpha >= params.alphaAmount, "alpha slippage");
// approve and deposit actualAlpha
```

Alternatively, make the fill executor dynamically derive the amount from the staking balance and use params.alphaAmount only as a minimum acceptable alpha output.

---

---

#### M-79: Wst fill call builders discard swap output above the slippage minimum
**Location:** `WstFillCallBuilder:buildWstTaoCalls:105-134`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The builder should use the actual amount produced by the USDC-to-WTAO swap when constructing the vault deposit or stake operation. `minWtaoOut` is only a lower-bound slippage parameter and is not an exact output amount.

The generated calls nevertheless withdraw and consume exactly `minWtaoOut`. Any swap output above that value is left in the executor, and the amount used for the vault operation is unrelated to the actual swap balance.

This creates a functional failure mode: a batch can revert because the minimum amount is insufficient even though the swap produced enough WTAO in total. When it succeeds, the unconsumed output remains in solver-owned custody rather than being used for the intended fill.

**Impact:**
Solver fill batches can fail unnecessarily or leave excess WTAO stranded in the solver executor. This can delay or prevent fills and may cause otherwise viable orders to miss their fill deadlines.

**Exploit Path:**
**Preconditions:** A solver uses either Wst builder with a slippage minimum below the actual swap output. The vault's required units may exceed what the minimum amount can produce.

1. Build a WstTAO batch with `minWtaoOut = 1 WTAO` and `minUnitsOut` requiring 1.5 WTAO.

2. The executor swaps USDC and receives 2 WTAO because the market rate is favorable.

3. The generated batch withdraws only 1 WTAO and deposits only that amount into the wstTAO vault.

4. The vault rejects the deposit because 1 WTAO cannot satisfy `minUnitsOut`, and the full batch reverts despite the executor holding sufficient WTAO.

**Recommendation:**
Add an executor helper that measures the WTAO balance delta and uses the measured amount for withdrawal and deposit:
```solidity
function unwrapAndDeposit(
    address wtao,
    address vault,
    uint256 minUnits
) external onlyOwner {
    uint256 amount = IERC20(wtao).balanceOf(address(this));
    IWETH9(wtao).withdraw(amount);
    IWstTaoDeposit(vault).deposit{value: amount}(owner, minUnits);
}
```

For the wstAlpha path, use the same balance-delta approach before calling `addStake`; do not encode `minWtaoOut` as the stake amount.

---

---

#### M-80: Untrusted dispute submission forces active bundle into administrative freeze
**Location:** `RootSettler:createDisputeRootBundle:315-340`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The dispute mechanism should let a caller challenge an objectively invalid root while ensuring that the claim system cannot be frozen indefinitely by arbitrary input.

Here, the entry point is permissionless and accepts any different nonzero repayment root. It immediately changes the active bundle state:

```solidity
require(rootBundle.repaymentRoot != proposal.repaymentRoot);
proposal.disputeStatus = Dispute.IN_DISPUTE;
i_bondToken.safeTransferFrom(msg.sender, address(this), bondAmount);
currentBondAmount += bondAmount;
disputeRootBundle = rootBundle;
```

Because claim and proposeRootBundle reject IN_DISPUTE, an untrusted caller can force both repayment and bundle advancement to stop without demonstrating an invalid root. Only the administrative dispute resolver can restore progress.

**Impact:**
Any funded account can force the active root bundle into dispute and block solver claims and new root proposals until the dispute resolver intervenes. The caller cannot redirect repayment funds, but can impose arbitrary downtime at the cost of the dispute bond.

**Exploit Path:**
**Preconditions:** A proposed bundle is within its challenge period and has not already been disputed; the attacker can approve and transfer the configured bond.

1. Bundle `N` is proposed and remains inside its challenge window.

2. An attacker calls `createDisputeRootBundle` with any different nonzero repayment root and posts the bond.

3. The contract stores the alternative bundle and marks bundle `N` as `IN_DISPUTE`; valid claims now revert.

4. New proposals also revert until `resolveDispute` is called by `DISPUTE_RESOLVER_ROLE`, regardless of whether the alternative root was supported by evidence.

**Recommendation:**
Gate dispute creation on objective evidence tied to the active root, for example:

```solidity
require(
    _validDisputeProof(rootBundle, proof),
    RootSettler__InvalidDisputeProof()
);
rootBundleProposals[bundleId].disputeStatus = Dispute.IN_DISPUTE;
```

Also add a resolution deadline and a public fallback that clears or finalizes an unresolved dispute so the permissionless entry point cannot create an unbounded system-wide lock.

---

---

#### M-81: Resolve uses the pre-swap floor instead of the actual escrow amount
**Location:** `FullSettlerV2:resolve:220-241`  
**Severity:** Medium | **Confidence:** 97%

**Root Cause:**
The intended behavior of `resolve` and `resolveFor` is to expose the same canonical order terms that fillers use after opening, including a consistent order ID and the minimum amount received by the filler. For a direct escrow, the submitted input amount is sufficient to derive those terms.

For a router order, opening executes the swap and uses the actual output. The view functions instead apply the protocol fee to the original minimum amount without executing or quoting the swap:

```solidity
OrderData memory orderData =
    _mapInputOrderDataToOrderData(inputOrderData, destinationSettler_, order.fillDeadline);
if (protocolFeeBps != 0) {
    uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
    orderData.inputAmount -= fee;
}
```

If the swap returns more than the minimum, this produces a different amount, a different hash input for the order ID, and an understated `minReceived` value compared with the order actually emitted by `open`.

**Impact:**
Consumers relying on `resolve` or `resolveFor` receive an order representation that does not match the order emitted by `open` or `openFor`, potentially causing incorrect filler indexing, repayment construction, and liability calculations.

**Exploit Path:**
**Preconditions:** The order uses the origin router path and the actual swap output is greater than the submitted `inputAmount` floor; a nonzero protocol fee makes the discrepancy visible in the returned net amount.

1. A user submits a router order with `inputAmount = 2,000 USDC` as the minimum and a swap input that produces 2,100 USDC.

2. `open` executes the swap, deducts a 1% fee from 2,100 USDC, and records 2,079 USDC in the canonical order.

3. `resolve` skips the swap and deducts 1% from 2,000 USDC, returning 1,980 USDC as `minReceived[0].amount`.

4. The order ID and liability information derived from `resolve` differ from the event and state associated with the opened order.

**Recommendation:**
Use a canonical minimum-based order ID and retain actual proceeds only in accounting:

```solidity
// OrderData used for the ID and resolved representation
orderData.inputAmount = inputOrderData.inputAmount;
bytes32 orderId = _orderId(orderData);

// Separately account actualAmountOut after the swap
balanceEscrowed += actualAmountOut - feeAmount;
```

Alternatively, add a deterministic quote path and make both `open` and `resolve` use the exact same quoted amount; a static view must not silently substitute the pre-swap floor for actual proceeds.

---

---

#### M-82: Sub-quantum OFT delivery orders are accepted but unfillable
**Location:** `TaoFullSettlerV2:_sendVaultOft:252-276`  
**Severity:** Medium | **Confidence:** 98%

**Root Cause:**
The intended behavior is that an accepted OFT delivery order contains enough local-denomination output to produce at least one transferable shared-decimal unit.

The actual fill path floors the amount and rejects zero:

```solidity
uint256 rate = 10 ** uint256(
    IERC20Metadata(vault).decimals() - IOFT(vault).sharedDecimals()
);
uint256 amountSent = (order.outputAmount / rate) * rate;
require(amountSent != 0, FullSettler__InvalidAmount());
```

`_validateOpenOrder` does not perform this conversion-size validation. A positive amount below `rate` is therefore accepted and escrowed, but every fill reaches the zero check and reverts. The user's funds are not permanently stolen, but they are unavailable until the deadline and refund path complete.

**Impact:**
Orders with a positive output below the OFT conversion quantum cannot be delivered and remain locked until the fill deadline and subsequent refund processing.

**Exploit Path:**
**Preconditions:** The order has a valid Subtensor delivery beneficiary/EID and a configured wst OFT whose local output amount is positive but smaller than its local-to-shared-decimal conversion rate.

1. Select a configured wst OFT with conversion rate `rate` and open a Subtensor delivery order with `0 < outputAmount < rate`.

2. The delivery beneficiary/EID and empty `subtensorData` satisfy open validation, so the input is escrowed.

3. A solver calls `fill`; `_sendVaultOft` computes `(outputAmount / rate) * rate == 0`.

4. The zero-amount check reverts before the OFT send, leaving the order unfillable until refund processing.

**Additional context:**

- The unfillable order also causes failed solver attempts and leaves deposited funds unavailable until the bounded deadline and refund path complete.

**Recommendation:**
Add an open-time validation helper that checks the configured OFT quantum:

```solidity
uint256 rate = 10 ** uint256(
    IERC20Metadata(inputOrderData.outputToken).decimals()
        - IOFT(inputOrderData.outputToken).sharedDecimals()
);
require(inputOrderData.outputAmount >= rate, FullSettler__InvalidAmount());
```

The check should first confirm that the output token is an approved wst OFT, and the fill should retain the existing defense-in-depth assertion:

```solidity
require(amountSent != 0, FullSettler__InvalidAmount());
```

---

---

#### M-83: Blacklisted proposer refund can revert the next root bundle proposal
**Location:** `RootSettler.sol:proposeRootBundle:232-239`  
**Severity:** Medium | **Confidence:** 96%

**Root Cause:**
The intended behavior is that a new root bundle can be proposed after the prior bundle's challenge period, while the prior proposer receives its bond back. Refund failure caused by an external token blacklist should not prevent the new bundle from being accepted.

The current implementation transfers the new bond and then performs an unconditional transfer to the prior proposer:

```solidity
address previousProposer = rootBundleProposals[bundleId].proposer;
i_bondToken.safeTransferFrom(msg.sender, address(this), bondAmount);
if (currentBondAmount != 0 && previousProposer != address(0)) {
    i_bondToken.safeTransfer(previousProposer, currentBondAmount);
}
currentBondAmount = bondAmount;
```

If USDC rejects transfers to `previousProposer`, the whole proposal reverts. Although `withdrawFunds` allows an admin to redirect a blacklisted bond after liveness has elapsed, this recovery requires manual intervention and does not prevent the temporary settlement blockade.

**Impact:**
A blacklisted previous proposer can cause every subsequent proposal attempt to revert until an administrator withdraws the active bond through the blacklist recovery path. During that interval, new root bundles cannot be published and settlement progress can be delayed.

**Exploit Path:**
**Preconditions:** An active bundle proposer is blacklisted by the bond token, and the active bundle has passed its challenge period without being resolved as disputed.

1. Proposer A submits bundle N, and `currentBondAmount` is set to the required bond.

2. USDC blacklists Proposer A; bundle N later passes its challenge period.

3. Proposer B calls `proposeRootBundle` for bundle N+1, but `safeTransfer(ProposerA, currentBondAmount)` reverts.

4. All further proposals revert until an admin calls `withdrawFunds` to a non-blacklisted recipient, clearing `currentBondAmount`.

**Recommendation:**
Handle a failed refund without reverting the new proposal, while preserving the bond as recoverable accounting:

```solidity
if (currentBondAmount != 0 && previousProposer != address(0)) {
    try i_bondToken.transfer(previousProposer, currentBondAmount) returns (bool ok) {
        if (!ok) pendingBondRefund[previousProposer] += currentBondAmount;
    } catch {
        pendingBondRefund[previousProposer] += currentBondAmount;
    }
}
currentBondAmount = bondAmount;
```

Alternatively, always credit the prior bond to a withdrawal ledger and let the proposer or admin select a valid recipient through a separate recovery function, rather than transferring during proposal creation.

---

---

#### M-84: Zero-fee escrow cannot satisfy Stargate token-fee minimum
**Location:** `FullSettlerV2:_bridgeFundsToSettlementChain:1015-1055`  
**Severity:** Medium | **Confidence:** 93%

**Root Cause:**
The intended behavior is for the escrowed payment to arrive at RootSettler in full, while any bridge-side token deduction is funded by a separately accounted fee amount or another explicitly provisioned buffer.

The current bridge path uses `amountLD: paymentAmount + feeAmount` and `minAmountLD: paymentAmount`. When `feeAmount` is zero, the source amount and required destination amount are identical. A token-denominated Stargate deduction therefore causes the send to revert even though the settler has sufficient payment escrow.

This leaves already-filled orders unable to progress through the normal settlement path. The counter updates are rolled back with the failed bridge call, so the funds remain on the origin settler rather than becoming available for solver claims.

**Impact:**
Cross-chain settlement of zero-fee orders can be blocked on routes where Stargate delivers less than amountLD because of a token-denominated deduction. Solvers may have already paid users while the corresponding escrow cannot be delivered to RootSettler for repayment.

**Exploit Path:**
**Preconditions:** A cross-chain order has been credited to balanceEscrowed while balanceInFees is insufficient for the bridge deduction. The configured Stargate route applies a positive token-denominated reduction between amountLD and the destination amount.

1. A user opens a cross-chain order while protocolFeeBps is zero; balanceEscrowed increases by the payment amount and balanceInFees remains zero.

2. A solver fills the order and expects repayment from RootSettler.

3. The BRIDGER_ROLE caller invokes sendFundsToSettlementChain(paymentAmount, 0) for that escrow.

4. Stargate applies a positive token-side deduction, cannot satisfy minAmountLD == paymentAmount, and reverts; RootSettler receives no funds and the escrow remains stranded on the origin path.

**Additional context:**

- The RootSettler accounting path also requires the received amount to cover the expected payment or an explicitly funded fee allowance; otherwise a bridge shortfall remains unabsorbable even when the bridge call succeeds under a revised minimum.
- Batch bridge operations are affected as well, and route-specific decimal or delivery reductions can trigger the same revert whenever the batch has no explicit loss buffer.
- Also affects: `FullSettlerV2`.

**Recommendation:**
Provision the token fee in the amount sent while preserving the payment minimum, using a quoted fee and an explicit fee reserve:
```solidity
uint256 bridgeFee = quoteTokenFee(paymentAmount);
uint256 totalAmount = paymentAmount + bridgeFee;
require(balanceEscrowed >= paymentAmount);
require(balanceInFees >= bridgeFee);
balanceEscrowed -= paymentAmount;
balanceInFees -= bridgeFee;
_send(totalAmount, paymentAmount);
```

Alternatively, if Stargate's `minAmountLD` is intended to express the net destination amount, set it to the payment amount only when the source amount includes the required token fee and reject configurations where that reserve is unavailable.

---

---

#### M-85: Sub-rao output truncation causes GammaMint fill reversion and escrow lock
**Location:** `TaoFullSettlerV2:_mintGamma`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
A solver enters through fill, which invokes _executeFill and selects the GammaMint branch. _mintGamma calls _collectNativeOutputAmount, where a positive native amount such as 500000000 wei is accepted when it equals order.outputAmount. _mintGamma then computes amountRao with `receivedNativeAmount / 1e9`, truncating the value to zero. The `amountRao != 0` check reverts, so the committed GammaMint order cannot be filled and the user's escrow remains locked until refund processing.

**Impact:**
The fill reverts for the accepted sub-rao order, so the user's escrowed input remains locked until the delayed refund path processes it. The solver cannot choose a different amount because _collectNativeOutputAmount requires the received amount to equal order.outputAmount.

**Exploit Path:**
**Preconditions:** An authorized SOLVER_ROLE caller must attempt to fill the GammaMint order.

1. The solver can provide a positive sub-rao amount such as 500000000 wei. _collectNativeOutputAmount accepts that exact amount because `receivedNativeAmount == order.outputAmount`; then `_mintGamma` computes `receivedNativeAmount / 1e9`, which integer-divides every value below 1e9 to zero. There is no wrong-magnitude external conversion, overflow wrap, or stale-value path here. The subtraction in the token-swap branch can revert if the balance decreases, but the exploitable non-reverting degeneracy is truncation in the downstream rao conversion.
Cause: uint256 amountRao = receivedNativeAmount / 1e9;
Sink: require(amountRao != 0 && amountRao <= type(uint64).max, FullSettler__InvalidAmount());
Precondition: An authorized SOLVER_ROLE caller must attempt to fill the GammaMint order.

**Additional context:**

- Sub-rao truncation can cause a fill to revert after the native output has been collected, leaving escrowed funds locked.
- Also affects: `TaoFullSettlerV2`.
- Also impacts: Gamma recipients receive gamma backed by `floor(outputAmount / 1e9) * 1e9` wei rather than the full native amount supplied for the fill. The uncredited sub-rao remainder accumulates on the settler and is not assigned to the order or recipient.

**Recommendation:**
Before:
```solidity
    function _validateSubtensorDataForOpen(
        InputOrderData memory inputOrderData
    ) internal view {
        if (inputOrderData.destinationChainId != i_subtensorChainId) return;

        bytes memory subtensorData = inputOrderData.subtensorData;
        if (subtensorData.length == 0) return;
        // Short encodings make every fill's abi.decode revert; reject so the order is not unfillable.
        require(subtensorData.length >= 160, FullSettler__InvalidCall());

        uint256 operationType;
        uint256 netuidWord;
        assembly ("memory-safe") {
            operationType := mload(add(subtensorData, 32))
            netuidWord := mload(add(subtensorData, 64))
        }

        if (operationType > 3) {
            revert FullSettler__InvalidCall();
        }
        // Fill abi.decodes `netuid` as uint32 for every op.
        require(netuidWord <= type(uint32).max, FullSettler__InvalidCall());

        if (operationType == 1 || operationType == 3) {
            bool isNativeOutput = inputOrderData.outputToken == NATIVE_TOKEN;
            bool isWrappedNativeOutput = inputOrderData.outputToken == address(i_WETH);
            require(isNativeOutput || isWrappedNativeOutput, FullSettler__InvalidCall());
            require(netuidWord <= type(uint16).max, FullSettler__InvalidCall());
        }

        // The fill pays native only. Wrapped native would open and then revert on every fill.
        if (operationType == 2) {
            require(inputOrderData.outputToken == NATIVE_TOKEN, FullSettler__InvalidCall());
        }

        if (operationType == 1 || operationType == 2) {
            bytes32 recipientColdkey;
            assembly ("memory-safe") {
                recipientColdkey := mload(add(subtensorData, 128))
            }
            require(recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());
        }

        if (operationType == 3) {
            bytes32 depositHotkey;
            bytes32 gammaRecipient;
            uint256 minGamma;
            assembly ("memory-safe") {
                depositHotkey := mload(add(subtensorData, 96))
                gammaRecipient := mload(add(subtensorData, 128))
                minGamma := mload(add(subtensorData, 160))
            }
            require(netuidWord != 0, FullSettler__InvalidCall());
            require(depositHotkey != bytes32(0), FullSettler__InvalidCall());
            require(gammaRecipient != bytes32(0), FullSettler__InvalidRecipient());
            require(minGamma != 0 && minGamma <= type(uint64).max, FullSettler__InvalidAmount());
        }
    }
```

After:
```solidity
    function _validateSubtensorDataForOpen(
        InputOrderData memory inputOrderData
    ) internal view {
        if (inputOrderData.destinationChainId != i_subtensorChainId) return;

        bytes memory subtensorData = inputOrderData.subtensorData;
        if (subtensorData.length == 0) return;
        // Short encodings make every fill's abi.decode revert; reject so the order is not unfillable.
        require(subtensorData.length >= 160, FullSettler__InvalidCall());

        uint256 operationType;
        uint256 netuidWord;
        assembly ("memory-safe") {
            operationType := mload(add(subtensorData, 32))
            netuidWord := mload(add(subtensorData, 64))
        }

        if (operationType > 3) {
            revert FullSettler__InvalidCall();
        }
        // Fill abi.decodes `netuid` as uint32 for every op.
        require(netuidWord <= type(uint32).max, FullSettler__InvalidCall());

        if (operationType == 1 || operationType == 3) {
            bool isNativeOutput = inputOrderData.outputToken == NATIVE_TOKEN;
            bool isWrappedNativeOutput = inputOrderData.outputToken == address(i_WETH);
            require(isNativeOutput || isWrappedNativeOutput, FullSettler__InvalidCall());
            require(netuidWord <= type(uint16).max, FullSettler__InvalidCall());
        }

        // The fill pays native only. Wrapped native would open and then revert on every fill.
        if (operationType == 2) {
            require(inputOrderData.outputToken == NATIVE_TOKEN, FullSettler__InvalidCall());
        }

        if (operationType == 1 || operationType == 2) {
            bytes32 recipientColdkey;
            assembly ("memory-safe") {
                recipientColdkey := mload(add(subtensorData, 128))
            }
            require(recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());
        }

        if (operationType == 3) {
            bytes32 depositHotkey;
            bytes32 gammaRecipient;
            uint256 minGamma;
            assembly ("memory-safe") {
                depositHotkey := mload(add(subtensorData, 96))
                gammaRecipient := mload(add(subtensorData, 128))
                minGamma := mload(add(subtensorData, 160))
            }
            require(inputOrderData.outputAmount >= 1e9, FullSettler__InvalidAmount());
            require(netuidWord != 0, FullSettler__InvalidCall());
            require(depositHotkey != bytes32(0), FullSettler__InvalidCall());
            require(gammaRecipient != bytes32(0), FullSettler__InvalidRecipient());
            require(minGamma != 0 && minGamma <= type(uint64).max, FullSettler__InvalidAmount());
        }
    }
```

---

---

#### M-86: Same-chain fills leave orders permanently marked Deposited
**Location:** `OftFullSettlerV2:_settleSameChain:82-94`  
**Severity:** Medium | **Confidence:** 99%

**Root Cause:**
The intended lifecycle is for a successfully settled order to transition from `Deposited` to `Claimed`, while an expired unfilled order transitions to `Refunded`. The `OrderStatus` enum contains all of these states, and `_settleSameChain` already performs the accounting and payment work required for a claim.

The implementation checks that the order is deposited and then transfers the funds, but omits the state transition:

```solidity
require(orderStatus[orderId] == OrderStatus.Deposited, FullSettler__InvalidOrderStatus());
pendingSameChainFees[order.inputToken] -= fee;
balanceSameChainFees[order.inputToken] += fee;
balanceSameChain[order.inputToken] -= order.inputAmount;
IERC20(order.inputToken).safeTransfer(payTo_, order.inputAmount);
```

As a result, a completed same-chain settlement remains permanently marked `Deposited`. The fill record blocks replay, but it does not repair the order status.

**Impact:**
Successfully settled same-chain orders remain externally observable as `Deposited`, causing on-chain consumers and off-chain indexers to misclassify completed orders and preventing the enum from representing the actual lifecycle state.

**Exploit Path:**
**Preconditions:** A valid same-chain order must be opened through `OftFullSettlerV2`, and a solver with `SOLVER_ROLE` must successfully execute its fill.

1. A user opens a same-chain wst order and the contract stores `orderStatus[orderId] = Deposited`.

2. A solver calls `fill` with valid `FillData` and the fill executes successfully.

3. `_settleSameChain` transfers the escrowed token and updates the fee and escrow balances.

4. `orderStatus(orderId)` still returns `Deposited`, while `fillRecords[orderId]` is nonzero and the order has already been paid.

**Recommendation:**
Write the terminal status during settlement:

```solidity
require(orderStatus[orderId] == OrderStatus.Deposited, FullSettler__InvalidOrderStatus());
orderStatus[orderId] = OrderStatus.Claimed;
pendingSameChainFees[order.inputToken] -= fee;
balanceSameChainFees[order.inputToken] += fee;
balanceSameChain[order.inputToken] -= order.inputAmount;
IERC20(order.inputToken).safeTransfer(payTo_, order.inputAmount);
```

The assignment should occur before the external transfer so the state follows checks-effects-interactions, while `nonReentrant` remains an additional defense.

---

---

#### M-87: Slow OFT fills have no delivery acknowledgement or recovery state
**Location:** `TaoFullSettlerV2:_sendVaultOft:284-317`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
The intended behavior is that a slow-buy fill should not be treated as fully settled until the beneficiary's cross-chain OFT delivery is guaranteed or an explicit recovery mechanism exists for failed delivery.

The implementation records completion before the asynchronous bridge leg executes. `_sendVaultOft` calls `IOFT.send` with empty extra options and returns after the source-side send succeeds, while the destination execution happens later and independently. Since `fillRecords` is already populated, a delivery failure cannot be retried by calling `fill` again.

This creates a temporal accounting mismatch: solver-side settlement can regard the order as filled even though the user has not received the promised asset. LayerZero retryability may eventually resolve some failures, but the contract has no acknowledgement, timeout, or recovery state of its own.

**Impact:**
A slow-buy order can become irrevocably marked as filled and eligible for solver settlement while the intended beneficiary has not received the OFT. Recovery depends on LayerZero retry/manual execution or external administrative intervention.

**Exploit Path:**
**Preconditions:** A slow-buy order must use cross-chain OFT delivery, and the destination execution must be delayed or fail without a separately guaranteed receive-gas configuration.

1. Open a slow-buy order with `deliveryBeneficiary != bytes32(0)` and a valid `deliveryEid`.

2. The solver calls `fill`; `fillRecords[orderId]` is written before `_sendVaultOft` queues the OFT message.

3. The destination delivery is not executed or reverts because the configured receive execution does not have sufficient gas.

4. The user remains unpaid while the order is permanently recorded as filled and solver repayment can be included in settlement.

**Recommendation:**
Ensure the send includes enforceable destination execution options or that the OFT enforces them:

```solidity
require(receiveGasLimit != 0, FullSettlerV2__InvalidConfig());
sendParam.extraOptions = LZComposeOptions.buildComposeOptions(receiveGasLimit);
```

For stronger accounting, add a pending-delivery state and only mark the order claimable for solver repayment after an authenticated destination acknowledgement:

```solidity
orderStatus[orderId] = OrderStatus.PendingDelivery;
// Destination acknowledgement transitions it to Filled.
```

---

---

#### M-88: Permissionless gamma deposit-slot exhaustion can invalidate pending fills
**Location:** `GammaMintLib:mintTaoAndTransfer:22-34`  
**Severity:** Medium | **Confidence:** 90%

**Root Cause:**
The intended behavior is for a GammaMint fill to mint gamma and deliver exactly the credited amount into the recipient's selected deposit. The recipient-side deposit must be valid and have sufficient runtime capacity when the transfer executes.

The actual implementation only verifies ownership and the current balance of the selected deposit in `_preflight`. If the deposit is absent, it does not verify or reserve the recipient's remaining deposit capacity. `_transferAndMeasure` later invokes `transferGamma`, which may need to create that deposit under the runtime's 32-deposit limit.

Because unrelated callers can change the recipient coldkey's deposit count after preflight, a permissionless actor can cause the final transfer to fail. The operation reverts atomically, but the intended fill is denied and may become impossible before its deadline.

**Impact:**
A permissionless actor can make a pending GammaMint fill revert by consuming the recipient coldkey's remaining deposit capacity. The order may remain unfillable until deposits are removed and can ultimately require refund after the fill deadline.

**Exploit Path:**
**Preconditions:** A pending GammaMint order exposes a recipient coldkey whose deposit count is below the runtime limit. The attacker can obtain at least the runtime minimum gamma amount and create deposits for that coldkey before the fill executes.

1. A GammaMint order is opened with a recipientColdkey that currently has 31 deposits, and the solver prepares a fill targeting a previously unused depositHotkey.

2. The attacker creates one or more eligible gamma deposits for the same recipientColdkey, bringing its deposit count to the runtime maximum of 32.

3. The solver calls the GammaMint fill; `_preflight` still accepts the unused destination deposit, then the mint succeeds and `_transferAndMeasure` calls `transferGamma`.

4. The runtime rejects creation of the 33rd deposit, the transaction reverts, and the order remains unfilled until capacity is freed or the deadline expires.

**Additional context:**

- The transfer path performs the runtime call before checking whether the destination deposit exists and is recipient-owned, so a failed deposit creation reverts the delivery before the post-transfer validation can execute.
- Also affects: `GammaMintLib:_transferAndMeasure`.

**Recommendation:**
Require the destination deposit to exist and be owned by the recipient before accepting or filling the order. This removes the capacity-opening race:

```solidity
(bool exists, bytes32 owner, uint64 bal,,,) =
    gamma.getGammaDeposit(netuid, depositHotkey);
if (!exists || owner != recipientColdkey) {
    revert GammaMintLib__InvalidDeposit();
}
beforeBal = bal;
```

Alternatively, reserve capacity using a protocol-controlled deposit created during order opening, then transfer only within that existing deposit during the fill. The reservation must be represented in protocol state rather than inferred from a later runtime read.

---

---

#### M-89: OFT peer removal can make already-open delivery orders unfillable
**Location:** `TaoFullSettlerV2:_sendVaultOft:256-266`  
**Severity:** Medium | **Confidence:** 96%

**Root Cause:**
A delivery order should remain fillable under the configuration that was valid when the user opened it, or the protocol should prevent configuration changes from invalidating pending orders.

The opening path commits deliveryBeneficiary and deliveryEid but does not snapshot the vault peer. The fill path instead reads the current peer and rejects a zero value:

```solidity
require(IOAppCore(vault).peers(order.deliveryEid) != bytes32(0), FullSettler__InvalidCall());
```

Removing the peer during a routine migration therefore makes an already-open order revert even though the vault and endpoint were valid when the order was created. This can delay or prevent delivery until refund is available.

**Impact:**
Pending delivery orders can miss their fill window when the configured OFT peer is removed or temporarily unset after opening. The order remains refundable only after its deadline, causing temporary loss of functionality and delayed settlement.

**Exploit Path:**
**Preconditions:** A delivery order must be open, and the configured OFT peer for its deliveryEid must be removed or unset before the fill transaction.

1. A user opens a delivery order for vault V and deliveryEid E while V.peers(E) is nonzero.

2. Governance or the OFT administrator temporarily removes V.peers(E) during a peer migration.

3. A solver calls TaoFullSettlerV2.fill for the still-valid order.

4. _sendVaultOft observes bytes32(0), reverts, and leaves the order unfilled until peer restoration or refund eligibility.

**Recommendation:**
Snapshot the required peer at order creation and include it in the signed/order data, then validate that the current configuration is compatible:

```solidity
bytes32 peer = IOAppCore(vault).peers(input.deliveryEid);
require(peer != bytes32(0), FullSettler__InvalidCall());
// Include peer in canonical OrderData/orderId.
```

Alternatively, make peer migrations operationally safe by preventing peer removal while delivery orders for that EID are outstanding, or pause new orders and wait through the maximum fill window before changing the peer.

---

---

#### L-01: Gamma TAO conversion retains unrefunded sub-rao input dust
**Location:** `TaoAlphaSwapV2:_mintGammaWithTao:~1000-1015`  
**Severity:** Low | **Confidence:** 91%

**Root Cause:**
The intended behavior is for the full native input, after the stated swap fee, to be represented by the gamma mint or returned to the payer. Since Subtensor gamma minting uses whole rao units, any sub-rao remainder must be handled explicitly.

Actual behavior floors the amount and leaves the remainder on the swap contract. `_mintGammaWithTao` uses `taoWei / 1e9`, while GammaMintLib debits only the corresponding whole-rao amount. No refund or accounting update consumes `taoWei % 1e9`.

The result is a small but real ownership/accounting mismatch: the user supplied the native amount through the swap path, but the protocol retains the fractional remainder without identifying it as a fee or delivering equivalent output. Repeated swaps can accumulate this dust.

**Impact:**
Each affected gamma swap can retain up to 999,999,999 wei of the user's post-fee native input. The loss is below one rao per swap but can accumulate across repeated operations and is not represented in fee or user accounting.

**Exploit Path:**
**Preconditions:** A native-input Erc20ForGamma swap has a post-fee amount that is not an exact multiple of 1e9 wei.

1. The user supplies a native gamma swap whose post-fee amount is 1,000,000,000,500 wei.

2. _mintGammaWithTao converts this to 1 rao and invokes the gamma mint for exactly 1,000,000,000 wei.

3. The mint succeeds and the user receives gamma corresponding to 1 rao, while 500 wei remains in TaoAlphaSwapV2.

4. No route logic refunds or credits the 500 wei, so it remains available only to the protocol's native balance withdrawal path.

**Recommendation:**
Reject non-whole-rao amounts before minting:

```solidity
require(taoWei % 1e9 == 0, TaoAlphaSwapV2__InvalidAmount());
uint256 amountRao = taoWei / 1e9;
```

Alternatively, mint the floored amount and refund the remainder to the payer:

```solidity
uint256 amountRao = taoWei / 1e9;
uint256 dust = taoWei % 1e9;
if (dust != 0) payable(_payer()).transfer(dust);
```

---

---

#### L-02: Per-order protocol-fee rounding allows fee avoidance by fragmentation
**Location:** `FullSettlerV2:_collectInputTokens:~465-481`  
**Severity:** Low | **Confidence:** 98%

**Root Cause:**
The intended behavior is for the configured protocol fee to be collected consistently from input amounts deposited into each order, without allowing routine fragmentation to avoid the fee rate across an aggregate trade.

The implementation rounds each order independently and discards the fractional remainder:

```solidity
if (protocolFeeBps != 0) {
    earnedProtocolFee = (orderData.inputAmount * protocolFeeBps) / 10_000;
    orderData.inputAmount -= earnedProtocolFee;
}
```

Consequently, several orders can each produce a zero fee even when their combined input would produce a positive fee. The transfers and escrow accounting still succeed, so the state transition is reachable through normal order-opening calls.

**Impact:**
Users can fragment deposits into multiple orders and reduce the aggregate protocol fee collected.

**Exploit Path:**
**Preconditions:** The user must be able to open multiple valid orders and `protocolFeeBps` must be nonzero. Each order's input amount must be below the smallest amount that rounds to one fee unit.

1. Set `protocolFeeBps` to 100 and choose an aggregate deposit of 1,000 base units.

2. Split it into ten orders of 100 base units, for which each fee is `floor(100 * 100 / 10_000) = 1` in this particular example; choose smaller pieces, such as 99-unit orders, to make each fee zero.

3. Open all pieces; each call transfers the input and credits no fee when its individual amount is below the threshold.

4. The aggregate fee is lower than the fee that would be charged on a single order of the same total amount.

**Additional context:**

- Splitting a larger deposit into multiple sub-granularity orders systematically avoids fees that would apply to the aggregate amount.
- The issue is framed as per-order fee truncation with a remainder-accumulator alternative.
- The defect is specifically presented as dust-sized orders bypassing the configured fee.
- Also affects: `FullSettlerV2:_collectInputTokens`.
- Also impacts: Users can process otherwise valid micro-orders without contributing the configured origin fee. The avoided amount is less than one token base unit per order, so the practical impact is limited to fee leakage and is low severity.

**Recommendation:**
Option 1: Accumulate fractional fee remainders in protocol state and carry them into subsequent fee calculations.

```solidity
uint256 scaled = orderData.inputAmount * protocolFeeBps + feeRemainder;
earnedProtocolFee = scaled / 10_000;
feeRemainder = scaled % 10_000;
```

Option 2: Enforce a minimum input amount that produces at least one fee unit whenever `protocolFeeBps` is nonzero.

```solidity
require(
    protocolFeeBps == 0 || inputAmount * protocolFeeBps >= 10_000,
    FullSettler__InvalidAmount()
);
```

---

---

#### L-03: Exact-output fills are incompatible with tokens that reject zero approvals
**Location:** `FullSettlerV2:_swapTokens:~790-~830`  
**Severity:** Low | **Confidence:** 94%

**Root Cause:**
The intended behavior is for `_swapTokens` to perform an exact-output swap using at most the solver-provided maximum input, return any unused input to the configured refund address, and leave no unnecessary router allowance behind.

The actual cleanup path unconditionally attempts to set the router allowance to zero whenever the swap uses less than the maximum. `forceApprove` does not guarantee compatibility with tokens that reject zero approvals: its fallback also calls `approve(router, 0)`.

Consequently, a valid exact-output swap can be rolled back after the router succeeds, solely because the input token rejects the allowance cleanup. This prevents that token and route from completing fills until a different route or token is used.

**Impact:**
Exact-output fills using a token that rejects zero approvals fail whenever the router consumes less than the approved maximum. This causes route-specific fill disruption and delay, but does not directly steal funds because the transaction reverts atomically.

**Exploit Path:**
**Preconditions:** The fill uses an ERC-20 token whose `approve(router, 0)` reverts, and the exact-output router call consumes less than `swapData.inputAmount`.

1. A solver calls `fill` with `swapData.inputToken = tokenX`, `inputAmount = 1,000`, and an exact-output request requiring only 900 tokenX.

2. `tokenX` is transferred to the settler, approved for the router, and the router consumes 900 tokenX to deliver the required output.

3. Because `amountIn != swapData.inputAmount`, `_swapTokens` calls `forceApprove(router, 0)`.

4. `tokenX` rejects the zero approval, causing the entire fill transaction to revert and leaving the order unfilled.

**Recommendation:**
One simple fix is to avoid clearing the allowance when the allowance is intentionally bounded by the solver-supplied maximum. The solver controls the transferred amount and the approval is not larger than that amount:

```solidity
if (amountIn < swapData.inputAmount) {
    IERC20(swapData.inputToken).safeTransfer(
        swapData.refundAddress,
        swapData.inputAmount - amountIn
    );
}
```

Alternatively, explicitly restrict supported input tokens to tokens whose approval semantics are compatible with zeroing and reject unsupported tokens before transferring them.

---

---

#### L-04: Delivery beneficiaries are not validated as canonical EVM addresses
**Location:** `TaoFullSettlerV2:_sendVaultOft:252-282`  
**Severity:** Low | **Confidence:** 93%

**Root Cause:**
An EVM delivery beneficiary encoded as bytes32 should be canonical: only the low 20 bytes should be populated. This ensures that the address represented in the order is the same address used by the destination OFT.

The current validation checks only that a beneficiary and delivery endpoint are either both set or both unset. TaoFullSettlerV2 then forwards the raw bytes32 value as SendParam.to. The OFT's EVM decoding retains only the low 160 bits, silently changing any beneficiary with nonzero high bits.

The fill is recorded successfully at the source, so the malformed delivery cannot be retried or refunded as an unfilled order. Because the malformed value is supplied by the user rather than forged by an attacker, the practical severity is low.

**Impact:**
A malformed beneficiary can cause the delivered wst token to arrive at the truncated low-160-bit address rather than the intended address. This is primarily a user-input failure and is appropriately low severity, but the source order is still marked filled and cannot use the ordinary refund path.

**Exploit Path:**
**Preconditions:** The delivery path must use TaoFullSettlerV2._sendVaultOft and a configured OFT peer for the selected delivery EID. The order must contain a non-canonical nonzero deliveryBeneficiary.

1. A user opens a delivery order with deliveryBeneficiary = 0x1234...<20-byte-address> and a nonzero deliveryEid, where the high 96 bits are nonzero.

2. _validateDelivery accepts the value because it is nonzero and paired with an endpoint.

3. A solver fills the order; _sendVaultOft passes the full bytes32 beneficiary to IOFT.send and fillRecords is set.

4. The destination OFT converts the value to its low 160 bits and credits that address, which may be unrelated to the user's intended recipient.

**Additional context:**

- Also affects: `FullSettlerV2:_validateOpenOrder`.

**Recommendation:**
Require canonical EVM padding when validating the beneficiary.

```solidity
function _validateDelivery(bytes32 beneficiary, uint32 eid) internal pure {
    require((beneficiary == bytes32(0)) == (eid == 0),
        FullSettlerV2__InvalidDelivery());
    if (beneficiary != bytes32(0)) {
        require(beneficiary == bytes32(uint256(uint160(uint256(beneficiary)))),
            FullSettlerV2__InvalidDelivery());
    }
}
```

Alternatively, normalize the value to its low 160 bits only after explicitly accepting that representation and validating that this is the intended recipient model.

---

---

#### L-05: AlphaStake orders below one rao are accepted but unfillable
**Location:** `TaoFullSettlerV2:_executeFill:143-160`  
**Severity:** Low | **Confidence:** 98%

**Root Cause:**
The intended behavior is for a valid AlphaStake order to be fillable when a solver supplies the exact native output amount specified by the order.

The actual open-time validation permits any nonzero output amount. During filling, the exact amount is converted to Subtensor rao with integer division by 1e9:

```solidity
uint256 stakeRao = receivedNativeWei / 1e9;
require(stakeRao > 0, SubtensorStakingLib__InvalidAmount());
```

Thus, positive output amounts below 1e9 wei pass opening but always produce zero rao and revert. The escrow is not permanently lost, but the order is unusable until it expires and is refunded.

**Impact:**
Small AlphaStake orders can be accepted and escrowed even though they cannot produce one rao of Subtensor stake. The escrow remains unavailable until the fill deadline and refund.

**Exploit Path:**
**Preconditions:** An AlphaStake order is opened with 0 < outputAmount < 1e9 wei and otherwise valid Subtensor metadata.

1. Open an AlphaStake order with outputAmount = 500,000,000 wei and valid delegator, netuid, recipient, and minimum-alpha fields.

2. Open validation accepts the order because outputAmount is not checked and the order is nonzero elsewhere.

3. A solver provides exactly 500,000,000 wei during fill; _collectNativeOutputAmount confirms the exact amount.

4. addStakeOnBehalf computes zero rao and reverts, leaving the escrow deposited until refund.

**Recommendation:**
Add an operation-specific minimum in _validateSubtensorDataForOpen or _validateOpenOrder:

```solidity
if (operationType == 1) {
    require(inputOrderData.outputAmount >= 1e9, FullSettler__InvalidAmount());
}
```

Alternatively, enforce the invariant immediately before the fill-side staking call, although open-time rejection is preferable because it prevents creating unfillable escrowed orders.

---

---

#### L-06: Destination exact-output swap trusts an untrusted output token balance oracle
**Location:** `FullSettlerV2:_swapTokens:760-792`  
**Severity:** Low | **Confidence:** 82%

**Root Cause:**
The intended behavior is to deliver exactly order.outputAmount of the destination token to the recipient before accepting the fill. Verification should rely on an asset whose accounting semantics are trusted and whose transfer behavior has been validated.

The implementation instead uses two external balanceOf calls as the delivery oracle:

```solidity
uint256 before = IERC20(order.outputToken).balanceOf(recipientAddress);
amountIn = router.exactOutputSingle(params);
uint256 received = IERC20(order.outputToken).balanceOf(recipientAddress) - before;
require(received == order.outputAmount);
```

Because order.outputToken is not allowlisted, a malicious token can fabricate the post-call balance and satisfy the check without crediting the recipient. This is exploitable only when users accept such a token, which limits the severity.

**Impact:**
For an order using a malicious output token, a fill can be marked successful even though the recipient receives no genuine output. The user may lose the escrowed input value or accept an unusable token, while a solver can proceed as though delivery occurred.

**Exploit Path:**
**Preconditions:** The order must use a malicious or non-compliant output token and the configured router must complete an exact-output route involving it. The affected user must have selected or accepted that output token.

1. A user opens an order specifying an attacker-controlled ERC-20 as outputToken and a victim recipient.

2. A solver invokes fill with exact-output swap data for that token.

3. The token returns a normal baseline balance before the router call and a fabricated balance increased by outputAmount afterward, without transferring real tokens.

4. receivedToken equals outputAmount, so the fill succeeds and is recorded although the recipient has no genuine output asset.

**Additional context:**

- A fabricated balance delta can make the fill appear successful and release escrowed input even though the recipient received no genuine output tokens.
- Also affects: `FullSettlerV2:fill`.
- Also impacts: Once the fabricated balance delta satisfies the unchecked delivery oracle, fill succeeds and the order is recorded as filled. For same-chain orders, the settler then transfers the escrowed order.inputAmount to fillData.payTo through _settleSameChain, while the recipient may receive no genuine transf

**Recommendation:**
Use a trusted token allowlist before accepting an order or fill.

```solidity
require(allowedOutputToken[order.outputToken], FullSettler__InvalidOutputToken());
```

For arbitrary-token support, replace the generic balance-delta oracle with token-specific integration rules and reject tokens whose transfer and balance semantics cannot be trusted.

---

---

#### L-07: Exact-output fills can revert when leftover input is sent to the zero address
**Location:** `FullSettlerV2:_swapTokens:504-548`  
**Severity:** Low | **Confidence:** 96%

**Root Cause:**
The intended behavior is for an exact-output fill to return any unused input tokens to the solver-designated refund address after the router consumes only the amount needed for the output.

The actual implementation permits refundAddress to be address(0). Whenever the router consumes less than the supplied maximum, the contract transfers the surplus to that address. Standard ERC-20 implementations such as USDC reject transfers to address(0), so the surplus transfer reverts and consequently reverts the complete fill.

This does not create direct value theft because the transaction is atomic and the solver can retry with a valid refund address. It is nevertheless a reachable input-validation defect that can disrupt fills.

**Impact:**
A solver using a zero refund address cannot complete an exact-output fill whenever the router leaves any input surplus. The fill reverts atomically, causing temporary settlement disruption and potentially delaying the order until another solver submits valid filler data.

**Exploit Path:**
**Preconditions:** A solver supplies SwapData with refundAddress = address(0), and the exact-output router consumes less than swapData.inputAmount for a token that rejects transfers to address(0).

1. Solver encodes SwapData with inputAmount = 1,000 USDC, inputToken = USDC, and refundAddress = address(0).

2. fill invokes _swapTokens and the router consumes 950 USDC to produce the requested output.

3. The contract calculates a 50 USDC surplus and calls safeTransfer(address(0), 50 USDC).

4. USDC reverts on the zero-address transfer, so the fill fails and all state changes roll back.

**Recommendation:**
Reject the zero address as early as possible.

```solidity
require(
    swapData.refundAddress != address(0),
    FullSettlerV2__InvalidSwapData()
);
```

If zero is intended as a default, route the surplus to the solver instead.

```solidity
address refundTo = swapData.refundAddress == address(0)
    ? solver
    : swapData.refundAddress;
IERC20(swapData.inputToken).safeTransfer(refundTo, surplus);
```

---

---

#### L-08: Large minimum output can overflow gross-up fee calculation
**Location:** `src/contracts/TaoAlphaSwapV2.sol:1400-1402`  
**Severity:** Low | **Confidence:** 94%

**Root Cause:**
The intended behavior is to calculate the smallest gross amount that, after the configured fee, satisfies a user's net minimum output.

The implementation performs the scale multiplication in a checked uint256 expression:

```solidity
return (minNet * 10_000 + (10_000 - feeBps - 1))
    / (10_000 - feeBps);
```

For very large but type-valid minNet values, the intermediate multiplication or addition overflows and reverts before the swap is attempted. This is a limited input-range defect: it blocks the caller's swap but does not transfer value to another party or corrupt persistent state.

**Impact:**
Certain extremely large minAmountOut values cause swaps using the gross-up calculation to revert before the router call. The caller's own transaction fails and no funds are lost.

**Exploit Path:**
**Preconditions:** The route must call _minGrossForNet with minNet large enough that the multiplication or subsequent addition exceeds uint256.max.

1. A caller supplies an extremely large minAmountOut to a fee-bearing swap route.

2. The route invokes _minGrossForNet to derive the required gross router output.

3. `minNet * 10_000` exceeds uint256.max and checked arithmetic reverts.

4. The entire swap transaction fails atomically, with no funds lost and no router call performed.

**Recommendation:**
Use full-precision multiplication and division with rounding up:

```solidity
return Math.mulDiv(
    minNet,
    10_000,
    10_000 - feeBps,
    Math.Rounding.Ceil
);
```

If the rounded result cannot fit in uint256, explicitly revert with a dedicated range error rather than relying on an intermediate overflow.

---

---

#### L-09: Substrate native payouts can round below the wei minimum
**Location:** `TaoAlphaSwapV2:_deliverNative:1137-1149`  
**Severity:** Low | **Confidence:** 95%

**Root Cause:**
The intended behavior is for the minimum-output check to apply to the amount actually credited to the selected recipient. For an EVM recipient, wei is the natural unit; for a Substrate coldkey, the recipient balance is denominated in whole rao.

The implementation checks the unnormalized wei amount and forwards it directly:

```solidity
(amountOut, fee) = _takeFee(gross);
require(amountOut >= minNet, TaoAlphaSwapV2__SwapAmountTooLow());
if (recipientColdkey == bytes32(0)) {
    // EVM payout
} else {
    SubtensorStakingLib.transferTaoToSubstrate(recipientColdkey, amountOut);
}
```

The Subtensor conversion truncates wei to rao. Thus a passing EVM-side check can result in a coldkey balance increase below minNet when measured in the same underlying value units.

**Impact:**
Native payouts to a specified Substrate coldkey can deliver up to 1 rao less than the amount accepted by the EVM-side minimum check, or fail if the external precompile rejects the nonrepresentable amount. The discrepancy is bounded and merits Low severity.

**Exploit Path:**
**Preconditions:** A native-output swap specifies a nonzero recipientColdkey and produces a post-fee amount that is not divisible by 1e9 wei.

1. A user executes a native-output route with a nonzero recipientColdkey.

2. The route obtains a post-fee amount such as `N * 1e9 + r` wei, where `0 < r < 1e9`, and the amount satisfies minNet.

3. _deliverNative forwards the full value to transferTaoToSubstrate without checking divisibility.

4. The Subtensor conversion credits only N rao, so the recipient receives `r` wei-equivalent less than the amount accepted by the minimum check.

**Recommendation:**
Round down before checking and transferring:

```solidity
uint256 normalized = (amountOut / 1e9) * 1e9;
require(normalized >= minNet, TaoAlphaSwapV2__SwapAmountTooLow());
SubtensorStakingLib.transferTaoToSubstrate(recipientColdkey, normalized);
amountOut = normalized;
```

Alternatively, require `amountOut % 1e9 == 0` for Substrate recipients and revert on fractional-rao outputs.

---

---

#### L-10: Incorrect vault address in WstAlphaForWstTao Swapped events
**Location:** `TaoAlphaSwapV2:_eventVault:847-860`  
**Severity:** Low | **Confidence:** 99%

**Root Cause:**
The Swapped event is intended to identify the vault associated with its emitted subnet. For routes involving wstAlpha, consumers rely on the indexed vault and netuid forming a consistent pair.

For WstAlphaForWstTao, the source is s.vault, a wstAlpha vault with subnet s.netuid, while s.vaultOut is wstTAO. The current event helper returns s.vaultOut for this kind, but _eventNetuid returns s.netuid, producing an event that identifies wstTAO as the vault for a wstAlpha subnet.

This does not affect swap execution or token balances, but it causes deterministic errors for event-driven accounting, volume tracking, and filtering.

**Impact:**
Indexers filtering Swapped events by the wstAlpha vault can miss these swaps, while consumers querying the indexed wstTao address receive a nonzero wstAlpha subnet identifier.

**Exploit Path:**
**Preconditions:** A valid WstAlphaForWstTao swap using a current wstAlpha vault and the configured wstTAO vault.

1. A user calls swap() with kind WstAlphaForWstTao, s.vault equal to the subnet-1 wstAlpha vault, and s.vaultOut equal to wstTAO.

2. The route redeems the wstAlpha and deposits the resulting TAO into wstTAO successfully.

3. _emitSwapped calls _eventVault and _eventNetuid.

4. The event contains indexed vault = wstTAO and netuid = 1, so consumers looking for the subnet-1 wstAlpha vault do not associate the event correctly.

**Recommendation:**
Return the source vault for this route:

```solidity
if (k == SwapKind.WstTaoForWstAlpha || k == SwapKind.WstAlphaForWstAlpha
    || k == SwapKind.AlphaForWstAlphaOther) {
    return s.vaultOut;
}
if (k == SwapKind.WstAlphaForWstTao) {
    return s.vault;
}
return s.vault;
```

Alternatively, centralize the event-vault mapping and test that every nonzero emitted netuid maps to the indexed wstAlpha vault.

---

---

#### L-11: Swap ERC-20 payout lacks a balance-delta delivery check
**Location:** `TaoAlphaSwapV2:_deliverErc20:1000-1007`  
**Severity:** Low | **Confidence:** 91%

**Root Cause:**
The intended behavior of _deliverErc20 is to transfer the computed net output to the payer and return only after the payer has received that amount.

The implementation checks the arithmetic minimum but treats a successful SafeERC20 call as proof of delivery:

```solidity
(amountOut, fee) = _takeFee(gross);
require(amountOut >= minNet, TaoAlphaSwapV2__SwapAmountTooLow());
IERC20(token).safeTransfer(_payer(), amountOut);
```

A token may return true without modifying balances, which SafeERC20 accepts. The swap then returns successfully and emits its success event despite no output reaching the payer. This is a real token-compatibility weakness with limited impact because the token must already be selected by the user or signer.

**Impact:**
A swap involving a dishonest or upgradeable output token can report successful delivery while the payer receives no tokens. The impact is confined to the selected token and is low severity.

**Exploit Path:**
**Preconditions:** The swap instruction selects an output token whose transfer returns true without crediting the recipient, and the route otherwise reaches _deliverErc20 with sufficient gross output. No privileged role is required to trigger the swap.

1. A user submits a route whose tokenOut is a token that falsely returns true from transfer without crediting recipients.

2. The route produces a gross amount and _deliverErc20 computes an amountOut satisfying minAmountOut.

3. The token's transfer returns true while the payer's balance remains unchanged.

4. swap returns successfully and emits Swapped with amountOut, although no output was delivered.

**Recommendation:**
Require a recipient balance increase after the transfer:

```solidity
uint256 beforeBal = IERC20(token).balanceOf(_payer());
IERC20(token).safeTransfer(_payer(), amountOut);
uint256 received = IERC20(token).balanceOf(_payer()) - beforeBal;
require(received >= amountOut, TaoAlphaSwapV2__TransferFailed());
```

Alternatively, restrict output tokens to vetted contracts with known transfer semantics.

---

---

#### L-12: Gasless nonce can be permanently blocked by an identical on-chain order
**Location:** `FullSettlerV2:openFor:172-192`  
**Severity:** Low | **Confidence:** 94%

**Root Cause:**
The intended behavior is for on-chain and gasless orders to have independent replay domains while still producing unique order identifiers. A successful `openFor` should consume the user's signed nonce only after the order has passed all identifier checks.

Instead, `open()` uses a global counter while `openFor()` uses the user's sequential nonce, and `_orderId` does not include the order origin. Matching values can therefore produce the same identifier. The existing order-status check then rejects the gasless order after its nonce check has passed.

Because the reverting call restores `userNonce`, and no cancellation or invalidation entry point exists, the conflicting nonce remains permanently current. All later signed gasless orders are rejected until the contract is upgraded or storage is manually repaired.

**Impact:**
A user can permanently lose access to subsequent `openFor` orders on that settler for the affected nonce. The issue requires the user to create conflicting order data and is therefore a limited, user-triggered denial of service rather than a protocol-wide fund-theft issue.

**Exploit Path:**
**Preconditions:** The user must submit an on-chain order whose canonical fields and assigned global nonce exactly collide with the user's current gasless nonce. The conflicting on-chain order must remain stored with a non-`None` status.

1. With `userNonce[user] = 5` and `orderNonce = 4`, the user submits an on-chain order whose canonical data will use nonce `5`.

2. `open()` increments `orderNonce`, stores `orderStatus[orderId] = Deposited`, and leaves `userNonce[user]` unchanged at `5`.

3. A relayer submits an identical gasless order with signed nonce `5`; `_decodeGasless` accepts the nonce, but `openFor()` finds the existing non-`None` order status and reverts.

4. The rollback preserves `userNonce[user] = 5`; future gasless orders with higher nonces cannot pass validation, permanently blocking that user's gasless flow.

**Additional context:**

- A collision can permanently block the current gasless nonce because the failed openFor call rolls back nonce consumption and there is no cancellation or invalidation path.
- A reverted collision restores userNonce, so the conflicting gasless nonce can remain permanently current.
- The issue can also be fixed by assigning a single global identifier nonce while retaining a separate replay nonce.
- Also affects: `FullSettlerV2:open`.
- Also impacts: A valid signed gasless order can become unopenable because an otherwise separate onchain order already occupies its deterministic order ID. The user must obtain and sign a new gasless order, and a near-deadline order may expire.

**Recommendation:**
Add an order-kind discriminator to the identifier:

```solidity
function _orderId(OrderData memory order, bytes1 kind) internal pure returns (bytes32) {
    return keccak256(abi.encode(kind, order));
}
```

Alternatively, maintain separate identifier namespaces by including the source nonce domain or a dedicated `isGasless` field in `OrderData` before hashing.

---

---

#### L-13: Direct fill accepts a successful ERC-20 call without verifying delivery
**Location:** `FullSettlerV2:_executeFill:695-730`  
**Severity:** Low | **Confidence:** 91%

**Root Cause:**
The intended behavior of a successful fill is that the solver supplies exactly order.outputAmount of the output token and the recipient receives it before the order is finalized.

The direct ERC-20 path only checks the result accepted by SafeERC20:

```solidity
IERC20(order.outputToken).safeTransferFrom(
    solver,
    recipientAddress,
    order.outputAmount
);
```

A token can return true while performing no balance mutation, and SafeERC20 has no way to distinguish that behavior from a genuine transfer. Because fillRecords is set before this call and no balance-delta check follows, the order is treated as filled despite absent delivery. This is a real but token-dependent low-severity issue.

**Impact:**
An order using a token that falsely reports successful transfers can be marked filled while the recipient receives nothing. The issue is limited to dishonest or later-upgraded output tokens and is therefore low severity.

**Exploit Path:**
**Preconditions:** The order's committed outputToken has transferFrom behavior that returns true without transferring, and a SOLVER_ROLE caller executes the fill. The token behavior is an external condition, not a permissionless alteration of an existing order.

1. A user opens an order with a dishonest output token and a valid recipient and amount.

2. A SOLVER_ROLE account calls fill with the canonical order data and empty swapData.

3. fillRecords[orderId] is set, then the token's transferFrom returns true without changing either balance.

4. The transaction succeeds and the order is permanently treated as filled even though the recipient received no output.

**Additional context:**

- A successful false-returning transfer can also eliminate the user's ordinary refund path because fillRecords is set before the missing delivery is detected.
- The false-success condition can occur in same-chain settlement and leave the fill recorded despite absent recipient delivery.

**Recommendation:**
Verify the recipient's balance delta for direct token payouts:

```solidity
uint256 beforeBal = IERC20(order.outputToken).balanceOf(recipientAddress);
IERC20(order.outputToken).safeTransferFrom(solver, recipientAddress, order.outputAmount);
uint256 afterBal = IERC20(order.outputToken).balanceOf(recipientAddress);
require(afterBal - beforeBal >= order.outputAmount, FullSettler__TransferFailed());
```

If arbitrary or unusual token semantics are not intended, enforce an allowlist of supported output tokens instead.

---

---

#### L-14: GammaMint orders can be opened below the runtime mint floor
**Location:** `FullSettlerV2:_validateSubtensorDataForOpen:689-730`  
**Severity:** Low | **Confidence:** 93%

**Root Cause:**
The intended behavior is for an order accepted by the origin settler to be fillable with the exact output amount committed in the order, subject to the documented external protocol constraints.

The actual validator checks only that GammaMint's minGamma is nonzero and fits in uint64. It does not ensure that outputAmount, after conversion to rao and runtime pricing, can produce at least the gamma precompile's minimum credit. The fill path later calls the precompile with that amount and can revert deterministically.

This creates an accepted but unfillable order. The escrow is not permanently stolen, but it is locked until the fill deadline and subsequent refund operation.

**Impact:**
A user can escrow funds in an order that no solver can fill because the requested native output cannot satisfy the gamma precompile's minimum mint requirement. Funds remain unavailable until the fill deadline and refund path.

**Exploit Path:**
**Preconditions:** A GammaMint order is opened with a positive outputAmount whose resulting gamma credit is below the runtime's 0.1-gamma minimum.

1. Open a GammaMint order with valid metadata, a positive outputAmount, and a minGamma value that is nonzero but below the runtime's minimum mintable credit.

2. Origin validation accepts the order and escrows the input asset because it does not simulate or enforce the gamma floor.

3. A solver attempts to fill and provides exactly order.outputAmount in native value.

4. GammaMintLib calls the gamma precompile, which rejects the sub-floor mint; the order remains deposited until refund.

**Recommendation:**
Reject GammaMint orders below a protocol-defined native minimum that conservatively guarantees the runtime floor:

```solidity
if (operationType == 3) {
    require(minGamma >= MIN_GAMMA, FullSettler__InvalidAmount());
    require(inputOrderData.outputAmount >= MIN_NATIVE_FOR_GAMMA, FullSettler__InvalidAmount());
}
```

Preferably, derive the required minimum with a trusted gamma simulation at execution time and reject at open whenever the simulated gamma output is below minGamma or the runtime minimum.

---

---

#### L-15: OFT delivery orders accept EIDs for which the output vault has no peer
**Location:** `FullSettlerV2:_validateOpenOrder:560-575`  
**Severity:** Low | **Confidence:** 94%

**Root Cause:**
The intended behavior is for an order carrying a cross-chain OFT delivery to be accepted only when the selected delivery endpoint is configured and fillable. This allows users and solvers to discover invalid routing parameters before funds are escrowed.

The open-time validation checks the destination chain and payload shape but does not inspect the output vault's peer configuration. The fill path later applies the missing check in `_sendVaultOft`, where an unset peer causes a revert. As a result, an order can be accepted successfully even though every fill attempt using its committed `deliveryEid` is guaranteed to fail.

The resulting order remains in `Deposited` because the failed fill rolls back the earlier `fillRecords` write. Funds are recoverable only after the deadline through the role-gated refund flow, so invalid user input creates a temporary escrow lock and unnecessary operational work.

**Impact:**
A delivery order with an unsupported or unconfigured `deliveryEid` can be accepted and escrow funds even though every fill attempt will revert. The funds remain unavailable until the fill deadline and a privileged refunder processes the order.

**Exploit Path:**
**Preconditions:** A user opens a delivery order using a `deliveryEid` whose selected wst vault has no configured LayerZero peer; no attacker or privileged role is required.

1. The user calls `open` with `deliveryBeneficiary != 0`, `destinationChainId == i_subtensorChainId`, empty `subtensorData`, and an unsupported `deliveryEid`.

2. `_validateOpenOrder` succeeds and `_collectInputTokens` escrows the input assets.

3. A solver calls `fill`, but `_sendVaultOft` rejects the unset vault peer and the transaction reverts.

4. The order stays `Deposited` until `fillDeadline`; afterward, `REFUNDER_ROLE` must call `refund` to release the escrow.

**Recommendation:**
Add a peer check during open-time validation after resolving or validating the output vault:

```solidity
if (inputOrderData.deliveryBeneficiary != bytes32(0)) {
    require(inputOrderData.destinationChainId == i_subtensorChainId);
    require(inputOrderData.subtensorData.length == 0);
    require(_isWstVault(inputOrderData.outputToken));
    require(
        IOAppCore(inputOrderData.outputToken).peers(inputOrderData.deliveryEid) != bytes32(0),
        FullSettlerV2__InvalidDelivery()
    );
}
```

If vault peer configuration can change after opening, retain the existing fill-time check and additionally provide an immediate user-triggered cancellation/refund path for orders that become unfillable.

---

---

#### L-16: Gasless orders accept swap deadlines that have already expired
**Location:** `FullSettlerV2:_decodeGasless:374-406`  
**Severity:** Low | **Confidence:** 97%

**Root Cause:**
The intended behavior is for a gasless order returned by resolveFor to describe an order that can still be opened, including any origin-side swap required to collect its input tokens. All time constraints that can make opening fail should therefore be checked during decoding and resolution.

The actual implementation validates order.openDeadline and the destination fill deadline, but does not validate InputOrderData.swapDeadline. The later execution path does enforce it:

```solidity
require(block.timestamp <= orderData.swapDeadline, FullSettler__TimestampPassed());
IV3SwapRouter(router).exactInputSingle(params);
```

This creates inconsistent validation: resolveFor succeeds while openFor can deterministically revert. A relayer can lose gas when it relies on resolveFor or indexes the order without reproducing the swap-deadline check. The signed payload cannot be sanitized because swapDeadline is committed by the EIP-712 order-data hash.

**Impact:**
A relayer may submit a gasless order that passes resolveFor but necessarily reverts during the origin-side swap, wasting transaction fees. The signed order cannot be repaired because swapDeadline is covered by the EIP-712 signature.

**Exploit Path:**
**Preconditions:** A user-signed gasless order uses the router input path and contains a swapDeadline earlier than the time openFor is submitted. The relayer must choose to submit without independently checking that field.

1. A user signs a gasless order whose openDeadline is one hour ahead but whose swapDeadline is in the past, with inputTokenToSwapFrom requiring a V3 swap.

2. A relayer calls resolveFor(order, "") and receives a resolved order because swapDeadline is not checked.

3. The relayer calls openFor(order, signature, ""); signature, nonce, and openDeadline validation pass.

4. _collectInputTokens calls _swapOnRouter, whose timestamp check reverts, causing the relayer to pay for a failed transaction.

**Recommendation:**
Apply the swap deadline check during common order validation and constrain it to the opening window:

```solidity
require(block.timestamp <= inputOrderData.swapDeadline, FullSettler__TimestampPassed());
require(
    inputOrderData.swapDeadline <= orderFillDeadline,
    FullSettler__InvalidCall()
);
```

If swapDeadline is intended to be independent of fillDeadline, at minimum enforce it in _decodeGasless and in the corresponding resolve path so invalid orders are not advertised as executable.

---

---

#### L-17: Refund blacklist probing is applied to non-USDC escrow tokens
**Location:** `FullSettlerV2.refund:530-545 and _usdcBlacklisted:1020-1028`  
**Severity:** Low | **Confidence:** 88%

**Root Cause:**
The refund logic should apply token-specific blacklist handling only to tokens for which the protocol has verified the blacklist interface and semantics. Other supported escrow tokens should use the refund address committed in the order.

Instead, `refund` unconditionally probes `orderData.inputToken` through `_usdcBlacklisted`, even though `OftFullSettlerV2` permits wst tokens as same-chain escrow assets. A non-USDC token that implements `isBlacklisted` can make the function replace the committed recipient with the user, while a token with incompatible behavior can cause the blacklist fallback to be ineffective.

This creates token-dependent refund behavior and can redirect or strand refunds when a supported token happens to expose the same selector with different semantics. The issue is primarily a compatibility and routing defect, not an unprivileged fund-theft path.

**Impact:**
Refunds for supported same-chain wst orders can be redirected from the committed `refundTo` address to the order user, or remain directed to a blacklisted address when the token's blacklist API is incompatible. This can break intended refund routing and potentially strand refunds, but does not by itself permit an attacker to steal another user's funds.

**Exploit Path:**
**Preconditions:** A same-chain `OftFullSettlerV2` order uses a wst input token exposing an `isBlacklisted(address)` selector with semantics accepted by `_usdcBlacklisted`. The order expires and the authorized `REFUNDER_ROLE` invokes `refund`.

1. A user opens a same-chain wst sell using a registered wst token whose `isBlacklisted(refundTo)` returns `true` and whose `isBlacklisted(user)` returns `false`.

2. The order reaches its `fillDeadline` without being filled, leaving it in `Deposited` status.

3. The authorized refunder calls `FullSettlerV2.refund(orderData)`.

4. `_usdcBlacklisted` detects the wst token's response and `refund` transfers the escrow to `orderData.user` instead of the committed `refundTo` address.

**Recommendation:**
Restrict the USDC-specific blacklist fallback to the configured USDC token:
```solidity
if (
    orderData.inputToken == i_usdcAddress &&
    recipient != orderData.user &&
    _usdcBlacklisted(orderData.inputToken, recipient) &&
    !_usdcBlacklisted(orderData.inputToken, orderData.user)
) {
    recipient = orderData.user;
}
```

Alternatively, maintain an explicit per-token blacklist adapter/allowlist and never infer support solely from the presence of a selector.

---

---

#### L-18: TransferTao orders do not enforce the Substrate existential deposit
**Location:** `FullSettlerV2:_validateSubtensorDataForOpen:819-863`  
**Severity:** Low | **Confidence:** 96%

**Root Cause:**
The intended behavior is that an accepted TransferTao order remains fillable by delivering its declared native amount to the specified recipient coldkey. Open-time validation should therefore reject amounts that cannot be transferred to a new recipient account under the destination runtime's account-creation rules.

The actual validation only checks the native-token sentinel and that the recipient coldkey is nonzero. It does not check the output amount against the 500-rao existential deposit. A one-rao order therefore becomes `Deposited`, but the later balance-transfer precompile rejects the fill when the recipient account does not already exist.

This creates a valid but unfillable order. The user's funds are not permanently stolen because `refund` remains available after the deadline, but escrow is unavailable during the interval and recovery depends on the authorized refund operation.

**Impact:**
A valid order can become unfillable when its native output is below the Substrate account existential deposit and the recipient coldkey has no existing account. Escrow remains locked until the deadline and an authorized refund is processed.

**Exploit Path:**
**Preconditions:** The recipient coldkey has no existing Substrate account, and the order's native output is below the runtime's 500-rao existential deposit.

1. Open a TransferTao order with `outputAmount = 1e9` wei, a nonzero recipient coldkey, native output, and otherwise valid order data.

2. `_validateSubtensorDataForOpen` accepts the order and the origin contract records it as `Deposited`.

3. A solver calls `fill` and supplies exactly one rao of native output.

4. The Subtensor balance transfer to the empty coldkey fails below the 500-rao existential deposit; the fill reverts and the order remains refundable only after its deadline.

**Recommendation:**
Reject sub-ED native transfers during open validation:

```solidity
if (operationType == 2) {
    require(inputOrderData.outputToken == NATIVE_TOKEN, FullSettler__InvalidCall());
    require(inputOrderData.outputAmount >= 500 * 1e9, FullSettler__InvalidAmount());
}
```

Prefer sourcing the existential-deposit value from a deployment constant or validated chain configuration rather than duplicating it if deployments target runtimes with different EDs.

---

---

#### L-19: GammaMint payloads are accepted for non-Subtensor destinations
**Location:** `FullSettlerV2:_validateSubtensorDataForOpen:530-590`  
**Severity:** Low | **Confidence:** 97%

**Root Cause:**
GammaMint orders should be restricted to the Subtensor destination because GammaMint execution is implemented only by the Subtensor-specific settler and relies on Subtensor precompiles and gamma deposits.

The current validator returns before decoding or validating any Subtensor operation when the destination is another chain. The gasless-only check covers AlphaStake but omits GammaMint, leaving operation type 3 unrestricted on both entry paths.

A generic destination settler treats the payload as opaque and executes an ordinary payout. Thus an order can be accepted and marked filled even though its requested GammaMint operation is never performed.

**Impact:**
An order encoding GammaMint can be filled without crediting gamma to the requested deposit. The resulting behavior is a broken operation path and inconsistent user expectations, rather than a permissionless theft.

**Exploit Path:**
**Preconditions:** An order must encode GammaMint while targeting a non-Subtensor destination that uses a generic settler.

1. A user submits an on-chain or gasless order with operationType = GammaMint and destinationChainId set to another chain.

2. _validateSubtensorDataForOpen returns immediately, and _decodeGasless has no type-3 destination check.

3. A solver fills the order on a generic FullSettlerV2 destination, which ignores the GammaMint payload.

4. The ordinary output is paid and the fill is recorded, but no gamma is credited to the specified deposit.

**Additional context:**

- GammaMint operation type 3 is unrestricted on both on-chain and gasless paths, allowing a generic destination settler to mark an order filled without performing the requested mint operation.
- Also affects: `FullSettlerV2:_decodeAndValidateOrder`.

**Recommendation:**
--- Before
function _validateSubtensorDataForOpen(
    InputOrderData memory inputOrderData
) internal view {
    if (inputOrderData.destinationChainId != i_subtensorChainId) return;

    bytes memory subtensorData = inputOrderData.subtensorData;
    if (subtensorData.length == 0) return;
    // Short encodings make every fill's abi.decode revert; reject so the order is not unfillable.
    require(subtensorData.length >= 160, FullSettler__InvalidCall());

    uint256 operationType;
    uint256 netuidWord;
    assembly ("memory-safe") {
        operationType := mload(add(subtensorData, 32))
        netuidWord := mload(add(subtensorData, 64))
    }

    if (operationType > 3) {
        revert FullSettler__InvalidCall();
    }
    // Fill abi.decodes `netuid` as uint32 for every op.
    require(netuidWord <= type(uint32).max, FullSettler__InvalidCall());

    if (operationType == 1 || operationType == 3) {
        bool isNativeOutput = inputOrderData.outputToken == NATIVE_TOKEN;
        bool isWrappedNativeOutput = inputOrderData.outputToken == address(i_WETH);
        require(isNativeOutput || isWrappedNativeOutput, FullSettler__InvalidCall());
        require(netuidWord <= type(uint16).max, FullSettler__InvalidCall());
    }

    // The fill pays native only. Wrapped native would open and then revert on every fill.
    if (operationType == 2) {
        require(inputOrderData.outputToken == NATIVE_TOKEN, FullSettler__InvalidCall());
    }

    if (operationType == 1 || operationType == 2) {
        bytes32 recipientColdkey;
        assembly ("memory-safe") {
            recipientColdkey := mload(add(subtensorData, 128))
        }
        require(recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());
    }

    if (operationType == 3) {
        bytes32 depositHotkey;
        bytes32 gammaRecipient;
        uint256 minGamma;
        assembly ("memory-safe") {
            depositHotkey := mload(add(subtensorData, 96))
            gammaRecipient := mload(add(subtensorData, 128))
            minGamma := mload(add(subtensorData, 160))
        }
        require(netuidWord != 0, FullSettler__InvalidCall());
        require(depositHotkey != bytes32(0), FullSettler__InvalidCall());
        require(gammaRecipient != bytes32(0), FullSettler__InvalidRecipient());
        require(minGamma != 0 && minGamma <= type(uint64).max, FullSettler__InvalidAmount());
    }
}

+++ After
function _validateSubtensorDataForOpen(
    InputOrderData memory inputOrderData
) internal view {
    bytes memory subtensorData = inputOrderData.subtensorData;
    if (inputOrderData.destinationChainId != i_subtensorChainId) {
        if (subtensorData.length != 0) {
            revert FullSettler__InvalidCall();
        }
        return;
    }

    if (subtensorData.length == 0) return;
    // Short encodings make every fill's abi.decode revert; reject so the order is not unfillable.
    require(subtensorData.length >= 160, FullSettler__InvalidCall());

    uint256 operationType;
    uint256 netuidWord;
    assembly ("memory-safe") {
        operationType := mload(add(subtensorData, 32))
        netuidWord := mload(add(subtensorData, 64))
    }

    if (operationType > 3) {
        revert FullSettler__InvalidCall();
    }
    // Fill abi.decodes `netuid` as uint32 for every op.
    require(netuidWord <= type(uint32).max, FullSettler__InvalidCall());

    if (operationType == 1 || operationType == 3) {
        bool isNativeOutput = inputOrderData.outputToken == NATIVE_TOKEN;
        bool isWrappedNativeOutput = inputOrderData.outputToken == address(i_WETH);
        require(isNativeOutput || isWrappedNativeOutput, FullSettler__InvalidCall());
        require(netuidWord <= type(uint16).max, FullSettler__InvalidCall());
    }

    // The fill pays native only. Wrapped native would open and then revert on every fill.
    if (operationType == 2) {
        require(inputOrderData.outputToken == NATIVE_TOKEN, FullSettler__InvalidCall());
    }

    if (operationType == 1 || operationType == 2) {
        bytes32 recipientColdkey;
        assembly ("memory-safe") {
            recipientColdkey := mload(add(subtensorData, 128))
        }
        require(recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());
    }

    if (operationType == 3) {
        bytes32 depositHotkey;
        bytes32 gammaRecipient;
        uint256 minGamma;
        assembly ("memory-safe") {
            depositHotkey := mload(add(subtensorData, 96))
            gammaRecipient := mload(add(subtensorData, 128))
            minGamma := mload(add(subtensorData, 160))
        }
        require(netuidWord != 0, FullSettler__InvalidCall());
        require(depositHotkey != bytes32(0), FullSettler__InvalidCall());
        require(gammaRecipient != bytes32(0), FullSettler__InvalidRecipient());
        require(minGamma != 0 && minGamma <= type(uint64).max, FullSettler__InvalidAmount());
    }
}

---

---

#### L-20: Zero output token is accepted and can be filled without transferring output
**Location:** `FullSettlerV2:_validateOpenOrder:751-784`  
**Severity:** Low | **Confidence:** 95%

**Root Cause:**
The order-opening path should reject unsupported output-token encodings. Native output is represented by NATIVE_TOKEN, while an ordinary ERC-20 output must be a deployed token address; address(0) should not be accepted as either representation.

The current validation never checks outputToken. During filling, address(0) is not recognized as native or WETH, so the code invokes SafeERC20.safeTransferFrom against address(0):

```solidity
} else {
    IERC20(order.outputToken).safeTransferFrom(
        solver, recipientAddress, order.outputAmount
    );
}
```

A call to an address without code can return success with no returndata, which SafeERC20 treats as a successful optional-return transfer. Consequently, the fill can be recorded even though no output asset was delivered.

**Impact:**
An order with outputToken == address(0) can be accepted and potentially marked filled without transferring any output asset. The order creator can lose escrowed value or have settlement completed without receiving the intended output, although this is primarily a self-inflicted invalid-order scenario.

**Exploit Path:**
**Preconditions:** An order creator supplies outputToken == address(0) and a nonzero outputAmount. A fill must be submitted through the ordinary solver-authorized fill path.

1. Call open with outputToken = address(0), outputAmount = 100, and a valid ERC-20 escrow deposit.

2. The order is stored as Deposited because _validateOpenOrder does not reject the zero output token.

3. Submit fill with msg.value = 0 and empty swapData.

4. The zero-address call returns successfully without transferring tokens, while fillRecords is set and the order may be settled.

**Recommendation:**
--- Before
function _validateOpenOrder(
    InputOrderData memory inputOrderData,
    uint32 orderFillDeadline
) internal view {
    _validateDelivery(inputOrderData.deliveryBeneficiary, inputOrderData.deliveryEid);
    // Only the Subtensor settler can fill a delivery, and a stake or TAO transfer is not a vault output.
    if (inputOrderData.deliveryBeneficiary != bytes32(0)) {
        require(
            inputOrderData.destinationChainId == i_subtensorChainId && inputOrderData.subtensorData.length == 0,
            FullSettlerV2__InvalidDelivery()
        );
    }
    require(inputOrderData.inputAmount != 0, FullSettler__InvalidAmount());
    // TODO: This will be supported in V3
    _validateEscrowToken(inputOrderData);
    // address(0) cannot receive USDC. A transfer to this contract succeeds without
    // moving the balance, which would drop the escrow counters.
    require(
        inputOrderData.refundTo != address(0) && inputOrderData.refundTo != address(this),
        FullSettler__InvalidRefundTo()
    );
    require(block.timestamp < orderFillDeadline, FullSettler__TimestampPassed());
    require(
        uint256(orderFillDeadline) <= block.timestamp + MAX_FILL_DEADLINE_DURATION,
        FullSettler__FillDeadlineTooFar()
    );
    _validateSubtensorDataForOpen(inputOrderData);
    _validateDestination(inputOrderData.recipient);
}

+++ After
function _validateOpenOrder(
    InputOrderData memory inputOrderData,
    uint32 orderFillDeadline
) internal view {
    _validateDelivery(inputOrderData.deliveryBeneficiary, inputOrderData.deliveryEid);
    // Only the Subtensor settler can fill a delivery, and a stake or TAO transfer is not a vault output.
    if (inputOrderData.deliveryBeneficiary != bytes32(0)) {
        require(
            inputOrderData.destinationChainId == i_subtensorChainId && inputOrderData.subtensorData.length == 0,
            FullSettlerV2__InvalidDelivery()
        );
    }
    require(inputOrderData.inputAmount != 0, FullSettler__InvalidAmount());
    require(inputOrderData.outputToken != address(0), FullSettler__InvalidCall());
    // TODO: This will be supported in V3
    _validateEscrowToken(inputOrderData);
    // address(0) cannot receive USDC. A transfer to this contract succeeds without
    // moving the balance, which would drop the escrow counters.
    require(
        inputOrderData.refundTo != address(0) && inputOrderData.refundTo != address(this),
        FullSettler__InvalidRefundTo()
    );
    require(block.timestamp < orderFillDeadline, FullSettler__TimestampPassed());
    require(
        uint256(orderFillDeadline) <= block.timestamp + MAX_FILL_DEADLINE_DURATION,
        FullSettler__FillDeadlineTooFar()
    );
    _validateSubtensorDataForOpen(inputOrderData);
    _validateDestination(inputOrderData.recipient);
}

---

---

#### L-21: uint32 timestamp truncation can block root-bundle lifecycle after 2106 rollover
**Location:** `RootSettler:claim:272-275`  
**Severity:** Low | **Confidence:** 97%

**Root Cause:**
The intended behavior is for challenge-period comparisons to follow real Unix time: once block.timestamp is greater than a stored challenge deadline, claims and subsequent proposals should proceed.

The contract truncates the current timestamp to uint32 before comparison. A deadline stored before the rollover remains nonzero, but after block.timestamp reaches 2^32 the converted current timestamp wraps to zero:

```solidity
require(
    uint32(block.timestamp) >
        rootBundleProposals[bundleId_].challengePeriodEndTimestamp,
    RootSettler__ChallengePeriodNotEnded()
);
```

The same pattern exists in proposeRootBundle. Consequently, expired bundles can fail both claim and successor-proposal checks after the rollover.

**Impact:**
Around the 2106 uint32 timestamp rollover, root-bundle claims and successor proposals can become unavailable for up to the remainder of the uint32 cycle. No present-day attacker is required, and the impact is limited to a foreseeable future deployment-lifecycle failure.

**Exploit Path:**
**Preconditions:** The deployment remains active across the Unix timestamp 2^32 rollover, with a bundle whose stored uint32 challenge deadline is nonzero.

1. A valid root bundle is proposed before the 2^32-second Unix timestamp rollover and receives a nonzero uint32 challenge deadline.

2. Real time advances beyond that deadline and then block.timestamp reaches 2^32.

3. claim evaluates uint32(block.timestamp) as zero against the old nonzero deadline.

4. The claim and the next proposal revert until the truncated timestamp eventually cycles past the stored deadline.

**Recommendation:**
Avoid narrowing timestamps:

```solidity
uint256 challengeEnd = rootBundleProposals[bundleId_].challengePeriodEndTimestamp;
require(block.timestamp > challengeEnd, RootSettler__ChallengePeriodNotEnded());
```

Prefer changing challengePeriodEndTimestamp and liveness arithmetic to uint256, or at minimum uint64, throughout the struct and lifecycle functions.

---

---

#### L-22: Root bundle proposal deadline overflows near the uint32 timestamp limit
**Location:** `RootSettler:proposeRootBundle:216-216`  
**Severity:** Low | **Confidence:** 98%

**Root Cause:**
The intended behavior is for each root-bundle proposal to receive a challenge deadline equal to the current timestamp plus the configured liveness period, allowing proposals to continue throughout the lifetime of the chain.

The implementation narrows the current timestamp to uint32 and then performs checked addition with the uint32 `liveness` value:

```solidity
uint32 challengePeriodEndTimestamp = uint32(block.timestamp) + liveness;
```
Near the maximum uint32 timestamp, this addition cannot represent the deadline and reverts before the new bundle is stored.

As a result, the root-bundle publication process has a predictable rollover outage. The issue affects liveness and claim availability, but does not directly transfer or destroy funds.

**Impact:**
Root bundle proposals cannot be created during the final `liveness`-second interval before the uint32 timestamp limit. This can delay publication of repayment roots and consequently delay solver claims.

**Exploit Path:**
**Preconditions:** The chain timestamp is within `liveness` seconds of `type(uint32).max`, and a proposer otherwise satisfies the normal role and challenge-period requirements.

1. The chain reaches a timestamp of `type(uint32).max - 3600`, while `liveness` remains 7200 seconds.

2. A proposer satisfying `PROPOSER_ROLE` calls `proposeRootBundle` after the active bundle's challenge period has ended.

3. `uint32(block.timestamp) + liveness` overflows under Solidity 0.8 checked arithmetic.

4. The transaction reverts, so no new root bundle is published until the timestamp passes the rollover.

**Recommendation:**
Widen the deadline calculation and stored field to avoid the uint32 boundary:

```solidity
uint64 challengePeriodEndTimestamp = uint64(block.timestamp) + uint64(liveness);
rootBundleProposals[++bundleId] = RootBundle({
    repaymentRoot: repaymentRoot,
    slowRelayRoot: slowRelayRoot,
    proposer: msg.sender,
    challengePeriodEndTimestamp: challengePeriodEndTimestamp,
    disputeStatus: Dispute.NOT_DISPUTED
});
```

Update the interface and all timestamp comparisons to use the widened type consistently.

---

---

#### L-23: SolverExecutor wraps inner revert data instead of bubbling the original error
**Location:** `SolverExecutor.sol:execute:43-52`  
**Severity:** Low | **Confidence:** 98%

**Root Cause:**
The intended behavior is for a failed batch operation to expose enough information for the caller and solver automation to identify the failing target and apply the correct retry or remediation policy.

The actual implementation replaces the target's top-level revert with `SolverExecutor__CallFailed(uint256,bytes)`. Although the original bytes are retained inside the custom error, they are no longer the top-level error selector:

```solidity
(bool ok, bytes memory ret) = calls[i].target.call{value: calls[i].value}(calls[i].data);
require(ok, SolverExecutor__CallFailed(i, ret));
```

This breaks integrations that expect standard error selectors from the called settler, router, or precompile. It is an operational compatibility problem rather than a value-extraction vulnerability.

**Impact:**
Automation and transaction tooling that relies on the top-level revert selector cannot directly recognize Uniswap, settler, or Subtensor errors and must implement custom decoding of `SolverExecutor__CallFailed`.

**Exploit Path:**
**Preconditions:** The SolverExecutor owner must submit a batch containing a target call that reverts.

1. The SolverExecutor owner submits a batch whose second call invokes a settler or router that reverts with a protocol-specific error.

2. The low-level call returns `ok == false` and the target's ABI-encoded revert data in `ret`.

3. `execute` reverts with `SolverExecutor__CallFailed(1, ret)`, changing the top-level selector.

4. Solver tooling unable to decode the wrapper cannot apply its normal error-specific retry or route-adjustment logic.

**Recommendation:**
Bubble the original revert payload while preserving the batch index only through an event or off-chain call tracing:

```solidity
(bool ok, bytes memory ret) = calls[i].target.call{value: calls[i].value}(calls[i].data);
if (!ok) {
    assembly {
        revert(add(ret, 32), mload(ret))
    }
}
```

Alternatively, retain the custom error but standardize decoder support in all clients and document that `ret` contains the original ABI-encoded error.

---

---

#### L-24: Basis-point fees truncate to zero on small swaps
**Location:** `src/contracts/TaoAlphaSwapV2.sol:340-343`  
**Severity:** Low | **Confidence:** 91%

**Root Cause:**
The intended behavior is for a swap to charge the configured percentage fee on the amount delivered by each route, subject to a clearly defined rounding policy.

The actual implementation floors `amount * feeBps / 10_000`. Consequently, a nonzero fee configuration produces `fee == 0` for all amounts below the precision threshold, and the full amount is delivered without any protocol fee being retained.

This does not directly transfer protocol funds to an attacker, but users can deliberately split trades into sub-threshold operations and avoid fees that the configured economic model appears intended to charge. The effect is a real but limited protocol-revenue leak.

**Impact:**
Users can split activity into sufficiently small swaps that pay zero protocol fee, reducing fee revenue and making effective fees dependent on trade granularity.

**Exploit Path:**
**Preconditions:** feeBps is greater than zero and the amount passed to _takeFee is below the integer-rounding threshold for that fee rate. The selected route reaches a _deliverErc20, _deliverNative, _deliverWst, or equivalent fee-taking path.

1. Governance sets feeBps to 50 basis points.

2. A caller submits a valid swap whose fee-bearing amount is 199 token units.

3. _takeFee computes floor(199 * 50 / 10,000) == 0 and returns net == 199.

4. The route delivers the full amount and retains no protocol fee; repeating small swaps continues to bypass the configured fee, subject to gas costs.

**Additional context:**

- Small Alpha-in and gamma-related routes can also deliver or stake the entire gross amount when the rounded fee is zero.
- The missing fee occurs specifically whenever amount multiplied by feeBps is below 10,000, so raw-token precision rather than only swap size determines whether the configured fee is collected.
- Also affects: `TaoAlphaSwapV2:_takeFee`.
- Also affects: `_erc20ForAlpha`.
- Also affects: `TaoAlphaSwapV2:_deliverErc20`.
- Also impacts: Small AlphaFor* and related gamma operations can receive the full produced amount without contributing the configured percentage fee. The per-operation loss is rounding dust, although repeated operations can accumulate omitted fees subject to route minimums and transaction costs.
- Also impacts: The protocol transfers the full gross ERC-20 output to the payer when the configured fee truncates to zero, so it retains no protocol fee. An attacker can split otherwise fee-bearing activity into sub-threshold swaps and reduce protocol fee revenue.
- Also impacts: Small-output swaps can bypass the protocol fee by less than one atomic unit per operation. This is normally low impact, although the omitted atomic unit can have meaningful value for low-decimal tokens and can accumulate over repeated operations.

**Recommendation:**
Round fees upward with a bounded minimum:
```solidity
function _takeFee(uint256 amount) private view returns (uint256 net, uint256 fee) {
    if (feeBps == 0 || amount == 0) return (amount, 0);
    fee = Math.min(amount, Math.max(1, Math.ceilDiv(amount * feeBps, 10_000)));
    net = amount - fee;
}
```

If charging a minimum fee is not economically acceptable, enforce a minimum swap size instead:
```solidity
require(feeBps == 0 || amount >= Math.ceilDiv(10_000, feeBps));
```

---

---

#### L-25: Sub-rao alpha stake routes revert after fee truncation
**Location:** `TaoAlphaSwapV2:_erc20ForAlpha:680-685 and addStakeOnBehalf:55-60`  
**Severity:** Low | **Confidence:** 98%

**Root Cause:**
The intended behavior is for a nonzero swap that satisfies the route's minimum-output parameters to complete the alpha-stake leg. Amount conversion to Subtensor rao units must either preserve a positive stake or reject the input before external funds are moved.

The current path deducts the fee and then converts wei to rao using integer division. For any nativeNet below 1e9, addStakeOnBehalf computes zero:

```solidity
uint256 stakeRao = receivedNativeWei / 1e9;
require(stakeRao > 0, SubtensorStakingLib__InvalidAmount());
```

This causes small routes to revert even though the top-level amountIn check passed. The revert is atomic and therefore does not confiscate the user's input, but it creates an unvalidated effective amount floor and prevents legitimate small swaps.

**Impact:**
Small otherwise-valid alpha output swaps fail instead of completing. Because the transaction reverts atomically, this is a functionality and minimum-amount issue rather than a direct fund-loss vulnerability.

**Exploit Path:**
**Preconditions:** A route reaches Erc20ForAlpha or WstTaoForAlpha with nativeNet > 0 but nativeNet < 1e9 wei after fee deduction.

1. A user calls swap with kind = Erc20ForAlpha and a nonzero ERC-20 amount that converts to less than 1e9 wei after fees.

2. _pullAndUnwrapToNative succeeds and _takeFee produces nativeNet > 0 but nativeNet < 1e9.

3. addStakeOnBehalf calculates stakeRao = nativeNet / 1e9 = 0.

4. The helper reverts, rolling back the token pull and leaving the swap uncompleted.

**Recommendation:**
Reject the effective minimum before staking:

```solidity
uint256 nativeNet;
(nativeNet, fee) = _takeFee(nativeGross);
require(nativeNet >= 1e9, TaoAlphaSwapV2__InvalidAmount());
amountOut = SubtensorStakingLib.addStakeOnBehalf(
    address(this), delegatorHotkey, s.netuid, _recipientColdkey(s), nativeNet,
    Math.max(s.minAlphaOut, s.minAmountOut)
);
```

Alternatively, expose a route-specific quote/minimum function and require callers to supply an amount that produces at least one rao.

---

---

#### L-26: Exact-input swaps leave router allowance active
**Location:** `TaoAlphaSwapV2.sol:_swapExactInput:1400-1415`  
**Severity:** Low | **Confidence:** 97%

**Root Cause:**
The intended behavior is for the router to receive only the allowance required for the current swap and to have no residual authority over tokens held by TaoAlphaSwapV2 after the operation completes.

_actual behavior_ leaves the approval active in _swapExactInput. The function approves the router, executes exactInputSingle, and then returns without resetting the allowance:

```solidity
IERC20(tokenIn).forceApprove(router, amountIn);
IV3SwapRouter(router).exactInputSingle(params);
amountOut = IERC20(tokenOut).balanceOf(address(this)) - before;
require(amountOut >= amountOutMinimum);
```

A compromised router can therefore use the leftover allowance in a later call to transfer tokens from the swap contract. The router must already be trusted or configured by an administrator, so this is not a permissionless drain, but the contract fails to contain the router's authority to the intended swap call.

**Impact:**
A compromised configured router can pull previously approved token amounts from the swap contract, including accumulated balances or dust held by the contract.

**Exploit Path:**
**Preconditions:** The configured router must be malicious or compromised, and a prior exact-input swap must have left a nonzero allowance while TaoAlphaSwapV2 holds the approved token.

1. A user invokes a route that calls _swapExactInput with tokenIn and amountIn = 100 USDC.

2. TaoAlphaSwapV2 approves the configured router for 100 USDC and the swap succeeds; no approval reset occurs.

3. The router is compromised and calls USDC.transferFrom(TaoAlphaSwapV2, attacker, 100 USDC), or uses the remaining allowance against any balance available in the contract.

4. The attacker receives the approved amount and the contract loses funds that were not part of the original swap.

**Recommendation:**
before:
    function _swapExactInput(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 amountOutMinimum,
        uint24 poolFee,
        address recipient
    ) private returns (uint256 amountOut) {
        require(router != address(0), TaoAlphaSwapV2__SwapRouterNotSet());
        IERC20(tokenIn).forceApprove(router, amountIn);
        uint256 before = IERC20(tokenOut).balanceOf(address(this));
        IV3SwapRouter(router)
            .exactInputSingle(
                IV3SwapRouter.ExactInputSingleParams({
                    tokenIn: tokenIn,
                    tokenOut: tokenOut,
                    fee: poolFee,
                    recipient: recipient,
                    amountIn: amountIn,
                    amountOutMinimum: amountOutMinimum,
                    sqrtPriceLimitX96: 0
                })
            );
        amountOut = IERC20(tokenOut).balanceOf(address(this)) - before;
        require(amountOut >= amountOutMinimum, TaoAlphaSwapV2__SwapAmountTooLow());
    }

after:
    function _swapExactInput(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 amountOutMinimum,
        uint24 poolFee,
        address recipient
    ) private returns (uint256 amountOut) {
        require(router != address(0), TaoAlphaSwapV2__SwapRouterNotSet());
        IERC20(tokenIn).forceApprove(router, amountIn);
        uint256 before = IERC20(tokenOut).balanceOf(address(this));
        IV3SwapRouter(router)
            .exactInputSingle(
                IV3SwapRouter.ExactInputSingleParams({
                    tokenIn: tokenIn,
                    tokenOut: tokenOut,
                    fee: poolFee,
                    recipient: recipient,
                    amountIn: amountIn,
                    amountOutMinimum: amountOutMinimum,
                    sqrtPriceLimitX96: 0
                })
            );
        IERC20(tokenIn).forceApprove(router, 0);
        amountOut = IERC20(tokenOut).balanceOf(address(this)) - before;
        require(amountOut >= amountOutMinimum, TaoAlphaSwapV2__SwapAmountTooLow());
    }

---

---

#### L-27: Alpha-to-native swaps permit zero minimum unstake proceeds
**Location:** `TaoAlphaSwapV2.sol:_alphaForErc20:680-710`  
**Severity:** Low | **Confidence:** 86%

**Root Cause:**
The AlphaForErc20 route is intended to unstake alpha, obtain native TAO, and deliver at least the caller's requested minimum to the recipient. The unstake minimum should protect the user from adverse execution in the external staking system.

Instead, _alphaForErc20 accepts minTaoOut == 0 and forwards it directly to unstakeAndMeasureProceeds. The helper therefore accepts any nonnegative native proceeds. If minAmountOut is also zero, _deliverNative accepts the result without imposing any effective floor.

This permits a swap to complete after receiving an arbitrarily small amount of native value. The behavior is a real slippage-protection weakness, but it is not direct theft by itself because the resulting native amount is delivered to the user and the adverse execution generally depends on the user's zero-minimum parameters.

**Impact:**
A user who submits an AlphaForErc20-to-native swap with zero minimums can receive substantially less native value than expected. The issue is primarily a user-controlled slippage failure and is therefore Low severity rather than a Critical direct-theft vulnerability.

**Exploit Path:**
**Preconditions:** The caller submits an AlphaForErc20 swap with tokenOut == NATIVE_TOKEN and minTaoOut == 0, typically also with minAmountOut == 0. The external staking/price state must produce materially worse proceeds at execution than the user expected.

1. A user calls swap with kind = AlphaForErc20, tokenOut = NATIVE_TOKEN, minTaoOut = 0, minAmountOut = 0, and a nonzero alpha amount.

2. _alphaForErc20 calls unstakeAndMeasureProceeds with a zero minimum, so any nonnegative staking proceeds pass.

3. The external staking price moves adversely before or during the unstake, producing a very small native amount.

4. _deliverNative accepts the amount because its minimum is zero and transfers the reduced proceeds to the user or specified recipient.

**Recommendation:**
before:
    function _alphaForErc20(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(s.delegatorHotkey != bytes32(0), TaoAlphaSwapV2__InvalidCall());
        require(s.tokenOut != address(0), TaoAlphaSwapV2__InvalidCall());
        require(s.minTaoOut != 0, TaoAlphaSwapV2__InvalidAmount());

        uint256 produced = SubtensorStakingLib.unstakeAndMeasureProceeds(
            address(this), _payer(), s.delegatorHotkey, s.netuid, s.amountIn, s.minTaoOut
        );

        if (s.tokenOut == NATIVE_TOKEN) {
            (amountOut, fee) = _deliverNative(produced, s.minAmountOut, s.recipientColdkey);
        } else {
            i_WTAO.deposit{value: produced}();
            if (s.tokenOut == address(i_WTAO)) {
                (amountOut, fee) = _deliverErc20(address(i_WTAO), produced, s.minAmountOut);
            } else {
                uint256 gross = _swapExactInput(
                    address(i_WTAO), s.tokenOut, produced, _minGrossForNet(s.minAmountOut), s.poolFee, address(this)
                );
                (amountOut, fee) = _deliverErc20(s.tokenOut, gross, s.minAmountOut);
            }
        }
    }

after:
    function _alphaForErc20(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(s.delegatorHotkey != bytes32(0), TaoAlphaSwapV2__InvalidCall());
        require(s.tokenOut != address(0), TaoAlphaSwapV2__InvalidCall());
        require(s.minTaoOut != 0, TaoAlphaSwapV2__InvalidAmount());

        uint256 produced = SubtensorStakingLib.unstakeAndMeasureProceeds(
            address(this), _payer(), s.delegatorHotkey, s.netuid, s.amountIn, s.minTaoOut
        );

        if (s.tokenOut == NATIVE_TOKEN) {
            require(s.minAmountOut != 0, TaoAlphaSwapV2__InvalidAmount());
            (amountOut, fee) = _deliverNative(produced, s.minAmountOut, s.recipientColdkey);
        } else {
            i_WTAO.deposit{value: produced}();
            if (s.tokenOut == address(i_WTAO)) {
                (amountOut, fee) = _deliverErc20(address(i_WTAO), produced, s.minAmountOut);
            } else {
                uint256 gross = _swapExactInput(
                    address(i_WTAO), s.tokenOut, produced, _minGrossForNet(s.minAmountOut), s.poolFee, address(this)
                );
                (amountOut, fee) = _deliverErc20(s.tokenOut, gross, s.minAmountOut);
            }
        }
    }

---

---

#### L-28: Wst input swaps reject non-unit-aligned token amounts
**Location:** `TaoAlphaSwapV2.sol:_pullWst:745-752`  
**Severity:** Low | **Confidence:** 90%

**Root Cause:**
Wst input routes should either accept all transferable token amounts or clearly provide a way to calculate the redeemable whole-unit amount. The current implementation converts token amounts into vault units and therefore requires exact divisibility by 1e9.

Because the check occurs before safeTransferFrom, any non-aligned amount reverts even when the user owns and approved the tokens. This commonly affects max-balance integrations that pass the complete ERC-20 balance without truncation.

The issue is bounded: callers can round down and retry, and the rejected remainder is below one vault unit. It therefore causes a low-impact usability and integration failure rather than a material loss or permanent freeze.

**Impact:**
Users or integrations that pass an entire non-aligned wst balance to swap or swapFor receive a revert and must truncate the amount themselves. The affected remainder is less than one vault unit, so the impact is limited to failed exact-balance transactions and possible dust.

**Exploit Path:**
**Preconditions:** The caller supplies a wst-input swap amount that is not divisible by UNIT_SCALE (1e9), whether because it is a full externally acquired balance or an integration-generated amount.

1. A user approves the contract for a wst balance of 1,000,000,000,500 and submits a WstTaoForErc20 swap with amountIn set to that full balance.

2. _wstTaoForErc20 calls _pullWst.

3. _pullWst computes a nonzero remainder modulo 1e9 and reverts with TaoAlphaSwapV2__InvalidAmount.

4. The user retries with 1,000,000,000,000; that aligned portion can proceed, while the 500-token-wei remainder is not handled by this route.

**Recommendation:**
before:
    function _pullWst(
        address vault,
        uint256 amountIn
    ) private returns (uint256 units) {
        require(amountIn % UNIT_SCALE == 0, TaoAlphaSwapV2__InvalidAmount());
        IERC20(vault).safeTransferFrom(_payer(), address(this), amountIn);
        units = amountIn / UNIT_SCALE;
    }

after:
    function _pullWst(
        address vault,
        uint256 amountIn
    ) private returns (uint256 units) {
        uint256 aligned = amountIn - (amountIn % UNIT_SCALE);
        require(aligned != 0, TaoAlphaSwapV2__InvalidAmount());
        IERC20(vault).safeTransferFrom(_payer(), address(this), aligned);
        units = aligned / UNIT_SCALE;
    }

---

---

#### L-29: GammaMint orders accept native outputs that the fill path cannot encode
**Location:** `TaoFullSettlerV2:_validateSubtensorDataForOpen / _mintGamma:FullSettlerV2:371-430`  
**Severity:** Low | **Confidence:** 96%

**Root Cause:**
A GammaMint order should be accepted only when its requested native output can be converted into the bounded `uint64` rao amount required by the Gamma precompile.

The open-time validator checks that `minGamma` fits into `uint64`, but it never checks the requested native output. The fill path later divides the received native amount by `1e9` and rejects an out-of-range result:

```solidity
uint256 amountRao = receivedNativeAmount / 1e9;
require(amountRao != 0 && amountRao <= type(uint64).max,
    FullSettler__InvalidAmount());
```

Consequently, the protocol can escrow an order that every solver must fail to fill. The user's funds are not directly stolen, but the order remains locked until the deadline and refund process.

**Impact:**
A user can create an order that no solver can fill because the required GammaMint amount cannot be represented by the downstream precompile interface. The escrow remains unavailable until the deadline and the authorized refund flow executes.

**Exploit Path:**
**Preconditions:** A GammaMint order must specify a native `outputAmount` whose whole-rao value exceeds `type(uint64).max`. The order must otherwise satisfy the normal GammaMint validation and escrow requirements.

1. Open a GammaMint order with `outputAmount = (type(uint64).max + 1) * 1e9` and a valid `minGamma`.

2. `_validateSubtensorDataForOpen` accepts the order because it does not bound `outputAmount`.

3. A solver calls `fill` with the exact native amount; `_collectNativeOutputAmount` accepts the amount equality.

4. `_mintGamma` computes `amountRao > type(uint64).max` and reverts, making the order unfillable.

**Recommendation:**
Add the representability check in `_validateSubtensorDataForOpen`:

```solidity
if (operationType == 3) {
    require(inputOrderData.outputAmount <= uint256(type(uint64).max) * 1e9,
        FullSettler__InvalidAmount());
}
```

A shared helper used by both open and fill validation is preferable so the bound cannot diverge.

---

---

#### L-30: AlphaStake permits a zero minimum alpha output
**Location:** `FullSettlerV2:_validateSubtensorDataForOpen:~650-710`  
**Severity:** Low | **Confidence:** 97%

**Root Cause:**
An AlphaStake order should encode a meaningful minimum alpha amount that the destination fill must produce before the intent is considered complete. The open path should reject a zero minimum when the field is used as the fill's output protection.

The current validation checks the recipient coldkey but omits the amount field. The destination path subsequently uses that unchecked field as minAlphaOut:

```solidity
amountOut = SubtensorStakingLib.addStakeOnBehalf(
    address(this), delegatorHotkey, netuid,
    recipientColdkey, receivedNativeAmount, subtensorData.amount
);
```

When amount is zero, addStakeOnBehalf accepts any positive measured stake increase. The order can therefore settle without the intended minimum alpha protection, although the user deliberately selected the zero floor.

**Impact:**
A valid AlphaStake order can settle with any positive alpha increase, regardless of how little alpha is received relative to the native value supplied by the solver.

**Exploit Path:**
**Preconditions:** A reachable AlphaStake order with subtensorData.amount == 0, a nonzero recipientColdkey, and a nonzero native outputAmount.

1. Open an AlphaStake order with operationType == 1, a valid nonzero recipientColdkey, nonzero native outputAmount, and amount == 0.

2. _validateSubtensorDataForOpen accepts the payload because it never requires amount != 0 for operationType 1.

3. A solver fills the order and TaoFullSettlerV2 calls addStakeOnBehalf with minAlphaOut == 0.

4. Any positive stake increase passes the check and the order completes without a meaningful minimum-alpha guarantee.

**Recommendation:**
before:
        if (operationType == 1 || operationType == 2) {
            bytes32 recipientColdkey;
            assembly ("memory-safe") {
                recipientColdkey := mload(add(subtensorData, 128))
            }
            require(recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());
        }

after:
        if (operationType == 1 || operationType == 2) {
            bytes32 recipientColdkey;
            assembly ("memory-safe") {
                recipientColdkey := mload(add(subtensorData, 128))
            }
            require(recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());
        }

        if (operationType == 1) {
            uint256 minAlpha;
            assembly ("memory-safe") {
                minAlpha := mload(add(subtensorData, 160))
            }
            require(minAlpha != 0, FullSettler__InvalidAmount());
        }

---

---

#### L-31: GammaMint permits an effectively negligible minimum output
**Location:** `FullSettlerV2:_validateSubtensorDataForOpen:~680-725`  
**Severity:** Low | **Confidence:** 95%

**Root Cause:**
A GammaMint order should protect the recipient from receiving an economically negligible gamma amount for the native value committed by the fill. The minimum should either be quote-derived or be subject to a meaningful protocol-defined lower bound.

The current validator only checks that the encoded amount is nonzero and fits uint64. Consequently, amount == 1 is accepted and is passed directly as minOut to the gamma mint path. No code compares that value with the order's native outputAmount or with the value actually spent.

This permits a valid order to settle at a one-unit gamma floor. The behavior is real, but the minimum is supplied by the order creator, so it is primarily a slippage-protection weakness rather than an unauthorized extraction vulnerability.

**Impact:**
A GammaMint order can settle when the mint produces only one gamma unit, even if the solver supplied a substantially larger native amount.

**Exploit Path:**
**Preconditions:** A GammaMint order with amount == 1 and a nonzero native outputAmount, filled under a conversion rate that produces at least one gamma unit.

1. Open a GammaMint order with amount == 1, valid netuid/depositHotkey/recipientColdkey, and a large nonzero native outputAmount.

2. Validation accepts the order because amount != 0 and amount <= type(uint64).max.

3. The fill calls the gamma mint helper with minOut == 1.

4. If the mint credits at least one gamma unit, the fill completes even though the output is negligible relative to the native value supplied.

**Recommendation:**
before:
        if (operationType == 3) {
            bytes32 depositHotkey;
            bytes32 gammaRecipient;
            uint256 minGamma;
            assembly ("memory-safe") {
                depositHotkey := mload(add(subtensorData, 96))
                gammaRecipient := mload(add(subtensorData, 128))
                minGamma := mload(add(subtensorData, 160))
            }
            require(netuidWord != 0, FullSettler__InvalidCall());
            require(depositHotkey != bytes32(0), FullSettler__InvalidCall());
            require(gammaRecipient != bytes32(0), FullSettler__InvalidRecipient());
            require(minGamma != 0 && minGamma <= type(uint64).max, FullSettler__InvalidAmount());
        }

after:
        if (operationType == 3) {
            bytes32 depositHotkey;
            bytes32 gammaRecipient;
            uint256 minGamma;
            assembly ("memory-safe") {
                depositHotkey := mload(add(subtensorData, 96))
                gammaRecipient := mload(add(subtensorData, 128))
                minGamma := mload(add(subtensorData, 160))
            }
            require(netuidWord != 0, FullSettler__InvalidCall());
            require(depositHotkey != bytes32(0), FullSettler__InvalidCall());
            require(gammaRecipient != bytes32(0), FullSettler__InvalidRecipient());
            require(minGamma != 0 && minGamma <= type(uint64).max, FullSettler__InvalidAmount());
            require(minGamma >= MIN_GAMMA_OUTPUT, FullSettler__InvalidAmount());
        }

---

---

#### L-32: Accepted gamma-mint under-debits remain unrefunded
**Location:** `GammaMintLib:_mintTao:86-101`  
**Severity:** Low | **Confidence:** 94%

**Root Cause:**
The gamma mint should either debit the exact requested native amount or return any amount that the runtime preserves so the swap's accounting remains aligned with the user's input. The current library deliberately accepts a short debit:

```solidity
uint256 requested = uint256(amountRao) * 1e9;
uint256 nativeBefore = address(this).balance;
gamma.mintGamma(poolHotkey, netuid, amountRao, minOut, false, 0);
uint256 debited = nativeBefore - address(this).balance;
if (debited == 0 || debited > requested || requested - debited > EXISTENTIAL_DEPOSIT_WEI) {
    revert GammaMintLib__DebitMismatch();
}
```

The accepted difference is not returned by `_mintTao`, `_mintGammaWithTao`, or the swap routes. As a result, a successful swap can consume the user's full economic input while minting from less native value and retaining the difference in the contract.

**Impact:**
A successful gamma swap can retain up to 500 rao of the user's native input when the gamma precompile preserves that amount and debits less than requested. The residual is not attributed to the user and can be withdrawn through the fee-claim path.

**Exploit Path:**
**Preconditions:** A gamma mint must succeed while the precompile debits less than `amountRao * 1e9` but no more than the permitted existential-deposit allowance below it. The route must have received the native amount from a user-funded gamma swap.

1. A user executes a gamma-output route and the contract prepares a mint request for `amountRao` rao.

2. The precompile debits `amountRao - 499` rao because its preservation rule leaves native balance in the contract.

3. `_mintTao` accepts the shortfall because it is within `EXISTENTIAL_DEPOSIT_WEI` and returns only the gamma credit.

4. The swap completes, but the 499-rao residual remains in the swap contract instead of being refunded or assigned to the user.

**Additional context:**

- The retained remainder can arise during ordinary first-use or low-balance initialization when preservation semantics prevent the full requested debit.
- Repeated successful swaps can accumulate the unassigned native remainder in the contract, leaving user-funded value unattributed to any individual operation.
- TaoGammaMintHelper:mintTaoAndTransfer() specifically accepts the full msg.value while leaving the residual in the helper, where it can only be recovered through owner-restricted mechanisms rather than refunded to the funding solver.
- Also impacts: A first or otherwise underfunded helper mint can leave up to 500 rao of the solver's supplied TAO in TaoGammaMintHelper. The amount is recoverable only through the owner-controlled recovery function and is not returned as part of the fill.

**Recommendation:**
Return the shortfall from the library and refund it to the payer:

```solidity
(uint64 credited, uint256 shortfall) = _mintTao(...);
if (shortfall != 0) {
    (bool ok,) = payable(payer).call{value: shortfall}("");
    require(ok, TaoAlphaSwapV2__TransferFailed());
}
```

Alternatively, enforce exact debit if the runtime can support it:

```solidity
if (debited != requested) revert GammaMintLib__DebitMismatch();
```

---

---

#### L-33: Gamma mint tolerance permits an unaccounted one-unit excess stake burn
**Location:** `GammaMintLib:_mintStake:115-134`  
**Severity:** Low | **Confidence:** 88%

**Root Cause:**
The intended behavior is for AlphaForGamma to transfer the user's gross stake, separate the protocol fee, and burn only the remaining netAlpha amount to produce gamma. Any rounding tolerance should not allow the mint to debit stake that is unrelated to the current swap.

The actual _mintStake implementation accepts a measured burn up to alphaAmount + 1. It does not check whether the extra unit was part of the current operation's stake balance. When the contract already has stake on the same origin hotkey, a netAlpha + 1 burn can therefore consume that pre-existing unit while the resulting gamma transfer still succeeds.

This creates a small accounting leakage from contract-held stake into the current gamma mint. The maximum discrepancy is one alpha unit per successful mint, so the practical severity is low, although repeated operations can accumulate the defect where the precondition remains available.

**Impact:**
A successful AlphaForGamma operation can consume one additional alpha unit from pre-existing stake held by the swap contract. The loss is bounded to one alpha unit per operation, making this a low-severity accounting defect.

**Exploit Path:**
**Preconditions:** The swap contract must hold at least one additional alpha unit on the origin hotkey, and the gamma precompile must measure a burn of exactly alphaAmount + 1 for the mint. The AlphaForGamma route must otherwise pass its normal allowance and staking checks.

1. The contract already holds at least one alpha unit on the selected origin hotkey, and a user invokes AlphaForGamma with amountIn sufficient to pass validation.

2. The route transfers the user's amountIn to the contract and moves feeAlpha away, leaving netAlpha for minting.

3. GammaMintLib invokes mintGammaWithStake(netAlpha), and the precompile reduces the origin stake by netAlpha + 1.

4. _mintStake accepts the excess burn, so one pre-existing alpha unit is consumed without being reflected in the user's input or the recorded fee.

**Recommendation:**
Reject any burn above the requested amount so unrelated stake cannot be consumed:

```solidity
uint256 burned = stakeBefore - SubtensorStakingLib.getStake(stakeHotkey, selfColdkey, netuid);
if (burned == 0 || burned < uint256(alphaAmount) - 1 || burned > uint256(alphaAmount)) {
    revert GammaMintLib__DebitMismatch();
}
```

Alternatively, if the external precompile genuinely requires a +1 tolerance, snapshot the available stake attributable to this operation and require that the post-mint balance cannot consume more than that amount:

```solidity
uint256 available = stakeBefore - existingStakeBeforeOperation;
require(burned <= available, GammaMintLib__DebitMismatch());
```

---

---

#### L-34: Unchecked range conversion can overflow wst fill builder calculations
**Location:** `src/contracts/WstFillCallBuilder.sol:19-22`  
**Severity:** Low | **Confidence:** 95%

**Root Cause:**
The builder should convert vault units into token wei without reverting unexpectedly for values accepted by its uint256 interfaces.

The current code multiplies without first checking whether the scale factor fits:

```solidity
uint256 units = IVaultPreview(vault).previewDeposit(assetsIn);
uint256 tokenWei = units * RAO_PER_WEI;
```

The same unchecked range assumption appears when validating minUnitsOut. Values above the representable scaled range cause checked arithmetic to revert, limiting preview and calldata construction even though the input types themselves permit those values. This does not directly move or lock funds, so the practical severity is low.

**Impact:**
Preview or call-building requests with values above the representable scaled range revert. No protocol funds are transferred and no persistent state is changed.

**Exploit Path:**
**Preconditions:** The calculated units value must exceed type(uint256).max / 1e9; this can arise from an oversized preview result or an oversized minUnitsOut argument.

1. A caller invokes previewTokenWei with a vault whose previewDeposit result is greater than type(uint256).max / 1e9, or calls buildWstTaoCalls with an oversized minUnitsOut.

2. The code evaluates units * 1e9 in previewTokenWei or _requireUnits.

3. Solidity's checked arithmetic detects the overflow and reverts.

4. The caller receives no preview or fill calldata; no protocol accounting state changes.

**Additional context:**

- The minUnitsOut validation path specifically reverts when an otherwise uint256-valid input exceeds the representable scaled-unit range.

**Recommendation:**
Reject values before multiplying:

```solidity
require(units <= type(uint256).max / RAO_PER_WEI, "scaled units overflow");
uint256 tokenWei = units * RAO_PER_WEI;
```

Apply the same check to minUnitsOut in _requireUnits before computing tokenWei.

---

---

#### L-35: WstFillCallBuilder permits unverified wstAlpha contracts to receive solver stake approval
**Location:** `WstFillCallBuilder:buildWstAlphaCalls:145-178`  
**Severity:** Low | **Confidence:** 82%

**Root Cause:**
The builder is intended to create a safe sequence that swaps USDC into TAO, stakes the TAO, deposits the resulting alpha into the intended wstAlpha vault, and fills the order with the resulting vault token.

Instead, buildWstAlphaCalls() treats metadata returned by an arbitrary params.wstAlpha address as authoritative. It validates only that the returned hotkey is nonzero, then emits calls equivalent to:

```solidity
hotkey = vault.hotkey();
netuid = vault.i_netuid();
approve(vault, netuid, alphaAmount);
vault.deposit(alphaAmount, executor, minUnitsOut);
```

A malicious vault therefore controls the deposit call and is the spender approved for the executor's newly created alpha. The batch builder does not establish that the address is the registered vault for the subnet or that it matches the order's output token.

**Impact:**
A solver executing a batch built with an attacker-controlled vault can approve that vault to spend newly created alpha and invoke arbitrary deposit logic, potentially converting solver-funded assets into worthless or attacker-controlled tokens.

**Exploit Path:**
**Preconditions:** The solver executes a batch generated with an attacker-controlled wstAlpha address, and the attacker-controlled address is used as the order's output token or otherwise controls the asset transferred during fill.

1. A caller supplies a malicious contract as params.wstAlpha; its hotkey() and i_netuid() return nonzero, plausible values.

2. buildWstAlphaCalls() creates a staking call using that metadata and an approve call granting the malicious contract permission over params.alphaAmount.

3. The solver's executor runs the batch, obtains alpha through the staking precompile, and invokes the malicious contract's deposit function.

4. The malicious contract can consume or misdirect the approved alpha before the subsequent fill, causing solver-funded value to be exchanged for counterfeit output.

**Recommendation:**
Validate the address against the configured registry before using any metadata:

```solidity
uint256 netuid = IWstAlphaDeposit(params.wstAlpha).i_netuid();
require(netuid != 0, WstFillCallBuilder__ZeroAddress());
require(registry.vaultFor(netuid) == params.wstAlpha, WstFillCallBuilder__InvalidVault());
bytes32 hotkey = IWstAlphaDeposit(params.wstAlpha).hotkey();
require(hotkey != bytes32(0), WstFillCallBuilder__ZeroAddress());
```

Also require the validated vault to equal the output token parsed from originData before approving or filling.

---

---

#### L-36: Wst fill builder reverts on overflowing minUnitsOut
**Location:** `WstFillCallBuilder:buildWstTaoCalls:58-62`  
**Severity:** Low | **Confidence:** 99%

**Root Cause:**
The builder should reject values that cannot be represented in the vault's token denomination or safely construct the requested calls. It should not unexpectedly overflow while validating the unit relationship.

The current validation performs an unchecked-by-the-author but checked-by-Solidity multiplication:

```solidity
function _requireUnits(uint256 minUnitsOut, uint256 outputAmount) internal pure {
    uint256 tokenWei = minUnitsOut * RAO_PER_WEI;
    require(tokenWei >= outputAmount, WstFillCallBuilder__UnitsShort(tokenWei, outputAmount));
}
```

For sufficiently large minUnitsOut, the multiplication reverts under Solidity 0.8 checked arithmetic. This is a real boundary behavior, but it affects only the caller's extreme input and has a straightforward manual workaround.

**Impact:**
An extreme minUnitsOut input causes the calldata builder to revert. Solvers can use smaller bounds or construct the calls directly, so the impact is limited to edge-case functionality and is Low.

**Exploit Path:**
**Preconditions:** The caller supplies `minUnitsOut > type(uint256).max / 1e9` to the builder.

1. A solver calls `buildWstTaoCalls` with `minUnitsOut = type(uint256).max / 1e9 + 1`.

2. `_requireUnits` computes `minUnitsOut * 1e9`.

3. The multiplication overflows and the builder transaction reverts.

4. No fill state changes and no funds are lost; the solver must use a representable bound or construct calldata directly.

**Recommendation:**
Add an explicit upper-bound check before multiplication:

```solidity
function _requireUnits(uint256 minUnitsOut, uint256 outputAmount) internal pure {
    require(minUnitsOut <= type(uint256).max / RAO_PER_WEI, WstFillCallBuilder__UnitsShort(0, outputAmount));
    uint256 tokenWei = minUnitsOut * RAO_PER_WEI;
    require(tokenWei >= outputAmount, WstFillCallBuilder__UnitsShort(tokenWei, outputAmount));
}
```

Alternatively, avoid multiplication entirely:

```solidity
require(minUnitsOut >= (outputAmount + RAO_PER_WEI - 1) / RAO_PER_WEI);
```

---

---

#### L-37: Protocol fee rounds to zero for dust-sized orders
**Location:** `src/contracts/FullSettlerV2.sol:241`  
**Severity:** Low | **Confidence:** 97%

**Root Cause:**
The protocol intends to charge protocolFeeBps basis points from every nonzero order input and reflect that deduction consistently in both resolution and accounting.

The implementation calculates the fee with integer division. For sufficiently small but nonzero inputs, the result is zero, so orderData.inputAmount remains unchanged and _collectInputTokens credits no fee. The relevant calculation is:

```solidity
uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
orderData.inputAmount -= fee;
```

This permits dust-sized orders to avoid the protocol fee. The resulting loss is limited to fee dust and is normally below transaction costs, so the issue is low severity rather than a material fund-loss vulnerability.

**Impact:**
Orders below the integer fee threshold pay no protocol fee, allowing fee leakage through dust-sized orders. The per-order loss is very small and does not directly enable theft of user funds.

**Exploit Path:**
**Preconditions:** protocolFeeBps must be nonzero, and the order input must be smaller than ceil(10,000 / protocolFeeBps) base units. The user must be able to submit otherwise valid orders and fund the required token transfers.

1. With protocolFeeBps = 30, submit an order whose inputAmount is 1 USDC base unit.

2. _validateOpenOrder accepts the amount because it is nonzero.

3. resolveFor and the corresponding openFor accounting compute (1 * 30) / 10,000 = 0.

4. The order is credited without a protocol fee, creating fee leakage for that dust order.

**Additional context:**

- Also affects: `FullSettlerV2:_collectInputTokens`.
- Also impacts: Micro-orders can be opened and settled without paying the configured origin fee. The protocol loses sub-base-unit fee revenue per affected order, with practical impact limited by transaction costs.

**Recommendation:**
Reject an order whenever the configured fee is nonzero but rounds to zero:

```solidity
uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
require(fee != 0, FullSettler__InvalidAmount());
orderData.inputAmount -= fee;
```

Alternatively, impose a minimum input amount calculated from protocolFeeBps and apply the same check in both validation and fee accounting.

---

---

#### L-38: Open validation permits zero recipients rejected by the fill path
**Location:** `FullSettlerV2:_validateDestination:835-844`  
**Severity:** Low | **Confidence:** 98%

**Root Cause:**
The intended behavior is that every order accepted by `open` has a recipient compatible with the destination execution path. Ordinary EVM fills require a nonzero payable recipient, so such orders should be rejected before taking custody of the user's tokens.

The current validation deliberately accepts zero:

```solidity
function _validateDestination(bytes32 destination) internal pure {
    if (destination == bytes32(0)) return;
    require(destination == destination.toAddress().toBytes32(),
        FullSettler__NonCanonicalRecipient());
}
```

For an ordinary order, the destination path converts the zero bytes32 value to address(0) and `_requireEvmRecipient` reverts. This creates an accepted but unfillable order that remains deposited until the refund deadline.

**Impact:**
A user can lock their own escrow in an unfillable order until the refund deadline. Solvers cannot successfully fill the order and may waste gas attempting to do so.

**Exploit Path:**
**Preconditions:** A user submits an otherwise valid ordinary EVM order whose canonical `recipient` is `bytes32(0)`. No Subtensor-specific operation handles the recipient as a substrate coldkey.

1. A user opens a normal cross-chain order with `recipient = bytes32(0)` and empty `subtensorData`; all other validation succeeds.

2. The settler pulls the input tokens, records `orderStatus[orderId] = Deposited`, and emits the order.

3. A solver calls `fill` with the emitted origin data; `recipient.toAddress()` returns address(0).

4. `_requireEvmRecipient` reverts, so the order cannot be filled and remains refundable only after its deadline.

**Additional context:**

- Also impacts: A user can create an otherwise valid ordinary EVM order with a zero recipient, causing deterministic fill failure and temporary escrow lock. The issue is user-triggered and does not directly expose other users' funds.

**Recommendation:**
Reject zero recipients for ordinary EVM orders in `_validateOpenOrder`:

```solidity
if (inputOrderData.subtensorData.length == 0) {
    require(inputOrderData.recipient != bytes32(0), FullSettler__InvalidRecipient());
}
_validateDestination(inputOrderData.recipient);
```

Alternatively, make `_validateDestination` reject zero universally if no supported route requires zero as a recipient.

---

---

#### L-39: Gamma mint helper strands the existential-deposit remainder
**Location:** `TaoGammaMintHelper:mintTaoAndTransfer:59-68`  
**Severity:** Low | **Confidence:** 95%

**Root Cause:**
The intended behavior is for the native value paid for a gamma mint either to be consumed by the mint operation or returned to the party that funded the operation. The helper currently accepts the full payment but delegates to a library that intentionally permits a small under-debit for the Substrate existential deposit.

The helper does not reconcile that under-debit:

```solidity
require(msg.value == uint256(amountRao) * 1e9, TaoGammaMintHelper__InvalidValue());
delta = GammaMintLib.mintTaoAndTransfer(
    i_poolHotkey, netuid, amountRao, minOut, depositHotkey, recipientColdkey
);
```

`GammaMintLib._mintTao` validates the difference but does not return it. The successful gamma transfer therefore leaves the difference as native balance held by the helper. Since recovery is restricted to the owner, the solver has no protocol-level refund path.

**Impact:**
A successful gamma mint can leave up to 500 rao worth of solver-funded TAO in the helper. The balance is not returned to the solver or credited to the recipient and can only be recovered through the owner-controlled recovery path.

**Exploit Path:**
**Preconditions:** A gamma mint is successfully executed and the gamma precompile debits less than the requested native amount within GammaMintLib's 500-rao tolerance.

1. A solver fills a gamma order, causing TaoFullSettlerV2 to send amountRao * 1e9 wei to TaoGammaMintHelper.

2. The helper calls GammaMintLib, which requests the gamma mint for amountRao.

3. The precompile debits requested - 500 rao, or another permitted amount, and the library accepts the result.

4. Gamma is transferred successfully, but the remaining native TAO stays in the helper and is recoverable only by its owner.

**Recommendation:**
before:
    function mintTaoAndTransfer(
        uint16 netuid,
        uint64 amountRao,
        uint64 minOut,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) external payable nonReentrant returns (uint256 delta) {
        require(msg.sender == settler, TaoGammaMintHelper__OnlySettler());
        require(msg.value == uint256(amountRao) * 1e9, TaoGammaMintHelper__InvalidValue());
        delta =
            GammaMintLib.mintTaoAndTransfer(i_poolHotkey, netuid, amountRao, minOut, depositHotkey, recipientColdkey);
    }

after:
    function mintTaoAndTransfer(
        uint16 netuid,
        uint64 amountRao,
        uint64 minOut,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) external payable nonReentrant returns (uint256 delta) {
        require(msg.sender == settler, TaoGammaMintHelper__OnlySettler());
        require(msg.value == uint256(amountRao) * 1e9, TaoGammaMintHelper__InvalidValue());
        uint256 beforeBal = address(this).balance - msg.value;
        delta =
            GammaMintLib.mintTaoAndTransfer(i_poolHotkey, netuid, amountRao, minOut, depositHotkey, recipientColdkey);
        uint256 residual = address(this).balance - beforeBal;
        if (residual != 0) {
            (bool ok,) = payable(msg.sender).call{value: residual}("");
            require(ok);
        }
    }

---

---

#### L-40: False-success ERC-20 transfer marks an undelivered fill and releases escrow
**Location:** `FullSettlerV2:_settleSameChain`  
**Severity:** Low | **Confidence:** 90%

**Root Cause:**
The solver enters through fill(), which calls _executeFill(order, solver, recipientAddress, fillData.swapData). In the direct-transfer branch, IERC20(order.outputToken).safeTransferFrom(solver, recipientAddress, order.outputAmount) trusts the token call's successful return without checking the recipient balance. A deceptive token can therefore leave the delivered output at zero while execution continues to _settleSameChain(order, fillData.payTo). That settlement decrements the escrow accounting and executes IERC20(order.inputToken).safeTransfer(payTo_, order.inputAmount), while the fill record has already been written and the user cannot use the normal unfilled-order refund path.

**Impact:**
After a deceptive output token reports successful transfer without delivering tokens, the same-chain settlement releases the user's escrowed input amount to payTo_ and the fill remains recorded. The user loses the normal unfilled-order refund path while receiving no promised output token.

**Exploit Path:**
**Preconditions:** An authorized solver must call fill with a FillData value whose swapData is empty, and the order must use an outputToken whose transferFrom returns success without delivering tokens.

1. The attacker supplies an outputToken whose transferFrom implementation returns success without changing balances. There is no arithmetic truncation, wrap, or wrong-magnitude external conversion at this cause site; the degenerate result is a stale/zero delivered amount despite the non-reverting transfer call. SafeERC20 accepts the call result and does not verify the recipient balance.
Cause: IERC20(order.outputToken).safeTransferFrom(solver, recipientAddress, order.outputAmount);
Sink: require(orderStatus[orderId] == OrderStatus.Deposited, FullSettler__InvalidOrderStatus());
Precondition: An authorized solver must call fill with a FillData value whose swapData is empty, and the order must use an outputToken whose transferFrom returns success without delivering tokens.

**Recommendation:**
before:
    function _executeFill(
        OrderData memory order,
        address solver,
        address recipientAddress,
        bytes memory fillerData
    ) internal virtual {
        require(order.deliveryBeneficiary == bytes32(0), FullSettler__InvalidCall());
        _requireEvmRecipient(recipientAddress);
        if (fillerData.length > 0) {
            require(msg.value == 0, FullSettler__InvalidAmount());
            _swapTokens(order, solver, recipientAddress, fillerData);
        } else {
            bool isNativeOutput = order.outputToken == NATIVE_TOKEN;
            bool isWethOutput = order.outputToken == address(i_WETH);
            if (msg.value > 0) {
                require(msg.value == order.outputAmount, FullSettler__InvalidAmount());
                require(isNativeOutput || isWethOutput, FullSettler__InvalidCall());
                if (isNativeOutput) {
                    (bool success,) = payable(recipientAddress).call{value: msg.value}("");
                    require(success, FullSettler__TransferFailed());
                } else {
                    i_WETH.deposit{value: msg.value}();
                    IERC20(address(i_WETH)).safeTransfer(recipientAddress, msg.value);
                }
            } else if (isNativeOutput) {
                IERC20(address(i_WETH)).safeTransferFrom(solver, address(this), order.outputAmount);
                i_WETH.withdraw(order.outputAmount);
                (bool success,) = payable(recipientAddress).call{value: order.outputAmount}("");
                require(success, FullSettler__TransferFailed());
            } else {
                // Transfer tokens from solver to recipient
                // TODO: This might be problematic for tokens with fees on transfer. Must be discussed with business.
                IERC20(order.outputToken).safeTransferFrom(solver, recipientAddress, order.outputAmount);
            }
        }
    }

after:
    function _executeFill(
        OrderData memory order,
        address solver,
        address recipientAddress,
        bytes memory fillerData
    ) internal virtual {
        require(order.deliveryBeneficiary == bytes32(0), FullSettler__InvalidCall());
        _requireEvmRecipient(recipientAddress);
        if (fillerData.length > 0) {
            require(msg.value == 0, FullSettler__InvalidAmount());
            _swapTokens(order, solver, recipientAddress, fillerData);
        } else {
            bool isNativeOutput = order.outputToken == NATIVE_TOKEN;
            bool isWethOutput = order.outputToken == address(i_WETH);
            if (msg.value > 0) {
                require(msg.value == order.outputAmount, FullSettler__InvalidAmount());
                require(isNativeOutput || isWethOutput, FullSettler__InvalidCall());
                if (isNativeOutput) {
                    (bool success,) = payable(recipientAddress).call{value: msg.value}("");
                    require(success, FullSettler__TransferFailed());
                } else {
                    i_WETH.deposit{value: msg.value}();
                    IERC20(address(i_WETH)).safeTransfer(recipientAddress, msg.value);
                }
            } else if (isNativeOutput) {
                IERC20(address(i_WETH)).safeTransferFrom(solver, address(this), order.outputAmount);
                i_WETH.withdraw(order.outputAmount);
                (bool success,) = payable(recipientAddress).call{value: order.outputAmount}("");
                require(success, FullSettler__TransferFailed());
            } else {
                uint256 recipientBalanceBefore = IERC20(order.outputToken).balanceOf(recipientAddress);
                IERC20(order.outputToken).safeTransferFrom(solver, recipientAddress, order.outputAmount);
                uint256 recipientBalanceAfter = IERC20(order.outputToken).balanceOf(recipientAddress);
                require(
                    recipientBalanceAfter >= recipientBalanceBefore &&
                        recipientBalanceAfter - recipientBalanceBefore == order.outputAmount,
                    FullSettler__TransferFailed()
                );
            }
        }
    }

---

---

#### L-41: Canonical self-recipient permits successful fills with trapped ERC-20 output
**Location:** `FullSettlerV2:_executeFill:620-665`  
**Severity:** Low | **Confidence:** 96%

**Root Cause:**
The intended behavior is that the committed destination recipient receives the output specified by the order, while the settler acts only as the settlement intermediary. A recipient equal to the settler should therefore be invalid unless the contract has an explicit, user-accessible custody mechanism.

The actual validation checks only canonical bytes32 encoding and zero exclusion. `_executeFill` then performs a direct ERC-20 `safeTransferFrom` to the decoded recipient without excluding `address(this)`. Consequently, a canonical self-recipient causes the solver's output to be transferred into the settler while the fill succeeds.

This is a real trapped-funds path, but it depends on the user intentionally or mistakenly selecting the settler address. Under the applicable severity model it is a low-impact user-input failure rather than an attacker-controlled theft vector.

**Impact:**
An order whose recipient is the destination settler can be filled successfully while the user receives no ERC-20 output. The solver's output is transferred into the settler's balance, and the shown FullSettlerV2 code provides no ordinary user withdrawal path for that token. The scenario requires a user to commit the settler address as recipient, so the impact is limited to user-error cases.

**Exploit Path:**
**Preconditions:** A user must commit the canonical destination settler address as the order recipient, and a solver with SOLVER_ROLE must fill an ERC-20-output order before its deadline.

1. Open an order with `recipient` equal to `bytes32(uint256(uint160(address(destinationSettler))))` and an ERC-20 output token.

2. `_validateDestination` accepts the recipient because its bytes32 encoding is canonical.

3. A solver calls `fill`; `_requireEvmRecipient` accepts the nonzero recipient and `safeTransferFrom` sends `outputAmount` to the settler itself.

4. The fill record is retained and settlement can proceed, while the user receives no output and has no normal withdrawal path for the trapped tokens.

**Recommendation:**
Reject self-recipient values during origin validation:

```solidity
function _validateDestination(bytes32 destination) internal view {
    if (destination == bytes32(0)) return;
    require(destination == destination.toAddress().toBytes32(), FullSettler__NonCanonicalRecipient());
    require(destination != address(this).toBytes32(), FullSettlerV2__InvalidRecipient());
}
```

Also retain a destination-side defense in `_requireEvmRecipient`:

```solidity
require(recipient != address(0) && recipient != address(this), FullSettler__InvalidRecipient());
```

---

---

#### L-42: Gamma routes retain unaccounted sub-rao and existential-deposit dust
**Location:** `TaoAlphaSwapV2:_mintGammaWithTao:1060-1085`  
**Severity:** Low | **Confidence:** 94%

**Root Cause:**
The intended behavior is for a gamma swap to deduct the configured protocol fee and use the remaining native amount to mint gamma. Any native value not used for the mint should either be returned to the payer or be explicitly included in the protocol fee accounting.

The actual implementation first computes the fee, then floors the post-fee native amount to whole rao in `_mintGammaWithTao`. `GammaMintLib._mintTao` also accepts a debit below the requested amount by up to the existential-deposit tolerance. Neither residual is returned or added to the reported fee:

```solidity
(nativeNet, fee) = _takeFee(nativeGross);
amountOut = _mintGammaWithTao(s, nativeNet);
uint256 amountRao = taoWei / 1e9;
return GammaMintLib.mintTaoAndTransfer(..., amountRao, ...);
```

The residual remains in the swap contract and is withdrawable through `claimFee` as native value. Consequently, users pay more than the stated basis-point fee without receiving corresponding gamma.

**Impact:**
Users can lose a small amount of native value beyond the stated protocol fee on each TAO-funded gamma swap. The loss is bounded per operation but can accumulate across normal swap volume.

**Exploit Path:**
**Preconditions:** A user executes a TAO-funded gamma route with a post-fee amount containing sub-rao dust or a permitted precompile under-debit. The contract later has its native balance withdrawn through claimFee(NATIVE_TOKEN, ...).

1. A user calls a native-input gamma route with a gross amount whose post-fee value is not divisible by 1e9.

2. `_takeFee` reports only the configured fee and `_mintGammaWithTao` truncates the remaining value to whole rao.

3. `GammaMintLib._mintTao` measures a debit that may be up to 500 rao below the requested whole-rao amount and accepts it.

4. The unspent value remains in TaoAlphaSwapV2 and can be withdrawn by `claimFee(NATIVE_TOKEN, ...)`.

**Additional context:**

- The alpha-out staking path truncates the native amount to whole rao before calling the staking precompile, leaving the fractional-rao remainder in the swap contract.
- Also affects: `TaoAlphaSwapV2:_erc20ForAlpha`.
- Also impacts: Each successful native-to-alpha route can retain up to 999,999,999 wei beyond the configured fee and the amount converted into stake. The loss is bounded dust per swap, so the appropriate severity is Low.

**Recommendation:**
Refund the measured residual to the payer after the mint, including both sub-rao dust and any permitted under-debit:

```solidity
uint256 before = address(this).balance;
uint256 delta = _mintGammaWithTao(s, nativeNet);
uint256 residual = address(this).balance - before;
if (residual != 0) {
    (bool ok,) = payable(_payer()).call{value: residual}("");
    require(ok, TaoAlphaSwapV2__TransferFailed());
}
```

Alternatively, return the exact consumed amount from the mint helper and add `nativeNet - consumed` to the explicitly reported fee instead of leaving it unaccounted.

---

---

*This report reflects the scoped codebase at `/Users/asen/ai-audit-repos/PAG/tao-intents-v2-3f87341-scope`*
