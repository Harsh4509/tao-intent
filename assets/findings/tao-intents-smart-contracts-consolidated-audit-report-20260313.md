# *Consolidated security review — tao-intents-smart-contracts*

**Sources:** Codex deep (2026-03-12), Fast deep (2026-03-11), Shallow (2025-03-10). Duplicates merged. Ordered **critical → high → medium** (impact / likelihood).

---

## Critical

### C1 — Claims for one bundle paid from next proposer’s bond

**Location:** `RootSettler.claim`, `proposeRootBundle`

**Summary:** No per-bundle bond reserve. After bundle N+1 is proposed, the contract’s bond balance is mainly N+1’s bond; claims for bundle N still pay from that pool → a valid prover can drain the **new** proposer’s bond.

**Team response**

- [ ] Acknowledged / [ ] Fixed / [ ] Risk accepted / [*] Invalid
- Notes: The original "new proposer bond theft" framing is invalid because claims are solver repayments proven by the bundle Merkle root, not proposer withdrawals. The actual issue is shared-liquidity accounting: claims can consume bond-backed liquidity, which can leave insufficient balance to refund `currentBondAmount` on the next proposal (especially after disputes when `currentBondAmount` is larger), creating proposal/liveness risk. Bonds should not act as transient claim liquidity. A possible fix is one root proposal to make sure that the root settler holds at least the total payout amount.

---

### C2 — `sendFundsToSettlementChain` was public → escrow / refund risk

**Location:** `FullSettler.sendFundsToSettlementChain`

**Summary:** Previously any caller could bridge escrowed USDC out, shrinking `balanceEscrowed` and risking failed refunds. **Fix:** `onlyRole(BRIDGER_ROLE)`; `defaultAdmin` receives `BRIDGER_ROLE` at deploy; admin can `grantRole(BRIDGER_ROLE, bridger)` for relayers.

**Team response**

- [ ] Acknowledged / [*] Fixed / [ ] Risk accepted / [ ] Invalid
- Notes: `BRIDGER_ROLE` on `sendFundsToSettlementChain`. Tests: `test_sendFundsToSettlementChain_reverts_without_bridger_role`, grant + success; Pausable / LayerZero refund test grants role to `RevertingReceiver`.

---

### C3 — Disputer may receive original proposer’s bond after accepted dispute

**Location:** `RootSettler.resolveDispute` → `proposeRootBundle`

**Summary:** When a dispute is accepted, the next proposal can refund the “previous proposer” with a bond amount that includes the original proposer’s stake → mis-attribution / theft of slashed bond.

**Team response**

- [ ] Acknowledged / [ ] Fixed / [ ] Risk accepted / [*] Invalid
- Notes: This is the intented behavior, the wrong root proposer is slashed and the proposer of the correct bundle get's both his bond and the wrong root's bond back.

---

### C4 — Coldkey not bound to opener (stake intents)

**Location:** `TaoFullSettler._transferInputTokens` (stake path)

**Summary:** `stakerColdkey` is user-supplied and not tied to `msg.sender`. If the precompile does not enforce ownership, stake can be pulled from the wrong account.

**Team response**

- [*] Acknowledged / [ ] Fixed / [ ] Risk accepted / [ ] Invalid
- Notes: Pending to review precompile additional validations.

---

### C5 — Protocol-fee vs escrow accounting mismatch

**Location:** `FullSettler.open`, `_collectInputTokens`

**Summary:** Escrow tracked net-of-fee while order amounts may still reflect gross → insolvency or refund reverts.

**Team response**

- Acknowledged / [*] Fixed / [ ] Risk accepted / [ ] Invalid
- Notes: We now track the fee per order. When we refund, we send back the fee as well and update the fees escrowed balance.

---

### C6 — Refund without on-chain fill proof → double payout

**Location:** `FullSettler.refund`

**Summary:** Origin may refund after deadline even if the order was already filled on the destination → user paid twice unless process forbids it or a fill proof exists on origin.

