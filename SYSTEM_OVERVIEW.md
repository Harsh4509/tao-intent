# TAO Intents System Overview

> **Audience**: Security auditors
> **Version**: Current codebase as of 2026-04-15

---

## 1. Purpose

TAO Intents is a cross-chain intent settlement protocol enabling token swaps between **Ethereum** and **Bittensor EVM** (chain ID 964). Users express desired token swaps as "intents" (ERC-7683 orders), and a solver fulfills them on the destination chain. Settlement and solver repayment happen on a designated settlement chain via merkle-root-based batching.

---

## 2. Trust Model & Centralization

The current deployment is **heavily centralized** around the Tensora group. Auditors should evaluate the system under these trust assumptions:

| Role                                                            | Entity                            | Authority                                                                                                                                               |
| --------------------------------------------------------------- | --------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Root proposer** (`PROPOSER_ROLE` on `RootSettler`)            | Tensora                           | Proposes merkle root bundles containing solver repayment data                                                                                           |
| **Dispute resolver** (`DISPUTE_RESOLVER_ROLE` on `RootSettler`) | Tensora                           | Resolves disputes; can slash bonds and impose a corrected root                                                                                          |
| **Refund initiator** (`REFUNDER_ROLE` on `FullSettler`)         | Tensora                           | Refunds escrowed USDC to users for unfilled orders (requires off-chain verification that the order was not filled)                                      |
| **Bridger** (`BRIDGER_ROLE` on `FullSettler`)                   | Tensora                           | Bridges escrowed USDC + fees from origin chain to settlement chain                                                                                      |
| **Solver** (`SOLVER_ROLE` on `FullSettler`)                     | Tensora (single solver for now)   | Fills intents on the destination chain and claims repayment via merkle proofs                                                                           |
| **Pause authority** (`PAUSER_ROLE` on all contracts)            | Tensora (fast key: EOA or 2-of-3) | Can **pause** critical operations on FullSettler, RootSettler, and TaoAlphaSwap. Cannot unpause                                                         |
| **Unpause authority** (`DEFAULT_ADMIN_ROLE`)                    | Tensora                           | Can **unpause**; also holds `PAUSER_ROLE` from construction, and is the role admin for `PAUSER_ROLE`                                                    |
| **Fee claimer** (`FEE_CLAIMER_ROLE` on `RootSettler` / `TaoAlphaSwap`) | Tensora                    | Withdraws protocol fees via `RootSettler.withdrawFees` and `TaoAlphaSwap.claimFee`. Not constructor-granted; `feeClaimer` in `chains.json` starts at `0x0` |
| **Configuration authority**                                     | Tensora (admin on both contracts) | Sets liveness, bond amount, protocol fees, swap router, destination settlers, supported chains, LZ compose gas limit, per-chain settlers on RootSettler |

### Key Separation Strategy

While all roles are currently held by the Tensora group, the system is designed with **role separation via `AccessControl`** so that each operational function can be assigned to a **distinct key**. The intent is that backend services and CI pipelines each operate with their own dedicated key, scoped to only the role they need:

| Operational Context              | Dedicated Key            | Role                    | Key Scope                                                                                   |
| -------------------------------- | ------------------------ | ----------------------- | ------------------------------------------------------------------------------------------- |
| Backend: bridging service        | Bridger key              | `BRIDGER_ROLE`          | Can only bridge escrowed funds to settlement chain — cannot refund, pause, or propose roots |
| Backend/CI: root bundle proposer | Proposer key             | `PROPOSER_ROLE`         | Can only propose roots on settlement chain                                                  |
| Backend/CI: dispute resolution   | Dispute resolver key     | `DISPUTE_RESOLVER_ROLE` | Can only resolve disputes on settlement chain                                               |
| Backend: refund service          | Refund key               | `REFUNDER_ROLE`         | Can only issue refunds for unfilled orders on origin chains                                 |
| Incident response: pause key     | Pauser key               | `PAUSER_ROLE`           | Can only pause; cannot unpause, refund, bridge, or propose roots                            |
| On-chain: LayerZero endpoint     | LZ endpoint address      | (immutable check)       | Can only call `lzCompose` on `RootSettler`                                                  |
| On-chain: same-chain settler     | Settler contract address | `FUNDS_RECEIVED_CALLER` | Can only call `fundsReceived` on `RootSettler`                                              |

