# wstTao / wstAlpha in Intents and TaoAlphaSwap

Agreed product design for V2/V3. Vault tokens (`wstTao` and per-subnet `wstAlpha`, together **wstX**) are in scope **without new AMM pools**.

Blocks A and B below are the product already built. Block C is the route map for wstX on the user's chain. The system shape is [`intents-v2-high-level-design.md`](./intents-v2-high-level-design.md). This note leaves the repayment tree, gasless opens, and the Solana program in that design.

## V2/V3 settlement (needed context only)

Today solvers are repaid on the settlement chain from `RootSettler` after a merkle root. This design keeps that for every cross-chain fill. The USDC escrow is bridged there and claimed there.

What changes for wst economics:

- A cross-chain fill, including a slow buy, still waits on that root.
- **Same-chain wst fills** (the fast buy, and a sell of the OFT on that same chain) release the escrow to `payTo` inside `fill`. They are not bridged and they stay out of the bundle.

## Product decisions

- **No new pools** for wst against USDC, TAO, wTAO, or alpha.
- **`fill` does not mint or redeem.** No `WrapWst` / `UnwrapWst`. wstX is a normal ERC-20 on `fill`. The next Subtensor `open` is the one vault call: it redeems wstX into the USDC escrow. Shipped A and B leave that redeem to the user.
- **A slow buy does not require warehoused wst.** The solver mints in the same transaction as `fill`, the same way as block A, and the batch is the solver's, with no TaoAlphaSwap fee. A fast buy is quoted only against wst the solver already holds on the receive chain.
- **TaoAlphaSwap** is the **user** product: vault `deposit*` / `redeem*` in one tx on Subtensor, with a swap fee. Solvers do not call it.
- **wstX on the user's chain** is block C. The slow buy is a Subtensor fill plus an OFT. The fast buy and the same-chain sell pay the user on the chain they are already on. Solana is the same route class, later.

## Three blocks

| Block | What | Where vault methods run |
|-------|------|-------------------------|
| **A** | Intents: Ethereum USDC/ETH ↔ Subtensor `{USDC, TAO, wTAO, alpha, wstX}` | Solver’s own multicall (buy). User/TaoAlphaSwap (sell). **Not** in settlers. |
| **B** | TaoAlphaSwap: any of `{alpha, USDC, wTAO, TAO, wstX}` → any of them, one tx | Inside the swap router, calling wst contracts. |
| **C** | wstX on Ethereum or Solana: slow buy, fast buy, inventory fill, same-chain sell | Slow buy: settler OFT after the block A mint. No vault on the OFT chain. Next Subtensor `open` redeems wst into USDC. |

---

## What already exists (composition)

Vaults mint and burn against **live stake**, only on Subtensor. Remote OFTs are transfer-only.

```
USDC  ←→  wTAO     Uniswap V3 (existing pools)
wTAO  ←→  TAO      wrap / unwrap
TAO   ←→  Alpha    subnet AMM (precompile / vault.depositTAO)
TAO   ←→  wstTao   wstTao.depositTAO / redeemToTAO
TAO   ←→  wstAlpha wstAlpha.depositTAO / redeemToTAO
Alpha ←→  wstAlpha wstAlpha.depositAlpha / redeemToAlpha   (same netuid, in-kind)
wst   ←→  wst      LayerZero OFT (Subtensor ↔ Ethereum; no vault on the peer)
```

| | wstTao | wstAlpha |
|--|--------|----------|
| Mint/redeem | Subtensor vault only | Subtensor vault only (`wstAlphaRegistry` per netuid) |
| Other chains | `wstTaoBasicOFT` | `wstAlphaBasicOFT` |
| TAO in/out | `depositTAO` / `redeemToTAO` | `depositTAO` / `redeemToTAO` |
| In-kind | `depositStake` / `redeemToStake` | `depositAlpha` / `redeemToAlpha` |
| Units | min-bounded, not exact | min-bounded; subnet AMM on TAO paths |
| Floors | `DefaultMinStake` (~0.002 TAO) | same + subnet add-stake fee on `depositTAO` |

