# X-Ray Report

> Tao Intents | 5116 nSLOC | 67875f2 (`main`) | Foundry | 02/12/26

---

## 1. Protocol Overview

**What it does:** Users lock an input (USDC, Subtensor stake, or a wst position) with an ERC-7683 intent. A solver fills the output on the destination chain: a token, alpha stake, TAO, gamma, or wst shares. A root settler later pays that solver from bridged USDC against a Merkle root.

- **Users**:
  - open intents;
  - swap alpha, wst, gamma and ERC-20 on Subtensor through `TaoAlphaSwap` and `TaoAlphaSwapV2`, either directly or through a relayer with `swapFor`.
- **Core flow**:
  1. `open` escrows the input.
  2. The solver `fill`s the output.
  3. The bridger sends USDC to `RootSettler`.
  4. The proposer posts a repayment root.
  5. The solver `claim`s after liveness.
- **Key mechanism**:
  - V1 and V2 settlers are separate copies. V2 adds gasless `openFor`, same-chain escrow, vault OFT delivery, and GammaMint fills.
  - The root is a bond-and-dispute Merkle hub, not a message-threshold bridge.
- **Token model**:
  - USDC is the escrow and bond token.
  - Native TAO and `i_WETH` are the Subtensor outputs.
  - wstTao and wstAlpha are external vault shares (`UNIT_SCALE = 1e9`).
  - Gamma is a precompile deposit balance (rao, `uint64`).
- **Admin model**:
  - `DEFAULT_ADMIN_ROLE` grants every other role and calls the setters immediately.
  - `PAUSER_ROLE` can pause and cannot unpause.
  - `TaoGammaMintHelper` is `Ownable2Step`, with a write-once `settler`.

For a visual overview of the protocol's architecture, see the [architecture diagram](architecture.svg).

### Contracts in Scope

Interfaces (598 nSLOC) are omitted. The rows below are the 4518 nSLOC of contracts and libraries.

| Subsystem | Key Contracts | nSLOC | Role |
|-----------|--------------|------:|------|
| Settlers | FullSettler, FullSettlerV2, LayerZeroFullSettler, SettlementChainFullSettler(V2), TaoFullSettler, TaoFullSettlerV2, OftFullSettlerV2 | 1850 | Escrow, swap, fill, bridge |
| Root | RootSettler, RootSettlerV2 | 387 | Bundles, disputes, claims |
| Alpha / gamma routers | TaoAlphaSwap, TaoAlphaSwapV2, TaoGammaMintHelper | 1535 | Stake, vault and gamma swaps; settler gamma mint |
| Solver accounts | SolverExecutor, SolverExecutorFactory, WstFillCallBuilder, BatchExecutor | 414 | Batched fills and EIP-7702 |
| Libraries | SubtensorStakingLib, GammaMintLib, GammaPoolHotkeyLib, SettlerCommonLib, LZComposeOptions, AddressConversion | 332 | Precompile wrappers, order ids, LZ options |

### How It Fits Together

The core trick:

- The origin settler keeps the USDC.
- The destination settler checks only the order hash and the solver's output.
- The root pays the solver later, from a Merkle leaf.

### Open and fill

```
User
└─ FullSettlerV2.open / openFor
   ├─ _transferInputTokens → Uniswap V3, wst redeem, or Subtensor unstake
   ├─ fee to balanceInFees or pendingSameChainFees
   └─ net to balanceEscrowed or balanceSameChain
Solver
└─ FullSettlerV2.fill (SOLVER_ROLE)                    *fillRecords written first*
   ├─ TaoFullSettlerV2._executeFill → stake, TAO transfer, vault OFT, or GammaMint
   │   └─ TaoGammaMintHelper.mintTaoAndTransfer → GammaMintLib (pool delta → recipient)
   └─ same-chain only: OftFullSettlerV2._settleSameChain pays payTo
```

*V1 `open` / `fill` follow the same shape without gasless opens, same-chain escrow, vault OFT, or gamma.*