All dedicated roles are now defined in the contracts. The `DEFAULT_ADMIN_ROLE` retains authority over configuration functions (setLiveness, setBond, setRouter, etc.), treasury withdrawals, and `unpause()`.

**Asymmetric pause / unpause**: In production `DEFAULT_ADMIN_ROLE` is a large multisig. Gathering that many signatures during a live incident is too slow, so in practice the protocol could not be paused when it mattered. `PAUSER_ROLE` exists so that a fast key — an EOA or a low-threshold multisig (e.g. 2-of-3) — can call `pause()` immediately. `unpause()` is deliberately **not** granted to it and stays on `DEFAULT_ADMIN_ROLE`: a compromised pauser key can cause downtime, but can never resume a broken system mid-exploit, and recovery always requires the admin multisig. `DEFAULT_ADMIN_ROLE` also remains the role admin for `PAUSER_ROLE`, so a compromised pauser is cut off with a single `revokeRole(PAUSER_ROLE, badKey)`. The constructors grant `PAUSER_ROLE` to `defaultAdmin`, so the role is strictly additive — no deployment can end up unable to pause, and the admin loses no power.

**Blast radius containment**: If a single key is compromised, the attacker gains access only to the functions gated by that key's role — not the entire protocol. For example, a compromised bridger key can trigger bridging of escrowed funds (which flow to the RootSettler anyway) but cannot propose fraudulent roots, refund orders, or change protocol configuration. A compromised proposer key cannot touch escrowed funds on origin chains or issue refunds. A compromised pauser key can only halt the protocol: it cannot move funds, unpause, or change configuration, and the worst case is downtime until the admin multisig unpauses and revokes it. No single key compromise should affect the whole integrity of the protocol.

**Note**: The `DEFAULT_ADMIN_ROLE` on each contract (which can grant/revoke roles) will be held by a multisig or hardware wallet, separate from the routine backend operation keys. `PAUSER_ROLE` is the intentional exception to that separation: it is meant to sit on a hot, fast-reacting key precisely because pausing must not wait on multisig quorum. The `pauser` entry in `script/config/chains.json` currently points at the same address as `defaultAdmin` (a functional placeholder) and must be repointed to a dedicated low-threshold multisig — see **Operational Role Grants** in `ProductionDeploy.md`.

---

## 3. Architecture Overview

The system operates in three phases, illustrated below.

### 3.1 Intent Creation

User creates an intent on the origin chain; solver monitors events and fills on the destination chain.

![Intent Creation](Intent_Creation.png)

### 3.2 Liquidity Rebalancing

After intents are filled, the bridger collects escrowed USDC from origin chains and bridges it to the settlement chain (RootSettler) so solvers can be repaid and start rebalancing liquidity.

![Liquidity Rebalancing](Liquidity_Rebalancing.png)

### 3.3 Solver Repayments & Disputes

The proposer posts a merkle root bundle on the settlement chain. After the challenge period, solvers claim repayment with merkle proofs. Anyone can dispute during the challenge window; the admin resolves disputes.

![Solver Repayments](Solver_Repayments.png)

### 3.4 Contract Hierarchy

```
FullSettler (abstract)
├── LayerZeroFullSettler        — Bridges via Stargate/LayerZero with lzCompose callback
│   └── TaoFullSettler          — Adds Bittensor subnet staking (addStake/transferStake/removeStake)
└── SettlementChainFullSettler  — Same-chain: direct USDC transfer + fundsReceived() call

RootSettler                     — Settlement chain contract; merkle root bundles, disputes, claims

BatchExecutor                   — EIP-7702 smart account for atomic approve+open in one tx
```

---

## 4. Intent Lifecycle

### 4.1 Opening an Intent (Origin Chain)

1. **User calls `FullSettler.open()`** with an `OnchainCrossChainOrder` containing `InputOrderData`.
2. **Token collection**:
   - If `inputTokenToSwapFrom` is set (non-zero address or `NATIVE_TOKEN`): the user's token is swapped to USDC via Uniswap V3 (`_swapOnRouter` using `exactInputSingle`). The `inputAmount` field acts as `amountOutMinimum` (slippage protection).
   - If `inputTokenToSwapFrom` is zero: USDC is transferred directly from the user. **Currently, `inputToken` is enforced to be USDC** (see `_validateOpenOrder`).
   - **TaoFullSettler override**: If `subtensorData.operationType == AlphaStake` **and** the destination chain matches `i_subtensorChainId`, subnet tokens are unstaked via `transferStakeFrom` + `removeStake`, converted to wTAO, then swapped to USDC. The stake source is always `msg.sender`. The contract resolves its own coldkey via `IAddressMappingPrecompile` before calling `transferStakeFrom` and `removeStake`.
