# Epic B status — TaoAlphaSwapV2 (SC)

**As of:** 2026-11-05
**Scope:** smart-contract tasks. Checked against `tao-intents-smart-contracts` `main` (`ad28bd3`).
**On main:** [PR #177](https://github.com/tao-com-official/tao-intents-smart-contracts/pull/177) (`a1dd6e1`) and the fork-test redeploy [PR #178](https://github.com/tao-com-official/tao-intents-smart-contracts/pull/178) (`d4b766d`).

## Source

Jira keys OE-1260 through OE-1265. Spec text for the nine kinds is [`tao-alpha-swap-v2.md`](./tao-alpha-swap-v2.md).

## SC

| Import id | Task | Status | Note |
|-----------|------|--------|------|
| 200 | Implement `TaoAlphaSwapV2` core | **Done** | On `main`. `swap(SwapInstructions)`, nine kinds, no `fill`. Fee on the final asset; alpha-out fee taken in claimable native/wst before the alpha leg. wTAO → native is a plain unwrap (no fee). `Swapped.fee` is whole-unit bps only. |
| 201 | Registry-bound vault resolution | **Done** | wstTao is `i_wstTao`. wstAlpha is `vaultFor(netuid)` with recovery and same-netuid checks. Unit tests cover wrong vault, zero, recovery, and `vaultFor(0)`. |
| 202 | Path table for enabled routes | **Done** | All nine kinds covered in `test/integration/TaoAlphaSwapV2.t.sol`. TAO ↔ wstAlpha uses `depositFromTao` / `redeemToTao`. Same-netuid alpha stays in-kind. Cross-netuid reverts. |
| 203 | Unit + fork tests | **Partial** | Unit + mock integration are in place. Fork suite is `test/fork/suites/TaoAlphaSwapV2ForkSuite.sol` ([#178](https://github.com/tao-com-official/tao-intents-smart-contracts/pull/178)): deployment smoke plus native / wTAO / USDC swaps. It does not run a wstTao or wstAlpha leg. The prod fork skips while `taoAlphaSwapV2` is `0x0`. |
| 204 | Deploy scripts & coexistence notes | **Done** | `make deploy-tao-alpha-swap-v2`, README + [`tao-alpha-swap-v2.md`](./tao-alpha-swap-v2.md). |
| 205 | Publish V2 + vault address set | **Done for testnet** | Registry package `0.18.0`. Stage `945` `taoAlphaSwapV2` is `0x8078000c9c1b0d21323673958122b5738d43D189` (the [#178](https://github.com/tao-com-official/tao-intents-smart-contracts/pull/178) redeploy; `0x896e67D2C5410482db473134aE9c8db1dd81F88C` was `0.15.0`). Prod `964` stays `0x0`. `964` `wstTao` and `wstAlphaRegistry` stay null, so the deploy script still exits there. |

## Not in this note

- **Backend.** Not on BE `main`. `feat/wst-swap-quote` (pushed, five commits, not merged) adds vault preview/health reads and wst legs on `/api/v1/swaps/quote`. That is the start of tasks 207–208, not a shipped quote API.
- **UI.** `cross-swap-ui` `main` (`39715a93`) still submits V1 `TaoAlphaSwap`. No `TaoAlphaSwapV2` under `src/`.
- **Solver.** No Epic B product work. Solvers do not call this router.