Today’s intents: origin escrow is **USDC**; fill already pays any ERC-20 (including wstX if the solver holds it); fill-with-swap is Uni `exactOutput` onto `outputToken` (cannot mint vault shares); `OpenIntent.s.sol` **rejects origin = destination**.

Today’s TaoAlphaSwap: alpha ↔ ERC-20/native/wTAO and ERC-20 ↔ ERC-20 via Uni. No wst legs yet.

---

## Block A — Ethereum ↔ Subtensor (wstX as a normal token)

**Buy:** Ethereum USDC/ETH → Subtensor `{USDC, TAO, wTAO, alpha, wstX}`.

Existing fill paths cover USDC, native TAO, wTAO, and AlphaStake. wstX is **not** a new `SubtensorOperation`. The order is a normal ERC-20 output (`outputToken = wstX`, `outputAmount` = units).

Solver fill (one multicall):

1. `exactInput`/`exactOutput` USDC → wTAO (existing pool).
2. `wTAO.withdraw`.
3. `wstX.depositTAO{value}(solver, minUnitsOut)` with `minUnitsOut >= order.outputAmount`.
4. `TaoFullSettler.fill()` — `transferFrom` solver → recipient for **exact** `outputAmount`.

Leftover units (vault mint is min-bounded) stay on the solver as dust, not as inventory policy. If `depositTAO` reverts (paused, recovery, min-stake, harvest issues), `fill` is not reached and the user’s origin escrow remains refundable after deadline.

**Sell:** Subtensor `{USDC, TAO, wTAO, alpha, wstX}` → Ethereum USDC/ETH.

No unwrap-on-open in the settler. wstX origin is: user converts to USDC/TAO/wTAO/alpha first (block B, or a direct vault redeem), then opens a normal intent. Alpha-as-input already exists (`AlphaStake` on open). That is the shipped A-sell. The next Subtensor settler redeems wstX inside `open` when the output is on Ethereum or Solana (block C).

### Evaluation

| Dimension | Assessment |
|-----------|------------|
| Difficulty | **Low–medium** — quoter + solver multicall; no settler vault code. Alpha/TAO/USDC legs already exist. |
| Value | **High** — wst on Subtensor is reachable from mainnet without new pools or settler surface. |
| Contract work | Quoter; optional solver `Multicall` helper. Settlers unchanged for wst. |
| Risks | Quote must pad `previewDepositTAO` (wstTao views do not harvest). Exact `outputAmount` vs min mint. Vault pause/recovery → unfilled intent → refund. Solver dust units. |

**Do not:** add `WrapWst` / `UnwrapWst` to `TaoFullSettler`. That was considered and rejected so settlers stay token-agnostic.

---

## Block B — TaoAlphaSwap: any listed asset ↔ any listed, one tx

User-initiated, same-chain Subtensor. This **does** call wst deposit/redeem. Intents do not.

Every ordered pair in `{alpha, USDC, wTAO, TAO, wstTao, wstAlpha(netuid)}` should be one function call (existing fee / pause / min-out pattern).

### Path table (vault usage)

| In | Out | Vault / hop |
|----|-----|-------------|
| TAO / wTAO | wstTao | unwrap if needed, `depositTAO` |
| USDC | wstTao | Uni USDC→wTAO, then above |
| TAO / wTAO / USDC | wstAlpha | same, then `wstAlpha.depositTAO` |
| Alpha, same netuid | wstAlpha | **`depositAlpha`** (in-kind; do not unstake) |
| Alpha, other netuid | wstAlpha | unstake → `depositTAO` on target vault |
| Alpha | wstTao | unstake → `depositTAO` |
| wstTao | USDC / wTAO / TAO | `redeemToTAO`, then wrap/Uni |
| wstAlpha | USDC / wTAO / TAO | `redeemToTAO` (one AMM) |
| wstAlpha | Alpha, same netuid | **`redeemToAlpha`** |
| wstTao | Alpha | `redeemToTAO` + `addStakeOnBehalf` |
| wstTao | wstAlpha | `redeemToTAO` + `depositTAO` on target vault |
| wstAlpha | wstTao | `redeemToTAO` + `wstTao.depositTAO` |
| wstAlpha A | wstAlpha B | `redeemToTAO` + `depositTAO` on B (or in-kind only if A=B, i.e. no-op) |