3. **Protocol fee deduction**: If `protocolFeeBps > 0`, a fee is deducted from `inputAmount` and tracked in `balanceInFees`. If the user set `maxProtocolFeeBps` in their order (any value other than `type(uint16).max`), the contract enforces `protocolFeeBps <= maxProtocolFeeBps` — reverting if the current fee exceeds the user's cap.
4. **Escrow**: The net USDC amount (after fee) is added to `balanceEscrowed`.
5. **Order ID**: A global `orderNonce` is incremented and assigned to the order's `nonce` field. The order ID is then computed as `keccak256(abi.encode(OrderData))` — the nonce ensures uniqueness even for otherwise-identical orders.
6. **Recipient validation**: The `recipient` bytes32 is decoded to an address and validated as non-zero (canonical encoding enforced).
7. **Status**: Set to `Deposited`. Emits `Open` event with the resolved order.

### 4.2 Filling an Intent (Destination Chain)

1. **Solver calls `FullSettler.fill()`** with the `orderId`, encoded `OrderData`, and optional `fillerData`.
2. **Validations**: Correct chain, matching orderId, fill deadline not passed, not already filled.
3. **Fill record**: `fillRecords[orderId]` is set to `hash(solver, timestamp)` — prevents double-fills.
4. **Token delivery** (`_executeFill`):
   - **No fillerData**: Solver transfers output tokens directly to the recipient. Handles native tokens (ETH/TAO), WETH/WTAO, and ERC-20s.
   - **With fillerData (swap)**: Solver provides `SwapData`; tokens are swapped via Uniswap V3 `exactOutputSingle` and delivered to the recipient. Leftover input is refunded to `swapData.refundAddress`.
   - **TaoFullSettler staking fill**: If `operationType == AlphaStake`, solver provides TAO (or swaps to wTAO), then the contract calls `addStake` + `transferStake`.
   - **TaoFullSettler TransferTao fill**: If `operationType == TransferTao`, solver provides native TAO and the settler calls balance-transfer precompile `0x800` to credit `recipientColdkey`.
   - **TaoFullSettler GammaMint fill**: If `operationType == GammaMint`, solver provides native TAO and the settler forwards to `TaoGammaMintHelper`, which calls gamma precompile `0x814` (`mintGamma` into the helper’s pool-hotkey deposit, then `transferGamma` into the recipient deposit), measuring the deposit delta.

### 4.3 Bridging to Settlement Chain

1. **Admin (bridger) calls `sendFundsToSettlementChain()`** with `bundleId`, `paymentAmount`, and `feeAmount`.
2. Validates that `balanceEscrowed >= paymentAmount` and `balanceInFees >= feeAmount`.
3. Calls `_bridgeFundsToSettlementChain()` (bridge-specific):
   - **LayerZeroFullSettler**: Sends USDC via Stargate with a compose message `(chainId, bundleId, timestamp, paymentAmount, feeAmount)`. On arrival, `RootSettler.lzCompose()` is called by the LayerZero endpoint. Stargate fee refunds are sent to the caller of `sendFundsToSettlementChain` (not the settler contract). Router and Stargate approvals are cleared to zero after use.
   - **SettlementChainFullSettler**: Direct `safeTransfer` to `RootSettler` + `fundsReceived()` call.
4. On success, `balanceEscrowed` and `balanceInFees` are decremented.

### 4.4 Fund Accounting on RootSettler

When funds arrive (via `fundsReceived()` or `lzCompose()`), `_recordIncomingFunds()`. The `lzCompose` path extracts `composeFrom` from the OFT compose message and validates it against the registered `chainSettlers[fromChain]`, ensuring only known FullSettler contracts on each origin chain can credit funds:

- If `actualReceived >= expected`: full `paymentAmount` credited to `totalAvailablePayment`; excess goes to `totalAvailableFees`.
- If `actualReceived < expected`: the shortfall must be absorbable by the fee portion (`shortfall <= expectedFeeAmount`), otherwise reverts. Payment is always credited in full; fees absorb bridge slippage.

### 4.5 Root Bundle Proposal & Challenge (Settlement Chain)