### Bridge and claim

```
BRIDGER_ROLE
└─ sendFundsToSettlementChain
   ├─ LayerZero / V2: Stargate.send → RootSettler.lzCompose      *credits by amountLD*
   └─ SettlementChainFullSettler(V2): USDC transfer → fundsReceived
PROPOSER_ROLE
└─ proposeRootBundle (bond)
   ├─ anyone: createDisputeRootBundle (second bond)
   ├─ DISPUTE_RESOLVER_ROLE: resolveDispute
   └─ anyone: claim(proof) after liveness
```

*V1 decrements escrow after the bridge call. V2 decrements first and is `nonReentrant`.*

### Alpha, wst and gamma

```
User / relayer
└─ TaoAlphaSwapV2.swap(kind) / swapFor(user, kind, sig)   *payer = _payer()*
   ├─ SubtensorStakingLib unstake / addStakeOnBehalf
   ├─ wstTao / wstAlpha deposit / redeem                  *_nativeFrom allowlist*
   ├─ GammaMintLib mintTaoAndTransfer / mintStakeAndTransfer
   └─ Uniswap V3 on the ERC-20 hop, fee on the final asset
      AlphaForGamma: fee alpha → moveStake to i_feeHotkey → claimAlphaFees
```

*`TaoAlphaSwap` (V1) still serves alpha ↔ ERC-20. The `TaoAlphaSwapV2` NatSpec says solvers must not call V2 (`TaoAlphaSwapV2.sol:35`).*

---

## 2. Threat & Trust Model

### Protocol Threat Profile

> Protocol classified as: **Bridge** with **DEX/AMM** and **Liquid Staking** characteristics

- **Bridge signals:**
  - escrow;
  - LayerZero compose;
  - chain-id settler checks;
  - a Merkle repayment root.
- **DEX signals:** Uniswap V3 `exactInputSingle` / `exactOutputSingle` on open, on fill, and in both alpha routers.
- **Liquid-staking signals:**
  - `addStake` / `removeStake`;
  - wst deposit/redeem;
  - gamma mint/burn of stake;
  - `UNIT_SCALE` share accounting.

### Actors & Adversary Model

| Actor | Trust Level | Capabilities |
|-------|-------------|-------------|
| User | Bounded (own orders, own stake, own signature) | `open` / `openFor`, alpha `swap` / `swapFor`, `invalidateNonce`. Instant. |
| Relayer | Bounded (only what the user signed) | Submits `openFor` / `swapFor`. Cannot change signed fields; payer is the signer. |
| Solver | Bounded (`SOLVER_ROLE`; output must match the order) | `fill` while unpaused. `SolverExecutor.execute` is owner-only; `sweep` is permissionless and pays `owner`. |
| Bridger | Bounded (`BRIDGER_ROLE`) | `sendFundsToSettlementChain` while unpaused. V2 is `nonReentrant`; V1 is not. |
| Refunder | Bounded (`REFUNDER_ROLE`). Not subject to `whenNotPaused`. | `refund` after `fillDeadline`. The origin refund does not read the destination fill record. |
| Proposer | Bounded (`PROPOSER_ROLE`) | `proposeRootBundle` while unpaused, once the previous bundle's liveness has passed. |
| Dispute resolver | Trusted | `resolveDispute`, with no pause gate. `BOTH_WRONG` installs the resolver's root with `challengePeriodEndTimestamp = 0`. |
| Fee claimer | Bounded (`FEE_CLAIMER_ROLE`) | Root: `withdrawFees` up to `totalAvailableFees`. Routers: `claimFee` of any listed balance; `claimAlphaFees` unstakes the whole `i_feeHotkey` position. None of these are paused. |
| Pauser | Bounded (pause only) | `pause` on the settlers, the root, and both routers. Cannot `unpause`. |
| Admin | Trusted | All instant, no timelock: `setDestinationSettler`, `setRouter`, `setProtocolFeeBps`, `setChainSettler`, `setBond`, `setLiveness`, `accountOrphanFunds`, `withdraw`, `sweepGammaDeposit`, role grants. |
| Helper owner | Trusted (`Ownable2Step`) | One-shot `setSettler`, plus instant `recoverNative` and `sweepGammaDeposit` on `TaoGammaMintHelper`. |

