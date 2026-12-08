# Epic A status & next steps (wst intents)

**As of:** 2026-11-05
**Scope:** Epic A only ([INTS-1233](https://tensoragroup.atlassian.net/browse/INTS-1233)). Epic B is [`wst-intents-b-status.md`](./wst-intents-b-status.md).
**Sources:** `main` on SC (`ad28bd3`), solver (`eb930fc`), UI (`39715a93`), BE (`f244e9b`), and wrapped-tao (`5d860aac`). The Jira column below is the 2026-10-19 snapshot.

---

## What Epic A is

Ethereum USDC/ETH → Subtensor `{wstTao, wstAlpha}` as a normal ERC-20 `outputToken`. Settlers stay token-agnostic. The solver acquires wst outside the settler in the same tx via **`SolverExecutor`**. The **executor** is `msg.sender` on `fill` (recorded filler / claim leaf), not the solver EOA.

**Why not multicall-as-solver:** a multicall-style filler would have been treated as the solver and paid as such. Shipped path is **`SolverExecutor`** + factory + `WstFillCallBuilder` — SC **PR [#167](https://github.com/tao-com-official/tao-intents-smart-contracts/pull/167)**; Jira **[INTS-1237](https://tensoragroup.atlassian.net/browse/INTS-1237)**.

---

## Jira vs code (read this first)

| Bucket | Jira (2026-10-19) | Reality on `main` (2026-11-05) |
|---|---|---|
| SC core (settlers, docs, executor, testnet deploy, registry, CI open-intent) | **Done / Ready for Deploy** | Still matches. Testnet FullSettlers were redeployed 2026-11-03 for `refundTo` (registry `0.18.0`, [#181](https://github.com/tao-com-official/tao-intents-smart-contracts/pull/181)). That is not an Epic A settler change. |
| Solver quote/fill/arch/integration (INTS-1238–1247 except gaps below) | Mostly **To Do** | **Still on solver `main`** via [INTS-1324](https://tensoragroup.atlassian.net/browse/INTS-1324) / [#293](https://github.com/tao-com-official/tao-intent-solver/pull/293) and [INTS-1325](https://tensoragroup.atlassian.net/browse/INTS-1325) / [#297](https://github.com/tao-com-official/tao-intent-solver/pull/297) + `architecture/wst-intents.md`. No later commit removed it. **Close the stale To Do tickets.** |
| Solver sweep claimed USDC ([INTS-1288](https://tensoragroup.atlassian.net/browse/INTS-1288)) | To Do | Still no `sweep` call in the solver. |
| Sweep service leftovers ([INTS-1336](https://tensoragroup.atlassian.net/browse/INTS-1336)) | Ready for Dev | Still no executor-balance worker in the backend. |
| Prod executor deploy ([INTS-1305](https://tensoragroup.atlassian.net/browse/INTS-1305)) | To Do | Still open. Chain `964` has `solverExecutor`, `solverExecutorFactory`, and `wstFillCallBuilder` null. Stage `945` lists both executors. |
| wstAlpha 1-rao truncate ([INTS-1358](https://tensoragroup.atlassian.net/browse/INTS-1358)) | Awaiting / In Dev Review | **Vault code is on wrapped-tao `main`.** `deposit` accepts a 1-rao short readback (`_alphaQuotedForDeposit` = `alphaAmount - 1`), merged in [#30](https://github.com/tao-com-official/wrapped-tao-smart-contracts/pull/30) via `fix/alpha-added-tolerance`. No deploy of that bytecode onto `945` is in git. The solver still adds 1 rao (`crates/solver-types/src/wst.rs`). |
| BE registry / indexer / track wstAlpha | Was In Dev Review | **On BE `main`.** [#143](https://github.com/tao-com-official/cross-swap-backend-service/pull/143), [#144](https://github.com/tao-com-official/cross-swap-backend-service/pull/144). BE `main` pins intents-registry `0.18.0`. Stage `945` `contracts.wstTao` is `0x1c6787ED806829d1b5168C96640c7D8953D67d54`. Chain `964` `wstTao` and `wstAlphaRegistry` are still null. |
| UI (INTS-1248–1253) | To Do | **Still not started.** No `wstTao` / `wstAlpha` references under `cross-swap-ui` `src/`. |
| BE intake / quotes | To Do | **Merged.** [#158](https://github.com/tao-com-official/cross-swap-backend-service/pull/158) ([INTS-1255](https://tensoragroup.atlassian.net/browse/INTS-1255)), [#157](https://github.com/tao-com-official/cross-swap-backend-service/pull/157) ([INTS-1257](https://tensoragroup.atlassian.net/browse/INTS-1257)). |
| Rollout checklist / E2E docs | To Do | **Written, not executed.** [#162](https://github.com/tao-com-official/cross-swap-backend-service/pull/162) is the `DEPLOYMENT.md` checklist ([INTS-1258](https://tensoragroup.atlassian.net/browse/INTS-1258)). [#163](https://github.com/tao-com-official/cross-swap-backend-service/pull/163) is `docs/wstx-intents-testnet-runbook.md` ([INTS-1259](https://tensoragroup.atlassian.net/browse/INTS-1259)). The runbook does not arm an alert. `WST_ALPHA_REGISTRY_INDEXER_ENABLED` stays off until the migration is applied. |

### Backend review decisions (still apply)

| Topic | Decision |
|---|---|
| wstTao USD (BE prices) | `TAO/USD × stakePerUnit / 1e18`; empty vault (`stakePerUnit == 0`, no units) → 1:1; insolvent vault returns no price; no CMC pin |
| wstAlpha discovery | Keep registry **indexer** + `GET /api/v1/intents/wst-alpha` ([INTS-1322](https://tensoragroup.atlassian.net/browse/INTS-1322)) |
| Intent history labels | Do **not** ship BE `outputTokenSymbol` / netuid enrichment. [INTS-1256](https://tensoragroup.atlassian.net/browse/INTS-1256) has no merge on BE `main`. |

---

## Status by area

### SC — testnet done, prod executor not published

| Key | Note |
|---|---|
| [INTS-1235](https://tensoragroup.atlassian.net/browse/INTS-1235) Verify settlers | Done for wst. Later `refundTo` redeploy is a separate layout. |
| [INTS-1236](https://tensoragroup.atlassian.net/browse/INTS-1236) Intent tooling & docs | Done |
| [INTS-1237](https://tensoragroup.atlassian.net/browse/INTS-1237) Solver executor + fill builder | Done. PR #167 |
| [INTS-1304](https://tensoragroup.atlassian.net/browse/INTS-1304) Deploy executor (testing) | Done. Stage `945` factory `0x945B9023df38Ad985B80c3B4E7B7FB39C57b518c`, executors `0x2690…bF0B` and `0x1521…3791`, builder `0x7a72…5e6a` |
| [INTS-1321](https://tensoragroup.atlassian.net/browse/INTS-1321) Add contracts to registry | Done. Package `0.18.0` |
| [INTS-1323](https://tensoragroup.atlassian.net/browse/INTS-1323) GitHub action open wstX intents | Done |
| [INTS-1305](https://tensoragroup.atlassian.net/browse/INTS-1305) Deploy executor (prod) | **Open.** `964` executor fields are null. Deploy notes for `SOLVER_ROLE` grants are in [#183](https://github.com/tao-com-official/tao-intents-smart-contracts/pull/183). |

### Solver — code on `main`; sweep still open

| Key | Note |
|---|---|
| [INTS-1238](https://tensoragroup.atlassian.net/browse/INTS-1238) Register wst tokens | Done |
| [INTS-1239](https://tensoragroup.atlassian.net/browse/INTS-1239)–[1247](https://tensoragroup.atlassian.net/browse/INTS-1247) health, quote, fill, gas, PnL, tokens API, integration, arch | **On `main`.** Jira was To Do on 2026-10-19 — close those tickets if it still is. |
| [INTS-1288](https://tensoragroup.atlassian.net/browse/INTS-1288) Sweep claimed USDC from executor | Not in the solver. Post-claim `sweep(usdc)` on the settlement chain. |
| [INTS-1358](https://tensoragroup.atlassian.net/browse/INTS-1358) Subtensor truncate / wstAlpha | Vault tolerance is in source. Solver pad is still `+ 1` rao. |

### Backend — quotes and intake merged; rollout not turned on

| Key | Note |
|---|---|
| [INTS-1322](https://tensoragroup.atlassian.net/browse/INTS-1322) Track wstAlpha available | **On `main`.** [#143](https://github.com/tao-com-official/cross-swap-backend-service/pull/143): registry indexer + `GET /api/v1/intents/wst-alpha` + migration `0035_wst_alpha_vaults`. Flag `WST_ALPHA_REGISTRY_INDEXER_ENABLED` default off. |
| [INTS-1254](https://tensoragroup.atlassian.net/browse/INTS-1254) Token registry / wstTao identity | **On `main`.** [#144](https://github.com/tao-com-official/cross-swap-backend-service/pull/144). `964` `contracts.wstTao` is still null. |
| [INTS-1256](https://tensoragroup.atlassian.net/browse/INTS-1256) Indexer: wst intent fills | **Not merged.** Do not ship symbol/netuid decoration. |
| [INTS-1255](https://tensoragroup.atlassian.net/browse/INTS-1255) Quote brokerage | **Merged** [#158](https://github.com/tao-com-official/cross-swap-backend-service/pull/158) |
| [INTS-1257](https://tensoragroup.atlassian.net/browse/INTS-1257) FE-notify / intake | **Merged** [#157](https://github.com/tao-com-official/cross-swap-backend-service/pull/157) |
| [INTS-1258](https://tensoragroup.atlassian.net/browse/INTS-1258) Rollout checklist | **Merged** [#162](https://github.com/tao-com-official/cross-swap-backend-service/pull/162). Checklist is in `DEPLOYMENT.md`. The flag and mainnet addresses are not turned on. |
| [INTS-1259](https://tensoragroup.atlassian.net/browse/INTS-1259) E2E / monitoring (A) | **Runbook merged** [#163](https://github.com/tao-com-official/cross-swap-backend-service/pull/163). No alert. |
| [INTS-1336](https://tensoragroup.atlassian.net/browse/INTS-1336) Sweep service — executor balances | Not in the backend. |

### UI — all To Do

[INTS-1248](https://tensoragroup.atlassian.net/browse/INTS-1248)–[1253](https://tensoragroup.atlassian.net/browse/INTS-1253): asset model, cross-chain buy, A-sell guard, signing, history, mainnet readiness. No wst references on UI `main` as of `39715a93`.

---

## How to proceed

1. **Jira hygiene:** Close merged BE [#143](https://github.com/tao-com-official/cross-swap-backend-service/pull/143) / [#144](https://github.com/tao-com-official/cross-swap-backend-service/pull/144) / [#157](https://github.com/tao-com-official/cross-swap-backend-service/pull/157) / [#158](https://github.com/tao-com-official/cross-swap-backend-service/pull/158) and the checklist/runbook tickets if Jira is still To Do. Close stale solver To Dos (1239–1247). Leave [INTS-1256](https://tensoragroup.atlassian.net/browse/INTS-1256) closed or retargeted away from symbol/netuid decoration.
2. **Rollout, not more BE code:** Follow `DEPLOYMENT.md` "Rollout: wstX support in intents". Apply `0035_wst_alpha_vaults`, then set `WST_ALPHA_REGISTRY_INDEXER_ENABLED`. Publish mainnet `contracts.wstTao` and `wstAlphaRegistry` only when those proxies exist. Chain `964` is still null.
3. **UI:** start [INTS-1248](https://tensoragroup.atlassian.net/browse/INTS-1248)+ against the staging solver.
4. **Ops:** [INTS-1305](https://tensoragroup.atlassian.net/browse/INTS-1305) prod executor deploy. [INTS-1288](https://tensoragroup.atlassian.net/browse/INTS-1288) and [INTS-1336](https://tensoragroup.atlassian.net/browse/INTS-1336) are still unbuilt.
5. **Vault:** confirm the `945` wstAlpha bytecode is the post-#30 tolerance before removing the solver's `+ 1` rao pad.

---

## Explicitly out of scope here

Epic B (`TaoAlphaSwapV2`), Block C, settler bytecode changes for wst, partner-fee `openFor`.

---

## Quick links

| Item | Where |
|---|---|
| Jira epic | [INTS-1233](https://tensoragroup.atlassian.net/browse/INTS-1233) |
| Solver behavior | `tao-intent-solver` → `architecture/wst-intents.md` |
| SC executor PR | [#167](https://github.com/tao-com-official/tao-intents-smart-contracts/pull/167) |
| Solver wst PRs | [#293](https://github.com/tao-com-official/tao-intent-solver/pull/293), [#297](https://github.com/tao-com-official/tao-intent-solver/pull/297) |
| BE wstAlpha indexing | [#143](https://github.com/tao-com-official/cross-swap-backend-service/pull/143) (merged) |
| BE wstTao identity / prices | [#144](https://github.com/tao-com-official/cross-swap-backend-service/pull/144) (merged) |
| BE quote brokerage | [#158](https://github.com/tao-com-official/cross-swap-backend-service/pull/158) (merged) |
| BE FE-notify intake | [#157](https://github.com/tao-com-official/cross-swap-backend-service/pull/157) (merged) |
| BE rollout checklist | [#162](https://github.com/tao-com-official/cross-swap-backend-service/pull/162) (merged) |
| BE testnet runbook | [#163](https://github.com/tao-com-official/cross-swap-backend-service/pull/163) (merged) |
| Vault 1-rao tolerance | wrapped-tao [#30](https://github.com/tao-com-official/wrapped-tao-smart-contracts/pull/30) (merged; deploy onto `945` not in git) |