1. **Admin calls `proposeRootBundle()`**: Submits a merkle `repaymentRoot` (and `slowRelayRoot`), block number ranges for each supported chain, and stakes a bond (default 1000 USDC, min 650 USDC).
2. **Challenge period**: `liveness` seconds (default 7200 = 2 hours, minimum 10 minutes). During this window:
   - **Anyone** can call `createDisputeRootBundle()` by staking a bond and proposing an alternative root bundle. The dispute root must differ from the original root (`repaymentRoot`) — duplicate dispute roots are rejected.
3. **After challenge period**: If no dispute, the bundle is finalized. Previous proposer's bond is returned when the next bundle is proposed.

### 4.6 Dispute Resolution

When a dispute exists (`IN_DISPUTE` status), **only the admin** calls `resolveDispute(correctBundle)`:

| Scenario                                  | Outcome                                                                                                                  | Bond handling                                                            |
| ----------------------------------------- | ------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------ |
| `correctBundle.repaymentRoot == original` | `DISPUTE_LOST` — original wins                                                                                           | Disputer's bond stays in `currentBondAmount` (returned on next proposal) |
| `correctBundle.repaymentRoot == dispute`  | `DISPUTE_WON` — dispute bundle replaces original, `challengePeriodEndTimestamp` set to 0 (immediately claimable)         | Original proposer's bond portion stays in `currentBondAmount`            |
| Neither matches                           | `BOTH_WRONG` — both bonds slashed to treasury; admin's corrected bundle installed with `challengePeriodEndTimestamp = 0` | Both bonds → `treasuryAmount`                                            |

**Note on DISPUTE_LOST/DISPUTE_WON bond handling**: In both cases, `currentBondAmount` (which includes both bonds after `createDisputeRootBundle` adds to it) is returned to the **next** proposer cycle. The losing party's bond is not explicitly slashed to treasury — it is returned alongside the winner's bond to the next proposer. Only in `BOTH_WRONG` are bonds explicitly moved to `treasuryAmount`.

**Bond withdrawal (`withdrawFunds`)**: Under normal operation, the previous proposer's bond is automatically returned when the **next** `proposeRootBundle()` is called — this is the standard bond lifecycle. `withdrawFunds()` exists as an **edge-case escape hatch** for situations where no new root is proposed (e.g., protocol wind-down) or the proposer is **USDC-blacklisted** (Circle blacklist). In the blacklist case, the admin (`DEFAULT_ADMIN_ROLE`) can call `withdrawFunds()` with an override — the function verifies the proposer is blacklisted via `IBlacklistable.isBlacklisted()` before allowing the redirect to a different recipient. This prevents bond funds from being permanently locked.

### 4.7 Solver Claim (Settlement Chain)

1. **Anyone calls `claim()`** with `amount`, `bundleId`, `recipient` (solver address), and a merkle `proof`.
2. Validates: challenge period ended, not in dispute, not already claimed for this `(bundleId, recipient)`.
3. Merkle leaf: `keccak256(abi.encodePacked(recipient, tokenId, amount))` where `tokenId` is `i_bondToken` converted to bytes32 (computed via assembly). This includes the token address in the leaf to support multi-token claims in future versions.
4. Verifies proof against `repaymentRoot`, then transfers `amount` from `totalAvailablePayment`.

### 4.8 Refund (Origin Chain)

1. **Refunder calls `refund(orderData)`** after `fillDeadline` has passed.
2. The refunder must verify off-chain that the order was **not filled** on the destination chain.
3. Decrements `balanceEscrowed` and `balanceInFees`.
4. Pays `inputAmount + feeAmount` in the escrow token (USDC) to `refundTo`. The address was committed at `open` and is part of `orderId`. `open` rejects `address(0)` and the settler. A transfer to the settler would not move the USDC, and a transfer to `address(0)` cannot succeed. If `refundTo` is USDC-blacklisted and `user` is not, the payment goes to `user`. If both are blacklisted, the transfer reverts and the order stays `Deposited`. A USDC that has no `isBlacklisted` is treated as not blacklisted.

---

## 5. Supported Chains & Token Constraints

