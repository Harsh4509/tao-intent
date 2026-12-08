# 🔐 Security Review — TaoAlphaSwap

---

## Scope

|                                  |                                                        |
| -------------------------------- | ------------------------------------------------------ |
| **Mode**                         | filename (deep review with `SubtensorStakingLib.sol`)   |
| **Files reviewed**               | `src/contracts/TaoAlphaSwap.sol`<br>`src/libraries/SubtensorStakingLib.sol` |
| **Confidence threshold (1-100)** | 75                                                     |
| **Auditor skill version**        | 3 (12 agents)                                          |

---

## Findings

[75] **1. Sub-RAO native remainder stranded on every alpha-buy path**

`SubtensorStakingLib.addStakeOnBehalf` · Confidence: 75 [agents: 1, 4, 5, 6, 8, 9, 10, 11]

**Description**
`stakeRao = receivedNativeWei / 1e9` discards up to 999,999,999 wei per `swapErc20ForAlpha` call with no refund; integration tests explicitly expect this dust (`expectedNativeDust`), recoverable only via privileged `claimFee`.

**Team response**
Accepted as intentional. The stranded amount is negligible (sub-1-RAO wei per fill) and does not justify an on-chain refund path. Dust that remains on the contract may be swept via `claimFee` together with protocol fees. No code change planned.

---

[75] **2. `claimFee` can sweep unledgered contract inventory beyond accrued fees**

`TaoAlphaSwap.claimFee` · Confidence: 75 [agents: 2, 5, 6, 8, 9, 11]

**Description**
Swap paths retain fees as raw balances with no on-chain accrual mapping; `FEE_CLAIMER_ROLE` can specify arbitrary `(tokens[], amounts[])` and withdraw mistaken transfers, rao dust, and fee balances in one call — requires compromised or malicious fee claimer, not a permissionless attack.

**Team response**
Accepted as intentional design. Swaps are atomic and `nonReentrant`; `claimFee` cannot intercept another user’s tokens mid-swap — it only moves balances already settled on the contract (protocol fees, sub-RAO dust, or accidental direct transfers). There is no realistic path for `FEE_CLAIMER` to compromise tokens actively being swapped in another transaction.

We are comfortable with `FEE_CLAIMER` having broad sweep rights over that inventory: accidental sends and dust may be claimed as fees, or claimed and returned to the sender off-chain. A separate on-chain rescue function or per-token fee ledger is not required. Trust in `FEE_CLAIMER_ROLE` (multisig / ops) is an explicit operational assumption.

---

## Findings List

| # | Confidence | Title |
|---|---|---|
| 1 | [75] | Sub-RAO native remainder stranded on every alpha-buy path |
| 2 | [75] | `claimFee` can sweep unledgered contract inventory beyond accrued fees |

---

## Leads

_Vulnerability trails with concrete code smells where the full exploit path could not be completed in one analysis pass. These are not false positives — they are high-signal leads for manual review. Not scored._

- **Zero intermediate DEX slippage on alpha routes (documented)** — `TaoAlphaSwap.swapErc20ForAlpha` / `TaoAlphaSwap.swapAlphaForErc20` — Code smells: `_swapExactInput(..., amountOutMinimum: 0)` on ERC20→wTAO hops; NatSpec L22–24 states slippage is enforced only on final alpha/ERC20 output — MEV/sandwich surface when `minAlphaOut` / `minTokenOut` is loose; intentional design, integrator responsibility.

- **Zero intermediate slippage on proxy native-out** — `TaoAlphaSwap._swapErc20ForNative` — Code smells: ERC20→wTAO hop uses `amountOutMinimum: 0` while sibling ERC20-out proxy branches use `_minGrossForNetProxy` — sandwich on intermediate leg; final `minAmountOut` may still pass on degraded execution.

- **Full unstake proceeds swapped without quote cap** — `TaoAlphaSwap.swapAlphaForErc20` — Code smells: `quotedTaoWei` is floor-only; entire `produced` balance is wrapped/swapped — test `test_swapAlphaForErc20_swaps_full_unstake_proceeds_not_quoted_minimum` confirms; users sizing `minTokenOut` from quote alone bear surplus MEV risk.

- **Missing post-fee slippage assert on ERC20-out alpha branch** — `TaoAlphaSwap.swapAlphaForErc20` — Code smells: native/wTAO branches `require(amountOut >= minTokenOut)`; ERC20 branch relies solely on `_minGrossForNet` ceiling math — defense-in-depth gap; no concrete bypass found at current fee tiers.

- **Missing post-fee slippage on proxy ERC20 delivery** — `TaoAlphaSwap._deliverProxyErc20Out` — Code smells: fee deducted then `safeTransfer` without `require(amountOut >= minAmountOut)` — same ceiling-only pattern as alpha ERC20-out.