**Team response**

- Acknowledged / [ ] Fixed / [*] Risk accepted / [ ] Invalid
- Notes: This is an accepted risk on V1, mitigated by us controlling the backend worker which inits reu

---

## High

### H1 — Anyone can open dispute → lock claims and proposals

**Location:** `RootSettler.createDisputeRootBundle`

**Summary:** Unpermissioned disputes grief the system until admin resolves.

**Team response**

- Acknowledged / [ ] Fixed / [ ] Risk accepted / [*] Invalid
- Notes: This is an intented behavior in favor of openness. The bond is an incentive both to propose correct bonds, and to dispute incorrect

---

### H2 — Empty `postFillData` bricks every fill

**Location:** `TaoFullSettler._executeFill`

**Summary:** Unconditional `abi.decode` on empty bytes reverts all fill attempts until refund.

**Team response**

- Acknowledged / [*] Fixed / [ ] Risk accepted / [ ] Invalid
- Notes: Decode only when `postFillData.length != 0`; empty bytes use non-stake fill path. Tests: `test_fill_empty_postFillData_`* in `TaoFullSettler.t.sol`.

---

### H3 — Accepted dispute installs disputer’s repayment root

**Location:** `RootSettler.resolveDispute`

**Summary:** If admin accepts a dispute, disputer-chosen root can over-allocate (admin-dependent).

**Team response**

- Acknowledged / [ ] Fixed / [ ] Risk accepted / [*] Invalid
- Notes: This is the intented behavior. We trust our backend will resolve disputes correctly.

---

### H4 — lzCompose does not verify trusted compose sender

**Location:** `RootSettler.lzCompose`

**Summary:** Spoofed or untrusted `_from` can emit misleading `FundsReceived` / poison accounting.

**Team response**

- [ ] Acknowledged / [ ] Fixed / [ ] Risk accepted / [*] Invalid
- Notes:  lzCompose method is already gated via role, this role is given only to the layer zero expected caller.

---

### H5 — Compose payload reports nominal amount (slippage mismatch)

**Location:** `LayerZeroFullSettler._bridgeFundsToSettlementChain`, `RootSettler.lzCompose`

**Summary:** Reported amount may exceed what actually arrived after slippage → bad roots / accounting.

**Team response**

- [ ] Acknowledged / [*] Fixed / [ ] Risk accepted / [ ] Invalid
- Notes: We now send fees to settlement chain and take the short fall from expected to received amount out of the fees. We will control that our protocol fee is never below the max fee charged by layer zero. Fixed in #29

---

### H6 — Native payment allowed when output is not native

**Location:** `TaoFullSettler._executeFill`

**Summary:** Solver can satisfy token output orders with ETH incorrectly.

**Team response**

- [ ] Acknowledged / [*] Fixed / [ ] Risk accepted / [ ] Invalid
- Notes: Fixed in #30. We also allow auto wrap and unwrap of WETH or equivalent so solver can pay in WETH for outputs in native and viceversa.

---

## Medium

### M1 — Excess native refund uses 2300 gas → tx revert for contracts

**Location:** `LayerZeroFullSettler._bridgeFundsToSettlementChain`

**Summary:** Contract callers sending excess native can hit failing refund + `require(success)` → bridge call DoS.

**Team response**

- Acknowledged / [ ] Fixed / [*] Risk accepted / [ ] Invalid
- Notes: The caller of this method will always be an EoA, but we should document it.

---

### M2 — Malformed compose payload can block channel

**Location:** `RootSettler.lzCompose`

**Summary:** Hard revert on bad `abi.decode` can stall ordered delivery until intervention.

**Team response**

- [ ] Acknowledged / [ ] Fixed / [*] Risk accepted / [ ] Invalid
- Notes: It is our smart contracts which generate the message. We will mantain it in sync.

---

### M3 — HyperLane does not notify RootSettler

**Location:** `HyperLaneFullSettler._bridgeFundsToSettlementChain`