- **Supported chains**: Ethereum (chain ID 1) and Bittensor EVM (chain ID 964), configured in `RootSettler.supportedChains`.
- **Input token**: Currently enforced as **USDC only** (`_validateOpenOrder` requires `inputToken == i_usdcAddress`).
- **Swap-to-USDC on open**: Users can provide any token (including native ETH/TAO or ERC-20s) via the `inputTokenToSwapFrom` field — it gets swapped to USDC through Uniswap V3 before escrow.
- **Output token**: Any token supported by the solver on the destination chain (ERC-20, native, WETH/WTAO, or subnet stake positions).
- **Settlement token**: USDC throughout the settlement layer (bonds, claims, escrow, fees).

---

## 6. Bittensor Subnet Token Support

The `TaoFullSettler` extends `LayerZeroFullSettler` with Bittensor staking precompile integration (`0x0000000000000000000000000000000000000805`):

### 6.1 Subnet Tokens as Input (Unstaking)

When a user wants to swap subnet tokens → some output:

1. The contract resolves its own coldkey via `IAddressMappingPrecompile.getAssociatedBittensorAccount(address(this))`.
2. `transferStakeFrom(msg.sender, contractColdkey, hotkey, netuid, netuid, amount)` — transfers stake ownership from the user (`msg.sender`) to the contract's identity. The unstaked balance delta is measured to determine the actual TAO received.
3. `removeStake(hotkey, amount, netuid)` — unstakes, receiving native TAO.
4. TAO is wrapped to wTAO, then swapped to USDC via Uniswap V3.