Same-netuid in-kind wrap is mandatory quality: routing alpha through TAO pays the subnet AMM twice.

`vault` is passed in; check `wstAlphaRegistry.vaultFor(netuid) == vault` (and a canonical `wstTao` address) so a random OFT cannot be used as a vault.

Fee: one `feeBps` on the **final** asset. Implement Uni internally (calling today’s `TaoAlphaSwap` would double-fee and break `msg.sender` / `receive()`).

**Solvers do not use this router.** The fee is the user product. Sending solver inventory through B would tax the fill for no reason. A fee-exception / allowlist on the same contract is dirtier than a universal fee. Solvers wrap and unwrap with a **multicall** (Uni + vault) or a **dedicated helper they deploy** with no protocol fee — the same pattern as block A buy.

### Implementation shape

Prefer a **new** `TaoAlphaSwap` V2 (or `TaoWstRouter` folded into a V2 deploy) rather than mutating the live router: contracts are non-upgradeable; the current contract is already flagged for untracked fees and intermediate min=0 (x-ray I-12 / I-13). Old router can keep serving alpha↔ERC-20 until migration.

EIP-7702 `BatchExecutor` can compose today’s swap + vault without a new router, but that is not the product: users should not need 7702, and there is no single `minUnitsOut` across a raw batch.

### Evaluation

| Dimension | Assessment |
|-----------|------------|
| Difficulty | **Medium** — many branches, registry, in-kind vs TAO-routed, recovery/migration guards, staking-precompile allowance for `depositAlpha` |
| Value | **High** — this is the Subtensor-native product and the way block A *sells* wst without settler changes |
| Contract work | New swap contract; tests for every pair class; fork smoke on `depositTAO` / `depositAlpha` |
| Risks | Fake vaults; deposits paused / TAO recovery / hotkey migration; `DefaultMinStake`; sandwich on Uni legs (same as today) |

---

## Block C — wstX on the user's chain

Route map for the next intents system. Repayment, gasless opens, and the Solana program stay in [`intents-v2-high-level-design.md`](./intents-v2-high-level-design.md).

Mint and redeem still exist only on Subtensor. An OFT peer cannot `depositTAO`. `fill` does not call a vault. The bridge instruction is not a `SubtensorOperation`: `_validateSubtensorDataForOpen` reverts when the first word of `subtensorData` is greater than 2. `operationType` stays `None` for wst ERC-20 fills.

The signed order carries one delivery instruction, covered by `orderId`:

| Field | Meaning |
|---|---|
| `deliveryBeneficiary` | `bytes32`. Empty when the user is paid on `destinationChainId`. Otherwise the account that receives the OFT: an Ethereum address left-padded, or a Solana pubkey. |
| `deliveryEid` | LayerZero endpoint id. Zero when `deliveryBeneficiary` is empty. |

Both empty, or both set. A non-empty instruction is valid only when `destinationChainId` is Subtensor and `outputToken` is a vault token that settler knows how to OFT. `deliveryEid` may be any configured peer, including a chain other than the origin.

`destinationChainId` is where `fill` runs. On a slow buy the user is paid on `deliveryEid`.

`payTo` is carried in `fillerData` on the ERC-7683 `fill`. `msg.sender` is the authorized filler. On a same-chain fill, `payTo` receives the escrow inside `fill`. On a cross-chain fill, `payTo` is the settlement-chain claim, not the executor. The `SolverExecutor` is the filler and keeps mint dust. `payTo` must not be the settler.

Solana uses the same routes as Ethereum. It is a later program.

### Routes

| Route | Where `fill` runs | What was signed | Solver is paid |
|---|---|---|---|
| Slow buy | Subtensor | `deliveryBeneficiary` + `deliveryEid`. Output is the vault token. | USDC on the settlement chain, after the root |
| Fast buy | The opening chain | Empty delivery instruction. Output is the OFT on that chain. | USDC escrow, inside `fill` |
| Inventory on another chain | The chain where the user is paid | Empty delivery instruction. Output is the OFT on that chain. | USDC on the settlement chain, after the root |
| Same-chain sell | The chain that holds the OFT escrow | Empty delivery instruction. Output is USDC or the native asset on that chain. | The escrowed OFT, inside `fill` |