**Summary:** Settlement balance may arrive without `fundsReceived`-style accounting.

**Team response**

- Acknowledged / [ ] Fixed / [*] Risk accepted / [ ] Invalid
- Notes: We are aware, hyperlane will not be used in production.

---

### M4 — Swaps without deadline

**Location:** `FullSettler._swapOnRouter`, `_swapTokens`

**Summary:** Mempool delay can worsen execution or increase reverts.

**Team response**

- [ ] Acknowledged / [*] Fixed / [ ] Risk accepted / [ ] Invalid
- Notes: Fixed in #32. We now add a deadline to the swap on input (InputOrderData) and fill (SwapData). 

---

### M5 — USDC blacklist DoS on claim / refund

**Location:** `RootSettler.claim`, `FullSettler.refund`

**Summary:** Push transfers revert for blacklisted recipients.

**Team response**

- Acknowledged / [ ] Fixed / [*] Risk accepted / [ ] Invalid
- Notes: We will ask auditors advice on how to handle this case.

---

### M6 — Reverting recipient griefs solver on native fill

**Location:** `TaoFullSettler._executeFill`

**Summary:** User-chosen recipient can revert; solver loses gas.

**Team response**

- Acknowledged / [ ] Fixed / [ ] Risk accepted / [*] Invalid
- Notes: Estimation will fail so solver should not send the transaction. The user will have to wait until the deadline to receive funds back.

---

### M7 — Direct USDC transfer not reflected in `balanceEscrowed`

**Location:** `FullSettler`

**Summary:** Stray USDC not sweepable via normal refund/bridge accounting.

**Team response**

- Acknowledged / [ ] Fixed / [*] Risk accepted / [ ] Invalid
- Notes: We could add a rescue method but it's hard to track what belongs to that case. I think safer is to just accept it, it is not intended anyway.

---

## Summary — all findings

Keep this column in sync when you change **Team response** above. Values: **Acknowledged** · **Fixed** · **Risk accepted** · **Invalid**


| ID  | Severity | Title                                                                | Response      |
| --- | -------- | -------------------------------------------------------------------- | ------------- |
| C1  | Critical | Claims for one bundle paid from next proposer’s bond                 | Invalid       |
| C2  | Critical | `sendFundsToSettlementChain` gated by `BRIDGER_ROLE` (was public)    | Fixed         |
| C3  | Critical | Disputer may receive original proposer’s bond after accepted dispute | Invalid       |
| C4  | Critical | Coldkey not bound to opener (stake intents)                          | Acknowledged  |
| C5  | Critical | Protocol-fee vs escrow accounting mismatch                           | Fixed         |
| C6  | Critical | Refund without on-chain fill proof → double payout                   | Risk accepted |
| H1  | High     | Anyone can open dispute → lock claims and proposals                  | Invalid       |
| H2  | High     | Empty `postFillData` bricks every fill                               | Fixed         |
| H3  | High     | Accepted dispute installs disputer’s repayment root                  | Invalid       |
| H4  | High     | lzCompose does not verify trusted compose sender                     | Invalid       |
| H5  | High     | Compose payload reports nominal amount (slippage mismatch)           | Fixed         |
| H6  | High     | Native payment allowed when output is not native                     | Fixed         |
| M1  | Medium   | Excess native refund uses 2300 gas → tx revert for contracts         | Risk accepted |
| M2  | Medium   | Malformed compose payload can block channel                          | Risk accepted |
| M3  | Medium   | HyperLane does not notify RootSettler                                | Risk accepted |
| M4  | Medium   | Swaps without deadline                                               | Fixed         |
| M5  | Medium   | USDC blacklist DoS on claim / refund                                 | Risk accepted |
| M6  | Medium   | Reverting recipient griefs solver on native fill                     | Invalid       |
| M7  | Medium   | Direct USDC transfer not reflected in `balanceEscrowed`              | Risk accepted |


---

> AI-assisted consolidation; not a substitute for formal audit or bug bounty.