**Adversary Ranking** (ordered by threat level for this protocol type, adjusted by git evidence):

1. **Compromised admin**: one key holds `DEFAULT_ADMIN_ROLE` on every settler, the root and both routers, with instant setters.
2. **Bridge message sender**: Stargate compose and `FUNDS_RECEIVED_CALLER` are the only paths that credit `totalAvailablePayment`.
3. **Refunder / proposer**: refund and the repayment root are the two places where an off-chain decision moves escrowed USDC.
4. **Signature relayer**: `openFor` and `swapFor` spend a signer's approvals from a transaction someone else submits.
5. **Swap and stake-rate searcher**: open, fill and alpha routes call a public V3 router with `sqrtPriceLimitX96 = 0`. Stake, wst and gamma legs price through the precompile within the same transaction.

See [entry-points.md](entry-points.md) for the full permissionless entry point map.

### Trust Boundaries

- **Admin seat**: no transfer delay and no timelock.
  - The sharpest instant action is `setDestinationSettler` (`FullSettler.sol:353`, `FullSettlerV2.sol:431`) combined with `setChainSettler` (`RootSettler.sol:520`).
  - *Git signal: access_control 186 commits, fund_flows 212.*
- **Pause**: `PAUSER_ROLE` stops `open`, `fill`, `sendFundsToSettlementChain`, `proposeRootBundle`, `claim`, `swap` and `swapFor`. It does not stop:
  - `refund`, `resolveDispute`, `lzCompose`;
  - `withdrawFees`, `claimFee`, `claimAlphaFees`;
  - `TaoGammaMintHelper.mintTaoAndTransfer`.
- **LayerZero compose**: `lzCompose` (`RootSettler.sol:172`) requires the endpoint, `i_trustedComposeOApp` and `chainSettlers[fromChain]`. A comment says it is not pausable so that in-flight deliveries still credit.
- **Refunder**: `refund` (`FullSettler.sol:320`) pays the origin escrow after the deadline. The destination fill is not an input. V2 adds a local `fillRecords` check (`FullSettlerV2.sol:399`).
- **Gamma helper**: `mintTaoAndTransfer` trusts only the settler bound once by `setSettler` (`TaoGammaMintHelper.sol:46-55`). The owner keeps instant `sweepGammaDeposit` over the helper's own deposits.

### Key Attack Surfaces

- **V1 escrow update sits after the bridge call** &nbsp;&#91;[I-6](invariants.md#i-6), [E-2](invariants.md#e-2), [G-10](invariants.md#g-10)&#93; — `FullSettler.sendFundsToSettlementChain:240-256` has no `nonReentrant` and subtracts the ledgers after `_bridgeFundsToSettlementChain`. Worth tracing callbacks from `stargate.send` and from the native refund at `LayerZeroFullSettler.sol:119`.

- **Admin operational powers have no timelock** — `setDestinationSettler`, `setRouter` (no zero check), `setChainSettler`, `accountOrphanFunds:538` and `sweepGammaDeposit:467` all take effect in the admin's own transaction. Worth tracing which of these one key can change while funds sit in escrow.

- **Origin refund does not see the destination fill** &nbsp;&#91;[X-2](invariants.md#x-2), [G-14](invariants.md#g-14)&#93; — `FullSettler.refund:320` checks `orderStatus` on the origin only. Worth tracing a filled destination order whose origin status is still `Deposited` after `fillDeadline`.

- **Repayment leaf is recipient, token, and amount** &nbsp;&#91;[G-21](invariants.md#g-21), [G-22](invariants.md#g-22)&#93; — `RootSettler.claim:265-302` pays `recipient` to whoever submits the proof. Worth tracing who can be `recipient` for a solver's leaf.