An order that escrows the OFT and pays the user on another chain is rejected. Same-chain opens are the fast buy and the same-chain sell.

### Slow buy

The `SolverExecutor` batch is the block A mint, and the last call is `fill`. The executor is `msg.sender`. The settler pulls the vault tokens from the executor, OFT-sends them to `deliveryBeneficiary` on `deliveryEid`, and returns the `sharedDecimals` remainder to the executor in that transaction. `recipient` stays the end user for indexing. The OFT `send` is the payment.

A reverted `send` reverts the fill, and the origin escrow stays refundable. A successful `send` whose message never credits stays filled. The interval is bridging. `fillDeadline` covers the mint and the `send`. The quote includes the LayerZero fee and the delay.

The first release quotes this path. A slow buy can deliver to another EVM peer that is already configured.

### Fast buy

`originChainId == destinationChainId`. The solver holds the OFT on that chain, transfers it to `recipient`, and calls `fill` with `payTo`. The settler releases the USDC escrow to `payTo` before `fill` returns. There is no LayerZero message and no root leaf.

The quote exists only against inventory reserved until the quote's `validUntil` (default 60 seconds). Once the user opens in time, the reservation holds until fill or refund. A fast order the solver can no longer fill refunds after `fillDeadline`, and the order that was signed stays the fast order.

### Inventory on another chain

The solver holds the OFT on the receive chain, and that chain is not the origin. `fill` runs on the receive chain. The USDC is claimed on the settlement chain after the root. This quote waits for the same phase as the fast buy.

### Same-chain sell

`open` escrows the wst OFT and takes the protocol fee in that token. The solver delivers USDC or the native asset to `recipient`. `fill` releases the OFT to `payTo` in that transaction. The solver is long wst on that chain until their own rebalance: OFT to Subtensor, then redeem, on the solver's batch.

This uses the same same-chain `fill` as the fast buy. The settler accepts both from deploy. The first release does not quote them.

The settler marks the order filled, transfers the escrow to `payTo`, and keeps the protocol fee. The bundler skips the order. A same-chain fill inside the bundle would pay the solver twice. That payment has no merkle proof and no challenge window. Cross-chain fills, including the slow buy, still wait on the root.

### Subtensor wst into a cross-chain intent

Shipped A-sell is a user redeem, then a normal intent. The next Subtensor `open` redeems for a holder who wants a token on Ethereum or Solana: pull the wst, redeem to TAO with both minimums at 0, wrap, swap to USDC, and escrow the USDC after the protocol fee. The solver fills the destination from USDC and claims that USDC on Subtensor after the root. Same-chain Subtensor swaps stay block B.

### Evaluation

| Dimension | Assessment |
|-----------|------------|
| Difficulty | **High** — one EVM settler deploy. First release quotes the slow buy, settlement-chain repayment, and the Subtensor `open` redeem. Fast buy and the OFT sell are accepted from deploy and quoted later. |
| Value | **High** for users who stay on Ethereum or Solana. The slow buy is the first delivery there. Sells stock the later fast buy. |
| Contract work | The settler deploy in the high-level design. Bytecode stays in that document. |
| Risks | LayerZero credit after a latched fill. A fast order stays the order that was signed. `payTo` must not be the settler. A same-chain fill in the bundle pays twice. |

---

## Comparison