**Dependency**: This flow requires the `transferStakeFrom` precompile, which depends on [subtensor PR #2478](https://github.com/opentensor/subtensor/pull/2478).

### 6.2 Subnet Tokens as Output (Staking)

When a solver fills an intent whose output is a subnet stake position:

1. Solver provides TAO (native or via swap to wTAO → unwrap).
2. `addStake(delegatorHotkey, amount, netuid)` — stakes TAO on the specified subnet.
3. `transferStake(recipientColdkey, delegatorHotkey, netuid, netuid, amount)` — transfers the stake to the recipient.

### 6.3 SubtensorData structure

See [docs/subtensor-data-migration.md](docs/subtensor-data-migration.md) for solver/quoter migration details.

```solidity
enum SubtensorOperation { None, AlphaStake, TransferTao, GammaMint }

struct SubtensorData {
    SubtensorOperation operationType;
    uint32 netuid;
    bytes32 delegatorHotkey;
    bytes32 recipientColdkey; // stake owner, TransferTao payout, or gamma deposit owner
    uint256 amount;
}
```

- **AlphaStake (1)**: stake-as-input / stake-as-output (precompile `0x805`).
- **TransferTao (2)**: native TAO → Substrate free balance via balance-transfer precompile `0x800`.
- **GammaMint (3)**: native TAO → helper pool-hotkey deposit via `mintGamma`, then `transferGamma` into the recipient deposit at precompile `0x814`. `delegatorHotkey` is the deposit hotkey.
- **`amount`**: slippage protection for AlphaStake / GammaMint fills (minimum alpha or gamma delta).
- **`refundTo`**: `address` on `InputOrderData` and `OrderData`, not inside this blob. `open` rejects `address(0)` and the settler. `refund` pays that address, or `user` when only `refundTo` is USDC-blacklisted. `recipientColdkey` is the destination stake owner, the `TransferTao` payout, or the gamma deposit owner.

---

## 7. BatchExecutor (EIP-7702)

`BatchExecutor` enables users to perform `approve + open` atomically in a single transaction using EIP-7702 delegation:

1. The contract is deployed once at a fixed address.
2. User signs a type-4 (0x04) authorization delegating their EOA to this contract.
3. A relayer (or the user) calls `executeBatch()` with:
   - An array of `Call` structs (target, value, calldata)
   - A nonce (replay protection, per-EOA)
   - A deadline (expiry)
   - An ECDSA signature over the batch digest
4. Domain separation: `"BatchExecutor:" || chainId || executorAddress || account || nonce || deadline || keccak256(encodedCalls)`

---

## 8. Key Data Structures

### InputOrderData (user-facing, at open time)

| Field                   | Type      | Description                                                                                                                  |
| ----------------------- | --------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `user`                  | `address` | Must equal `msg.sender`                                                                                                      |
| `inputTokenToSwapFrom`  | `address` | Token to swap from (zero = direct USDC, `NATIVE_TOKEN` = ETH/TAO)                                                            |
| `poolFee`               | `uint24`  | Uniswap V3 pool fee tier for the swap                                                                                        |
| `inputAmountToSwapFrom` | `uint256` | Amount of `inputTokenToSwapFrom` to swap                                                                                     |
| `swapDeadline`          | `uint32`  | Deadline for the swap execution                                                                                              |
| `inputToken`            | `address` | Final input token (must be USDC currently); also serves as `amountOutMinimum` for swaps                                      |
| `inputAmount`           | `uint256` | Minimum USDC expected from swap, or exact amount if direct                                                                   |
| `outputToken`           | `address` | Desired output token on destination chain                                                                                    |
| `outputAmount`          | `uint256` | Desired output amount                                                                                                        |
| `destinationChainId`    | `uint256` | Target chain ID                                                                                                              |
| `recipient`             | `bytes32` | Recipient on destination chain (zero allowed; EVM payout requires non-zero at transfer) |
| `maxProtocolFeeBps`     | `uint16`  | Maximum protocol fee (bps) the user accepts at open time; `type(uint16).max` means no limit                                  |
| `subtensorData`        | `bytes`   | ABI-encoded `SubtensorData` for Subtensor paths, or empty                                                                    |

### OrderData (internal, used for orderId computation and fill verification)

Same as `InputOrderData` minus the swap fields (`inputTokenToSwapFrom`, `poolFee`, `inputAmountToSwapFrom`, `swapDeadline`), plus `fillDeadline`, `originChainId`, `destinationSettler`, `subtensorData`, and `nonce` (from the global `orderNonce` counter).

### SwapData (solver-provided at fill time)

| Field           | Type      | Description                                  |
| --------------- | --------- | -------------------------------------------- |
| `poolFee`       | `uint24`  | Uniswap V3 pool fee for swap                 |
| `inputToken`    | `address` | Token the solver provides for swap           |
| `inputAmount`   | `uint256` | Maximum input the solver is willing to spend |
| `swapDeadline`  | `uint32`  | Deadline for swap execution                  |
| `refundAddress` | `address` | Where leftover input tokens go               |

### RootBundle

| Field                         | Type      | Description                                                         |
| ----------------------------- | --------- | ------------------------------------------------------------------- |
| `repaymentRoot`               | `bytes32` | Merkle root for solver repayment claims                             |
| `slowRelayRoot`               | `bytes32` | Reserved (unused currently)                                         |
| `proposer`                    | `address` | Who proposed this bundle                                            |
| `challengePeriodEndTimestamp` | `uint32`  | When challenge period ends                                          |
| `disputeStatus`               | `Dispute` | NOT_DISPUTED / IN_DISPUTE / DISPUTE_WON / DISPUTE_LOST / BOTH_WRONG |

---

## 9. Access Control Summary

### RootSettler

| Function                  | Access                  | Notes                                                                            |
| ------------------------- | ----------------------- | -------------------------------------------------------------------------------- |
| `proposeRootBundle`       | `PROPOSER_ROLE`         | Stakes bond                                                                      |
| `claim`                   | Permissionless          | Requires valid merkle proof; `whenNotPaused`                                     |
| `createDisputeRootBundle` | Permissionless          | Stakes bond; dispute root must differ from original                              |
| `resolveDispute`          | `DISPUTE_RESOLVER_ROLE` |                                                                                  |
| `withdraw`                | `DEFAULT_ADMIN_ROLE`    | Withdraws slashed bonds from treasury                                            |
| `withdrawFees`            | `FEE_CLAIMER_ROLE`      | Withdraws accumulated fees; not granted in the constructor                       |
| `withdrawFunds`           | Proposer or Admin       | Proposer reclaims bond; admin override only if proposer is USDC-blacklisted      |
| `setLiveness`             | `DEFAULT_ADMIN_ROLE`    | Min 10 minutes                                                                   |
| `setBond`                 | `DEFAULT_ADMIN_ROLE`    | Min 650 USDC                                                                     |
| `setSupportedChains`      | `DEFAULT_ADMIN_ROLE`    |                                                                                  |
| `setChainSettler`         | `DEFAULT_ADMIN_ROLE`    | Registers per-chain FullSettler address for `lzCompose` validation               |
| `pause`                   | `PAUSER_ROLE`           | Freezes claims and other critical operations; held by a fast key                 |
| `unpause`                 | `DEFAULT_ADMIN_ROLE`    | Admin multisig only — the pauser cannot unpause                                  |
| `fundsReceived`           | `FUNDS_RECEIVED_CALLER` | Same-chain settler + self (for lzCompose path)                                   |
| `lzCompose`               | Immutable check         | LayerZero endpoint + trusted compose OApp; validates `composeFrom`               |

### FullSettler (and subclasses)

| Function                     | Access               | Notes                                                            |
| ---------------------------- | -------------------- | ---------------------------------------------------------------- |
| `open`                       | Permissionless       | `msg.sender` must match `inputOrderData.user`                    |
| `fill`                       | `SOLVER_ROLE`        | Only granted solver keys can fill                                |
| `sendFundsToSettlementChain` | `BRIDGER_ROLE`       |                                                                  |
| `refund`                     | `REFUNDER_ROLE`      | After fill deadline; off-chain unfill check. Pays USDC to `refundTo`, or to `user` when only `refundTo` is USDC-blacklisted |
| `pause`                      | `PAUSER_ROLE`        | Fast key (EOA / low-threshold multisig)                          |
| `unpause`                    | `DEFAULT_ADMIN_ROLE` | Admin multisig only — the pauser cannot unpause                  |
| `setDestinationSettler`      | `DEFAULT_ADMIN_ROLE` |                                                                  |
| `setProtocolFeeBps`          | `DEFAULT_ADMIN_ROLE` | Max 10,000 bps (100%)                                            |
| `setRouter`                  | `DEFAULT_ADMIN_ROLE` |                                                                  |
| `setLzComposeGasLimit`       | `DEFAULT_ADMIN_ROLE` | LayerZero settler only                                           |

### TaoAlphaSwap (Bittensor EVM only)

| Function                       | Access               | Notes                                           |
| ------------------------------ | -------------------- | ----------------------------------------------- |
| `swapAlphaForErc20`            | Permissionless       | `whenNotPaused`                                 |
| `swapErc20ForAlpha`            | Permissionless       | `whenNotPaused`                                 |
| `swapErc20ForErc20`            | Permissionless       | `whenNotPaused`                                 |
| `claimFee`                     | `FEE_CLAIMER_ROLE`   | Transfers accumulated fees to `receiver`        |
| `pause`                        | `PAUSER_ROLE`        | Fast key (EOA / low-threshold multisig)         |
| `unpause`                      | `DEFAULT_ADMIN_ROLE` | Admin multisig only — the pauser cannot unpause |
| `setRouter`                    | `DEFAULT_ADMIN_ROLE` |                                                 |
| `setFeeBps` / `setProxyFeeBps` | `DEFAULT_ADMIN_ROLE` | Must be < 10,000 bps                            |
| `setDelegatorHotkey`           | `DEFAULT_ADMIN_ROLE` | Non-zero hotkey required                        |

---

## 10. Fee Structure

1. **Protocol fee** (`protocolFeeBps`): Charged on `open()` as a percentage of `inputAmount`. Deducted before escrow. Tracked in `balanceInFees` per-chain. Returned on `refund()` with the principal, to `refundTo`. **User protection**: Users can set `maxProtocolFeeBps` in their order to cap the fee they accept — the contract reverts if the current fee exceeds their cap. The `resolve()` path also accounts for protocol fees when computing payment amounts.
2. **Bridge fee/slippage** (`i_bridgeFeeBps`): Immutable on `LayerZeroFullSettler`. Accepted slippage when bridging via Stargate. Shortfalls are absorbed by the fee portion on `RootSettler._recordIncomingFunds()`.
3. **Bond** (`bondAmount`): Required for proposing or disputing root bundles. Default 1000 USDC, minimum 650 USDC.

---

## 11. Key Invariants for Auditors

1. **Escrow accounting**: `balanceEscrowed` should equal the sum of all deposited orders' `inputAmount` minus bridged amounts minus refunded amounts.
2. **Fee accounting**: `balanceInFees` should equal accumulated protocol fees minus bridged fees minus refunded fees.
3. **No double-fill**: `fillRecords[orderId]` is set exactly once per order. Once set, fill reverts.
4. **No double-claim**: `claims[bundleId][recipient]` prevents re-claiming within the same bundle.
5. **No double-refund**: `orderStatus` transitions from `Deposited` → `Refunded` and cannot go back.
6. **Challenge period enforcement**: Claims and new proposals blocked until `challengePeriodEndTimestamp` passes.
7. **Fund sufficiency**: `totalAvailablePayment >= amount` required for every claim.
8. **Merkle proof validity**: Claims require a valid proof against the bundle's `repaymentRoot`. Leaf includes `(recipient, tokenId, amount)`.
9. **Refund-fill race**: Admin must verify off-chain that an order was not filled before refunding. There is no on-chain cross-chain verification — a malicious or negligent admin could refund a filled order, causing a loss to the solver.
10. **Order ID uniqueness**: The global `orderNonce` ensures every order gets a unique ID even if all other fields are identical.
11. **Canonical recipient encoding**: `recipient` bytes32 must decode to a non-zero address. Zero-address recipients are rejected at open time.
12. **Per-chain settler validation**: `lzCompose` validates `composeFrom` matches the registered `chainSettlers[fromChain]`, preventing unauthorized fund crediting.
13. **No duplicate dispute roots**: `createDisputeRootBundle` rejects dispute proposals with the same `repaymentRoot` as the original.
14. **Staking slippage protection**: AlphaStake and GammaMint operations verify minimum output amounts via `SubtensorData.amount` (minimum alpha or gamma deposit delta).

---

## 12. Known Limitations & TODOs in Code

1. **Non-USDC input**: `_validateOpenOrder` enforces `inputToken == i_usdcAddress`.
2. **Gasless orders**: `openFor()` and `resolveFor()` revert with `NotSupported`. Only onchain orders are currently supported.
3. **slowRelayRoot**: Present in `RootBundle` struct but unused in the current codebase. TODO: validate `slowRelayRoot` on `resolveDispute` in V2.
4. **Subnet token dependency**: `transferStakeFrom` requires subtensor PR #2478 to be merged and deployed.
5. **Staking precompile units**: When calling `addStake` on the Bittensor precompile, amounts are sent in **RAO** (not WEI). The contract handles this conversion internally.
6. **Native token mapping**: `NATIVE_TOKEN` sentinel is mapped to `bytes32(0)` in ERC-7683 resolved orders for cross-chain compatibility.

---

## 13. External Dependencies

| Dependency                                                                                 | Usage                                                    | Trust Assumption                                                                                                                          |
| ------------------------------------------------------------------------------------------ | -------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------- |
| **OpenZeppelin** (AccessControl, SafeERC20, MerkleProof, ReentrancyGuard, Pausable, ECDSA) | Core security primitives                                 | Trusted, audited library                                                                                                                  |
| **LayerZero v2** (ILayerZeroComposer, OFTComposeMsgCodec)                                  | Cross-chain message receiving on RootSettler             | LZ endpoint must be correctly configured; access is restricted by the immutable endpoint / compose-OApp checks                            |
| **Stargate v2** (IStargate, SendParam)                                                     | USDC bridging from LayerZero settlers                    | Bridge integrity depends on Stargate                                                                                                      |
| **Uniswap V3 Router** (IV3SwapRouter)                                                      | Token swaps on both open (origin) and fill (destination) | Router address is admin-configurable; malicious router could steal funds. Approvals are cleared to zero after each swap/bridge operation. |
| **Bittensor Staking Precompile** (0x...0805)                                               | Subnet staking operations on Bittensor EVM               | Precompile must be available and correct on Bittensor EVM; amounts in RAO                                                                 |
| **Bittensor Balance Transfer Precompile** (0x...0800)                                      | EVM native TAO → Substrate free balance                  | Used by `TransferTao` fill path                                                                                                            |
| **Bittensor Gamma Precompile** (0x...0814)                                                 | `mintGamma` + `transferGamma` into a user deposit        | Used by `GammaMint` fill path; mint credits caller pool-hotkey deposit, then transfer to recipient                                         |
| **Bittensor Neuron Precompile** (0x...0804)                                                | `tryAssociateHotkey`                                     | Helper/swap constructors lock `i_poolHotkey` so only the contract coldkey can open that deposit                                            |
| **Bittensor Address Mapping Precompile** (0x...080C)                                       | Resolves EVM addresses to Bittensor coldkeys             | Used by TaoFullSettler for `transferStakeFrom` and `removeStake` source coldkey resolution                                                |
| **USDC Blacklist** (IBlacklistable)                                                        | Checks if proposer is Circle-blacklisted                 | Used in `withdrawFunds` admin override path                                                                                               |
| **WETH9 / WTAO**                                                                           | Native token wrapping/unwrapping                         | Standard WETH interface assumed                                                                                                           |