- **Proposer and disputer bonds share one balance** &nbsp;&#91;[I-9](invariants.md#i-9)&#93; — `createDisputeRootBundle:334` adds the second bond to `currentBondAmount`, and `withdrawFunds:422` pays that sum to one address. Worth tracing `ORIGINAL_WINS` and `DISPUTE_WINS`, which move no tokens.

- **Gamma mint credit is a measured precompile delta** &nbsp;&#91;[G-33](invariants.md#g-33), [G-34](invariants.md#g-34), [G-35](invariants.md#g-35), [G-36](invariants.md#g-36), [X-5](invariants.md#x-5)&#93; — `GammaMintLib._mintTao:83` accepts up to 500 rao of under-debit, and `_poolCredited:132` measures credit as the pool-deposit delta. The changes landed in `dbd453b` / `4cdf66e`. Worth checking the shared pool hotkey and the ±1 burn tolerance against the release-498 ABI.

- **Parked alpha fees have no ledger** &nbsp;&#91;[I-20](invariants.md#i-20), [I-12](invariants.md#i-12), [E-3](invariants.md#e-3)&#93; — `_alphaForGamma:1047` moves fee alpha to `i_feeHotkey`, and `claimAlphaFees:434` unstakes the whole position. `claimFee` then draws on the native balance. Worth checking what else can sit on that hotkey or on the router between swaps.

- **Relayed swaps change the payer** &nbsp;&#91;[G-37](invariants.md#g-37), [G-38](invariants.md#g-38), [I-18](invariants.md#i-18), [I-21](invariants.md#i-21)&#93; — `swapFor:262-282` sets `_swapForUser` for every `_payer()` read. The nonce is sequential and there is no ERC-1271. Worth tracing every leg that reads `msg.sender` instead of `_payer()`, and the default recipient coldkey.

- **Intermediate hops use a zero minimum** &nbsp;&#91;[I-11](invariants.md#i-11)&#93; — `TaoAlphaSwap.sol:217`, `:386` and `TaoAlphaSwapV2.sol:1129` swap with `amountOutMinimum = 0`; only the final asset is checked. Worth tracing the wTAO hop against the pool the router actually uses.

- **Fee-on-transfer is an open TODO on the escrow pull and the fill push** — `FullSettler.sol:428`, `:713`, `FullSettlerV2.sol:536`, `:965`. The ledgers credit the call argument, not the balance delta. Worth tracing any input token that is not standard USDC.

- **Same-chain fee buckets are a second ledger** &nbsp;&#91;[I-16](invariants.md#i-16), [G-27](invariants.md#g-27), [G-28](invariants.md#g-28)&#93; — `FullSettlerV2._collectInputTokens:503` and `OftFullSettlerV2._settleSameChain:90-92` split fees per token. `66085cc` and `7921d57` rewrote this path. Worth tracing a refund of `pendingSameChainFees` next to an OFT same-chain fill.

- **Vault OFT delivery rounds to shared decimals** &nbsp;&#91;[I-13](invariants.md#i-13)&#93; — `TaoFullSettlerV2._sendVaultOft:260-277` floors `outputAmount` and returns the dust to the solver. Worth tracing `minAmountLD` against the order's `outputAmount`.

### Protocol-Type Concerns

**As a Bridge:**

- `RootSettler._accountIncomingFunds:619` deduplicates on the LayerZero GUID or the same-chain hash. A second key for the same USDC is a separate credit. Worth tracing `accountOrphanFunds` against a later `lzCompose` with that GUID.
- `lzCompose` credits `amountLD` from the message, not a balance delta (`RootSettler.sol:172-186`). `unaccountedBalance:564` is the only balance reconciliation.

**As a DEX/AMM:**

- `FullSettler._swapTokens` and `FullSettlerV2._swapTokens` measure output as a balance delta and require it to equal `order.outputAmount`. `sqrtPriceLimitX96` is 0 on every router call.