| | A Ethereum ↔ Subtensor | B TaoAlphaSwap | C wst on the user's chain |
|--|------------------------|----------------|------------------------------|
| User chain for wst | Subtensor | Subtensor | Ethereum or Solana (OFT). Slow buy fills on Subtensor. |
| Vault calls in settlers | **No** on the shipped settler | n/a | **No** on `fill`. Next Subtensor `open` redeems wst into USDC. |
| Vault calls in swap router | No | **Yes** | No |
| Solver pre-holds wst | No (mint in the fill tx) | n/a | Slow buy: no. Fast buy and inventory fill: yes, reserved. Sell: after `fill`. |
| Origin escrow | USDC | n/a | Buys: USDC. Sell: **wstX**. |
| origin = destination | No | n/a | Fast buy and same-chain sell. Slow buy and inventory fill run on another chain. |
| Wait for the root to recoup | Yes | n/a | Slow buy and inventory fill: yes, on the settlement chain. Fast buy and same-chain sell: inside `fill`, omitted from the bundle. |
| Solver uses TaoAlphaSwap (B) | **No** | Users only (fee) | **No** |
| Difficulty | Low–medium | Medium | High |
| Value | High | High | High (user stays on their chain) |

---

## Rollout

A and B are already built. Block C ships with the next settlers, in the order in the high-level design:

1. One EVM deploy contains every path, live. The first release quotes the slow buy, repays the solver on the settlement chain, and redeems Subtensor wst inside `open`.
2. Fast buy, the OFT sell, and an inventory fill are quoted when the solver can reserve that inventory. No settler change.
3. Solana is a later program with the same routes.

---

## Quoter / solver notes

- wstAlpha via `wstAlphaRegistry.vaultFor(netuid)`; reject `address(0)` and `taoRecoveryMode()`.
- wstTao `previewDepositTAO` / `previewRedeemToTAO` **do not harvest** — pad mins for `unclaimedRootTao()`.
- wstAlpha `depositTAO` is a subnet swap: `simSwapTaoForAlpha` + slippage, not spot `getAlphaPrice()`.
- Reject below live `DefaultMinStake` (plus subnet fee on `depositTAO`).
- **A / slow buy / solver unwind:** the solver routes Uni + vault on their own batch. The quote carries no TaoAlphaSwap fee.
- **A / slow buy:** `outputAmount` is exact ERC-20 units; the solver mints `>=` that in the same transaction.
- **Slow buy:** the quote includes the LayerZero fee and the delay. `fillDeadline` covers the mint and the OFT `send`. LayerZero finality is after `fill`.
- **Fast buy:** a separate order, priced off inventory reserved on the receive chain. It uses a different price from the slow-buy mint.
- **Same-chain sell:** the price is the solver's later exit. Quote USDC or the native asset against the escrowed wst from Subtensor redeem previews, minus the OFT and unwrap haircut.

## Risks (agreed design)

- Non-upgradeable settlers: the delivery instruction and same-chain `fill` land on the next settler addresses.
- Vault pause / recovery / hotkey migration bricks A and slow-buy fills until refund.
- Exact fill amount vs min vault mint (solver dust). The slow-buy `sharedDecimals` remainder returns to the executor in the same transaction.
- Slow buy: the user waits after `fill` until the OFT credits. A `send` that never credits stays filled. Recovery is an OFT problem.
- The delivery instruction stays out of `subtensorData`'s first slot. Open reverts when that word is greater than 2.
- A fast order the solver can no longer fill refunds. The order that was signed stays the fast order.
- `payTo` must not be the settler. A same-chain fill included in the bundle pays the solver twice.
- Same-chain release applies when `originChainId == destinationChainId`. A cross-chain fill, including the slow buy, waits on the root.

## Out of scope

- wst/USDC or wst/TAO Uniswap pools
- Vault mint or redeem inside `fill`. Subtensor `open` redeeming wst into USDC is block C, on the next settler.
- Paying a cross-chain fill on the origin. Cross-chain USDC is claimed on the settlement chain. Same-chain wst fills are paid inside `fill` and stay out of the bundle.
- Remote-chain vaults (OFT peers stay transfer-only)
- General same-chain intents for arbitrary tokens
- Choosing the fast or slow route inside `fill`. Each quote is a different signed order.
- Solver `SOLVER_ROLE` for third parties
- Partner-fee `openFor`
- Solver fee-waiver / allowlist on TaoAlphaSwap (solvers use their own batch)

---

*A and B are the built product: token-agnostic `fill`, vault composition in TaoAlphaSwap. Block C follows `intents-v2-high-level-design.md`: slow buy, fast buy, inventory fill, and same-chain OFT sell, with Subtensor `open` redeeming wst into USDC.*