- **Fee-on-transfer tokens documented but not enforced** — `TaoAlphaSwap.swapErc20ForAlpha` / `swapErc20ForErc20` — Code smells: NatSpec L19–20 disclaims non-standard ERC20s; pulls use nominal `amountIn` without balance-delta checks — FoT tokens can revert (DoS) or, if fee inventory of same token exists, consume commingled balances; no on-chain revert for FoT.

- **`recipientColdkey` sentinel asymmetry** — `TaoAlphaSwap.swapErc20ForAlpha` vs `_swapErc20ForNative` — Code smells: `bytes32(0)` maps to substrate coldkey on alpha buy but sends native to `msg.sender` on proxy native-out — integrator footgun if APIs are mixed.

- **`recipientColdkey` ignored on ERC20-out proxy routes** — `TaoAlphaSwap.swapErc20ForErc20` — Code smells: `_deliverProxyErc20Out` always sends to `msg.sender`; event logs `recipientColdkey` regardless — substrate delivery never occurs for ERC20 outputs.

- **Unvalidated mapped coldkey on alpha buy** — `TaoAlphaSwap.swapErc20ForAlpha` — Code smells: `mappedColdkey(msg.sender)` used without non-zero check (unlike `transferTaoToSubstrate`) — if mapping returns zero, alpha may route to invalid destination; self-harm trail.

- **Delegator hotkey asymmetry buy vs sell** — `TaoAlphaSwap.swapErc20ForAlpha` / `swapAlphaForErc20` — Code smells: buy uses admin `delegatorHotkey`; sell uses caller-supplied `delegatorHotkey_` — admin can redirect all buy-side delegation; trusted-role economics.

- **Fee timing asymmetry (input vs output)** — `TaoAlphaSwap.swapErc20ForAlpha` vs `swapAlphaForErc20` — Code smells: buy fees input with floor; sell fees output with ceiling gross-up — round-trip quote drift for integrators.

- **Exit fee base asymmetry by `tokenOut`** — `TaoAlphaSwap.swapAlphaForErc20` — Code smells: native/wTAO fee on `produced`; ERC20-out fee on post-DEX `grossOut` — protocol fee on ERC20 exits is sandwichable along with user output.

- **`claimFee` missing pause / reentrancy parity** — `TaoAlphaSwap.claimFee` — Code smells: swaps use `whenNotPaused` + `nonReentrant`; `claimFee` has neither — fee extraction possible while swaps frozen; callback reentry only with `FEE_CLAIMER_ROLE`.

- **`setRouter` accepts zero address** — `TaoAlphaSwap.setRouter` — Code smells: no validation unlike constructor — admin can DoS all DEX legs until reset.

- **Stale router ERC20 approvals** — `TaoAlphaSwap._swapExactInput` — Code smells: `forceApprove(router, amountIn)` without post-swap zeroing — malicious prior router retains allowance over fee inventory.

- **Precompile unit ambiguity (alpha vs RAO)** — `SubtensorStakingLib.addStakeOnBehalf` / `removeStakeFrom` — Code smells: `transferStake` amount param documented as RAO but code passes alpha delta from `getStake` — needs fork verification on live Subtensor stakingV2.

- **`addStake` called with zero `msg.value`** — `SubtensorStakingLib.addStakeOnBehalf` — Code smells: relies on precompile debiting holder EVM balance — mock diverges from production; fork invariant tests recommended.

- **Generic ERC20↔ERC20 pairs hard-revert** — `TaoAlphaSwap.swapErc20ForErc20` — Code smells: only pairs touching `NATIVE_TOKEN` or `i_WETH` supported — USDC→USDT etc. hit `InvalidCall`.

- **USDT-class approve compatibility** — `TaoAlphaSwap._swapExactInput` — Code smells: `forceApprove` may revert on tokens requiring zero-then-approve — swap DoS for specific pool tokens.

---

## Positive observations

- **Measured unstake proceeds** — `unstakeAndMeasureProceeds` uses balance delta, preventing stranded-native sweep attacks present in older settler patterns.
- **Post-fee slippage on native/wTAO alpha→token exits** — `require(amountOut >= minTokenOut)` enforced on direct-output branches.
- **Reentrancy on swap entrypoints** — all three swap functions use `nonReentrant`.
- **Restricted `receive()`** — only WETH unwrap and self-calls accepted.
- **Explicit product documentation** — fee-on-transfer disclaimer and intentional intermediate-slippage policy are now in contract NatSpec.

---

## Completeness

`Completeness: 14 unique (Contract, function) in raw, 14 covered in final.`

---

> ⚠️ This review was performed by an AI assistant. AI analysis can never verify the complete absence of vulnerabilities and no guarantee of security is given. Team security reviews, bug bounty programs, and on-chain monitoring are strongly recommended. For a consultation regarding your projects' security, visit [https://www.pashov.com](https://www.pashov.com)