**As Liquid Staking:**

- `SubtensorStakingLib.addStakeOnBehalf` stakes `wei / 1e9` rao. `TaoFullSettlerV2._mintGamma:218` forwards `amountRao * 1e9`. Sub-rao dust stays on the contract with no ledger.
- `TaoFullSettlerV2._isWstVault:315` accepts a token whose `i_netuid()` maps to it in the registry. Worth tracing the `catch` path for a token that reverts there.

### Temporal Risk Profile

**Deployment & Initialization:**

- Constructors grant every operational role except `SOLVER_ROLE`, `FEE_CLAIMER_ROLE` and `FUNDS_RECEIVED_CALLER` to `defaultAdmin` (`FullSettler.sol:146-149`, `RootSettler.sol:133-136`).
- `TaoGammaMintHelper` mints are blocked until `setSettler` runs, which can happen only once and only for the matching settler (`TaoGammaMintHelper.sol:50-54`).
- `TaoAlphaSwapV2` derives and associates `i_poolHotkey` in its constructor through the neuron precompile.

**Deprecation:**

- V1 settlers and `TaoAlphaSwap` stay in the tree beside V2. `RootSettlerV2` adds no functions.

### Composability & Dependency Risks

**Dependency Risk Map:**

> **Stargate / LayerZero** — via `LayerZeroFullSettler._bridgeFundsToSettlementChain` and `FullSettlerV2._bridgeFundsToSettlementChain`
> - Assumes: `quoteSend` matches the fee charged, and `minAmountLD = paymentAmount` is what arrives
> - Validates: `msg.value >= fee.nativeFee`; root checks compose sender (`G-26`)
> - Mutability: endpoint and trusted OApp are immutable; `lzComposeGasLimit` and `chainSettlers` are admin-set
> - On failure: revert. V2 restores the decremented ledger; V1 never decremented it

> **Uniswap V3 router** — via the settlers' `_swapOnRouter` / `_swapTokens` and both alpha routers
> - Assumes: `exactInputSingle` / `exactOutputSingle` deliver the reported amount to the named recipient
> - Validates: balance delta or `amountOut >= amountOutMinimum`; intermediate hops pass 0
> - Mutability: `router` is an admin setter with no delay and no zero check
> - On failure: revert

> **Subtensor precompiles (staking 0x805, gamma 0x814, neuron 0x804, mapping 0x80C)** — via `SubtensorStakingLib`, `GammaMintLib`, `GammaPoolHotkeyLib`
> - Assumes: void mints and stake moves change balances only by this call; `getGammaDeposit` reports owner and balance
> - Validates: native and stake deltas with tolerances (`G-33`, `G-34`); deposit owner checks; `delta == credited` (`G-36`)
> - Mutability: runtime upgrades change the ABI (release-498 removed mint return values, `dbd453b`)
> - On failure: revert, bubbling the precompile's return data

> **wstTao / wstAlpha** — via `TaoFullSettlerV2._redeemWstToUsdc` and `TaoAlphaSwapV2`
> - Assumes: `redeem` / `deposit` send native only from the vault, and shares use `UNIT_SCALE`
> - Validates: registry `vaultFor(netuid)`, `taoRecoveryMode() == false`, `_nativeFrom` allowlist (`I-22`)
> - Mutability: registry and vault implementations are outside this repo
> - On failure: revert; `_nativeFrom` is cleared after the call

> **USDC** — via escrow, bonds, and `IBlacklistable`
> - Assumes: transfer moves the exact amount; `isBlacklisted` returns 0/1
> - Validates: refund falls back to `user` when `refundTo` is blacklisted; a malformed probe is treated as not blacklisted (`FullSettler.sol:810`)
> - Mutability: upgradeable external token
> - On failure: `SafeERC20` revert on transfer; the blacklist probe fails open

**Token Assumptions** *(unvalidated only)*:

- **Fee-on-transfer**: escrow pull and fill push credit the argument, not the balance delta. If violated, the ledger and the token balance diverge (TODO at the four sites above).
- **Rebasing**: not handled. Both alpha routers document that non-standard ERC-20s are unsupported (`TaoAlphaSwap.sol:19`).

**Shared State Exposure:**

- The configured V3 pools and Subtensor stake and gamma pools are shared with every other caller. A fill or swap moves that pool in the same transaction.

---

## 3. Invariants

> ### 📋 Full invariant map: **[invariants.md](invariants.md)**
>
> The complete invariant analysis is in a separate reference file; this section does not repeat the catalog.
>
> - **38 Enforced Guards** (`G-1` … `G-38`) — per-call preconditions with `Check` / `Location` / `Purpose`
> - **22 Single-Contract Invariants** (`I-1` … `I-22`) — Conservation, Bound, Ratio, StateMachine, Temporal
> - **6 Cross-Contract Invariants** (`X-1` … `X-6`) — caller/callee pairs that cross scope boundaries
> - **3 Economic Invariants** (`E-1` … `E-3`) — higher-order properties derived from `I-N` + `X-N`
>
> Every inferred block cites a concrete Δ-pair, guard-lift + write-sites, state edge, temporal predicate, or NatSpec quote. The **On-chain=No** blocks are the high-signal ones: each is both an invariant and a potential bug. The attack-surface bullets above link straight to the relevant blocks (for example `[I-6]`, `[I-20]`).

---

## 4. Documentation Quality

| Aspect | Status | Notes |
|--------|--------|-------|
| README | Present | `README.md` (214 lines): deploy, roles and fork-test topology. It is not a protocol spec. |
| NatSpec | 38 annotations (file scan) | Dense on the settlers, `TaoAlphaSwapV2` and `GammaMintLib` (debit/credit tolerances stated). |
| Spec/Whitepaper | Missing | No design or spec document under the repo root. |
| Inline Comments | Adequate | Comments explain the parked-fee and `_nativeFrom` rationale. Four fee-on-transfer TODOs and one slow-relay TODO remain. |

---

## 5. Test Analysis

| Metric | Value | Source |
|--------|-------|--------|
| Test files | 136 | File scan (always reliable) |
| Test functions | 817 | File scan (always reliable) |
| Line coverage | 100.00% (1912/1912) | `forge coverage` (coverage profile, fork tests excluded) |
| Branch coverage | 98.49% (977/992) | Same run |

Branch gaps are in `TaoAlphaSwapV2` (263/271), `TaoFullSettlerV2` (64/67), `GammaMintLib` (11/12), `SolverExecutor` (9/10), `TaoGammaMintHelper` (13/14) and `SettlementChainFullSettlerV2` (3/4).

### Test Depth

| Category | Count | Contracts Covered |
|----------|-------|-------------------|
| Unit | 817 (includes the 21 stateless fuzz tests) | broad: every in-scope contract and library at 100% line coverage |
| Fork | 7 | `test/fork` (live Subtensor and testnet deployments) |
| Stateless Fuzz | 21 | `testFuzz` functions |
| Stateful Fuzz (Foundry) | 12 | `invariant_` functions |
| Stateful Fuzz (Medusa) | 37 (1 config) | `test/fizz` suite covering the V2 contracts (`ad5fe2b`) |
| Stateful Fuzz (Echidna) | 0 (1 config) | Echidna config present but no test functions found; the fizz harness is Echidna-compatible |
| Formal Verification (Certora / Halmos / HEVM) | 0 | none |

### Gaps

- No formal verification. The Merkle leaf, the bond ledger (`I-9`) and the gamma debit/credit tolerances are the properties best suited to a prover.
- Fork suites exist but depend on live RPCs. During this session the Subtensor testnet RPC returned 404, so the fork tests did not run.

---

## 6. Developer & Git History

> Repo shape: normal_dev — 239 source-touching commits out of 897 over 313 days (2026-01-23 → 2026-12-02). Analyzed branch: `docs/x-ray-report` at `67875f2` (identical to `main`).

### Contributors

| Author | Commits (src, non-merge) | Source Lines (+/-) | % of Source Changes |
|--------|--------:|--------------------|--------------------:|
| Steven Pineda | 154 | +5743 / -2618 | 46.5% |
| steven2308 | 30 | +3483 / -250 | 28.4% |
| NindoTao | 39 | +2362 / -1499 | 19.4% |
| tao-steven | 6 | +662 / -222 | 5.4% |
| NindoK | 10 | +44 / -28 | 0.4% |
| tomasz39 | 1 | +1 / -1 | ~0% |

The top three identities account for 80.3% of source lines added. `Steven Pineda` alone accounts for 46.5%.

### Review & Process Signals

| Signal | Value | Assessment |
|--------|-------|------------|
| Unique contributors | 21 (6 on source) | Small source team |
| Merge commits | 261 of 897 (29%) | PR / merge-queue workflow |
| Repo age | 2026-01-23 → 2026-12-02 | About 10 months |
| Recent source activity (30d) | 65 late source commits | Late burst: V2 swaps, `swapFor`, gamma, same-chain fees |
| Test co-change rate | 79.5% | Share of source-changing commits that also touch a test file. This measures co-modification, not coverage. |

### File Hotspots

| File | Modifications | Note |
|------|-------------:|------|
| src/contracts/RootSettler.sol | 60 | Highest churn; bonds and claims |
| src/contracts/FullSettler.sol | 57 | V1 settler |
| src/contracts/bridge-specific-settlers/TaoFullSettler.sol | 34 | Subtensor V1 |
| src/interfaces/IRootSettler.sol | 29 | Interface churn follows the root |
| src/contracts/FullSettlerV2.sol | 26 | Gasless open, same-chain fees |
| src/contracts/TaoAlphaSwapV2.sol | 25 | `swapFor`, gamma kinds, parked fees |
| src/contracts/bridge-specific-settlers/TaoFullSettlerV2.sol | 22 | Vault OFT, GammaMint |

### Security-Relevant Commits

**Score** = weighted sum of fix-like signals. **10+ warrants a manual diff.**

| SHA | Date | Subject | Score | Key Signal |
|-----|------|---------|------:|------------|
| 66085cc | 2026-11-19 | fix(settlers): account same-chain fees per token | 19 | Bug fix, adds guards |
| bab950f | 2026-02-02 | Adds reentrancy guard. | 19 | Security language |
| 7921d57 | 2026-11-19 | fix(settlers): account same-chain fees per token and close the gasless gaps | 18 | Bug fix, signature path |
| 618d115 | 2026-12-01 | fix(swap): park AlphaForGamma fees for a later full unstake (#248) | 17 | Bug fix, adds guards |
| e13e12d | 2026-10-19 | fix(tao-alpha-swap): apply agreed V2 review fixes | 17 | Rewrites guards |
| abd5455 | 2026-06-23 | Add configurable swap fees to TaoAlphaSwap with user max-fee protection. | 17 | Fee guards |
| 74e28b7 | 2026-11-26 | feat(swap): add EIP-712 swapFor for gasless same-chain swaps | 16 | New signature path |
| bbe0760 | 2026-10-19 | fix(tao-alpha-swap): whole-unit wst fees, full Swapped event | 16 | Fee rounding |
| a80ac96 | 2026-11-26 | fix(swap): nest EIP-712 instructions and add swapFor revoke/deadline caps | 15 | Signature schema |
| 4cdf66e | 2026-11-25 | fix(swap): use GammaMintLib debit checks and require gamma minOut | 15 | Gamma debit checks |

### Dangerous Area Evolution

| Security Area | Commits | Key Files |
|--------------|--------:|-----------|
| fund_flows | 212 | BatchExecutor, FullSettler, FullSettlerV2 |
| access_control | 186 | FullSettler, FullSettlerV2, RootSettler |
| state_machines | 171 | FullSettler, FullSettlerV2, RootSettler |
| signatures | 126 | BatchExecutor, FullSettler, FullSettlerV2 |
| oracle_price | 125 | Swap and stake pricing paths (router and precompile, not a price-oracle contract) |
| liquidation | 107 | Script heuristic on stake removal and slashing; there is no lending liquidation |

### Technical Debt Markers

| File:Line | Type | Text | Author | Date |
|-----------|------|------|--------|------|
| FullSettler.sol:428 | TODO | Fee-on-transfer on the escrow pull | Steven Pineda | 2026-03-17 |
| FullSettler.sol:587 | TODO | "This will be supported in V3" (non-USDC input) | NindoTao | 2026-04-09 |
| FullSettler.sol:713 | TODO | Fee-on-transfer on the fill push | Steven Pineda | 2026-03-20 |
| FullSettlerV2.sol:536 | TODO | Fee-on-transfer on the escrow pull | Steven Pineda | 2026-11-17 |
| FullSettlerV2.sol:801 | TODO | "This will be supported in V3" | steven2308 | 2026-11-18 |
| FullSettlerV2.sol:965 | TODO | Fee-on-transfer on the fill push | steven2308 | 2026-11-18 |
| RootSettler.sol:365 | TODO | `slowRelayRoot` not checked on resolve | Steven Pineda | 2026-04-01 |

### Security Observations

- **Concentrated authorship**: `Steven Pineda` 46.5%, `steven2308` 28.4%, `NindoTao` 19.4% of source lines added.
- **Merge queue in use**: 261 merge commits out of 897.
- **Two churn leaders**: `RootSettler.sol` (60) and `FullSettler.sol` (57) are the most-modified files still in the tree.
- **Late burst**: 65 source commits in the last 30 days, including `swapFor` (`74e28b7`, `a80ac96`), gamma (`4cdf66e`, `dbd453b`) and parked fees (`618d115`).
- **Fix commits carry tests**: `fix_without_test_rate` is 0. This measures file co-modification, not coverage.
- **TODOs on the transfer paths**: four fee-on-transfer notes, plus the slow-relay note in `RootSettler`.

### Cross-Reference Synthesis

- **Late gamma and `swapFor` commits land on new invariants**: `618d115` → `I-20`; `74e28b7` / `a80ac96` → `G-37`, `I-18`, `I-21`; `4cdf66e` / `dbd453b` → `G-33` to `G-36`. These are the youngest code paths in scope.
- **`RootSettler.sol` leads churn and holds the bond/claim surface**: `I-9`, `I-10` and `claim` sit in the file with 60 modifications.
- **The V1 bridge ordering (`I-6`) is in the old settler**, while the November fixes went to `FullSettlerV2.sol`.
- **Fee-on-transfer TODOs were copied into V2**: `FullSettlerV2.sol:536` and `:965` are dated the same week as gasless open.

---

## X-Ray Verdict

**FRAGILE** — Tests are hardened: unit, fuzz, Foundry invariant and Medusa suites, with 100% line coverage. Docs are adequate. Access control has clear roles and a pause/unpause split but no timelock. Fee-on-transfer TODOs on the token transfer paths drop the result one tier.

**Structural facts:**
1. 5116 nSLOC on `main` at `67875f2` (4518 in contracts and libraries, 598 in interfaces). Foundry. V1 and V2 settlers and routers are both present.
2. 136 test files and 817 test functions (21 stateless fuzz). There are also 12 Foundry invariants, 37 Medusa properties and 7 fork tests. Line coverage is 100% and branch coverage is 98.49%. There is no formal verification.
3. 38 NatSpec annotations and a deploy README; there is no protocol spec. Seven TODO markers, four of them on token transfer paths.
4. AccessControl roles across 5 contracts, plus `Ownable2Step` on `TaoGammaMintHelper`. No timelock; unpause is admin-only.
5. Three git identities account for 46.5%, 28.4% and 19.4% of source lines added, across 239 source-touching commits.
