# wstX pre-production test plan

**As of:** 2026-11-05

What has to pass before the Subtensor `wstTao` / `wstAlpha` / `wstAlphaRegistry` addresses are the ones we hand to the client as production. Testnet vaults, the registry, and `wstTao` are already deployed and A/B testing has started. This note is the order of the remaining proof, and what a mainnet deploy is for.

Related:

- Blocks A / B / C as products: [`wst-intents-integration.md`](./wst-intents-integration.md)
- A + B decisions: `wrapped-tao-smart-contracts` `docs/wst-intents-ab-decisions.md`
- Epic A status: [`wst-intents-a-status.md`](./wst-intents-a-status.md)
- Epic B (TaoAlphaSwapV2) status: [`wst-intents-b-status.md`](./wst-intents-b-status.md)
- Solana wTAO runbook: `wrapped-tao-smart-contracts` `docs/solana-oft-mainnet-deploy.md`

## Decision

Deploy the production vaults **once**, with the hotkey, names, and symbols we intend to keep. Keep that set dark until a manual LayerZero round-trip passes. A second “throwaway” mainnet set on the real hotkey burns the seed stake and, once anyone bridges it, is a migration.

Block C (the slow buy, the fast buy, and the same-chain OFT sell) does **not** have to pass before these addresses are official. What has to pass is a manual OFT round-trip, called **C0** below. Solana is the same kind of test on the same Subtensor origin. It does not gate the EVM decision.

## What each lane proves

| Lane | Where it runs | Pass | Production deploy? |
|---|---|---|---|
| **A — intents** | Testnet. Fills already work. | One live wstTao fill and one live wstAlpha fill: quote, open, solver mint-and-fill. One unfilled order refunds. | No. Prod `SolverExecutor` is go-live, not a bridge test. |
| **B — TaoAlphaSwapV2** | Fork against the testnet vaults, plus a few live swaps. | The nine v1 `SwapKind`s. Same-netuid alpha stays in-kind. Cross-netuid, wst↔wst, and Alpha↔wstTao stay deferred (see decisions doc). | No. Testnet router on chain `945` is `0x896e67D2C5410482db473134aE9c8db1dd81F88C`. Prod `964` stays unset. |
| **C0 — OFT wiring** | Subtensor mainnet origin + an Ethereum peer. | A team wallet bridges dust Subtensor → Ethereum → Subtensor. Amounts match after shared-decimals dust. Pausing deposits does not block the bridge. | Yes. LayerZero no longer supports Subtensor EVM testnet, so this is the only way to prove the pathway. |
| **S — Solana** | Same Subtensor origin. New OFT stores on the existing Solana program. | After C0: Subtensor ↔ Solana, then Ethereum ↔ Solana. | Same origin. No new Solana program. No new vault. See [Solana](#solana-program-vs-store). |

`wstAlphaRegistry` is an EVM index. A and B resolve `vaultFor(netuid)` from it. A pure bridge test does not read it. Solana does not get a registry. If these vaults are the official ones, deploy the registry in the same window and register the vaults before any router or solver is pointed at production.

## Order

```mermaid
flowchart LR
  A["A testnet fills"] --> B["B fork plus a few live swaps"]
  B --> Dark["Dark mainnet origin"]
  Dark --> C0["C0 Ethereum round-trip"]
  C0 --> Keep{"Keep these addresses?"}
  Keep -->|yes| Live["Unpause, point solver and UI"]
  Keep -->|no| Trash["Trash before any external holder"]
  C0 --> S["Solana stores on the same origin"]
```

1. **Finish A on testnet.** Quote → open → fill for wstTao and for one wstAlpha, plus one refund. Prod executor, sweeps, and the UI are outside this gate.
2. **B against the vaults just deployed.** Unit and mock coverage of the nine kinds is in (`test/integration/TaoAlphaSwapV2.t.sol`). The missing piece is a fork suite against live `wstTao` / `wstAlpha` / the registry. V1 still has `TaoAlphaSwapForkSuite`; v2 does not. Live, three swaps are enough: USDC → wstTao, TAO → wstAlpha, wstAlpha → USDC.
3. **Dark mainnet origin, official parameters.** `wstTao` proxy, `wstAlphaRegistry`, and one or two `wstAlpha` vaults. Real hotkey, real name and symbol. Do not call `freezeUpgrades()`. Each alpha vault locks the seed stake (deploy doc: 0.025 TAO, minted to `0xdead`, not redeemable; the figure tracks the nominator floor). Team-deposit a small real amount, bridge it in step 4, then pause deposits until go-live. Pause does not stop OFT or redeem, so the team deposit has to happen before the pause. Do not publish the addresses, add them to the public token list, or point the solver at them. An unpublished mainnet address is still callable; the pause is the lock.
4. **C0 on that dark set.** Ethereum `wstTaoBasicOFT` and `wstAlpha` peers, `setPeer` both ways, one dust round-trip per token. Default OFT `sharedDecimals = 6` quantizes a bridge to 1e12 token-wei. Dust left on the source is still redeemable on Subtensor. This is the gate for keeping the addresses.
5. **Only then call them official.** Transfer ownership to the multisig, unpause, register in the intents registry, then prod executor and UI. `freezeUpgrades()` waits until C0 has passed. Freezing is permanent. Peer config survives it; a bytecode bug does not.
6. **Solana after C0, on the same origin.** One wstTao store and one store per wstAlpha vault. No premint: every Solana unit is backed by a Subtensor deposit, same rule as wTAO. Wire Subtensor ↔ Solana, then Ethereum ↔ Solana. That last leg is another peer on the store, not a new vault. It can land after the EVM addresses are already official.

## Solana: program vs store

The existing wTAO Solana deploy is two objects. Only the program is shared.

| Object | What it is | Reuse for wst? |
|---|---|---|
| **Program** | `solana program deploy` of LayerZero's generic OFT program (`solana-oft/`). The binary does not mention wTAO. It mints or burns whichever SPL mint an OFT Store points at. This is the expensive deploy. | Yes. Do not deploy the program again. |
| **OFT Store + SPL mint** | One account pair per token, created with `lz:oft:solana:create` against that program. The store PDA is derived from a fresh escrow key, so one program holds many stores. wTAO already has its store and mint. | No. wstTao gets its own store and mint. Each wstAlpha vault is a different ERC-20, so each gets its own store and mint. |

A Solana store is not a vault. It cannot deposit or redeem stake. Supply changes only when a LayerZero message mints or burns.

LayerZero treats each store as its own app. Peer config is stored on the store (`PEER_SEED`, the store address, the remote endpoint id), not on the program. wTAO's existing `setPeer` points Subtensor wTAO at the wTAO store. A wstTao message does not arrive there. Each new token is still wired in both directions:

- Subtensor wstTao `setPeer` → the new wstTao store, and that store `setPeer` back.
- The same pair for each wstAlpha vault and its store.
- Later, Ethereum: the Ethereum BasicOFT and that same Solana store peer each other. Second peer on the store. No new program, no new vault.

This matches the EVM side. On Ethereum, wstTao is a new `wstTaoBasicOFT` plus `setPeer`, not a reuse of the wTAO contract. On Solana, skip the new program, create the store, then `setPeer`.

Tooling catch: `solana-oft` writes a single `deployments/<network>/OFT.json`. A second `lz:oft:solana:create` on that network overwrites the file. The first store stays on-chain. Record the wTAO store address before creating the next one.

## What this plan does not include

- A disposable mainnet set that we plan to replace. A second vault is a new coldkey, so the constructor allows it, but anyone who bridged the first token holds the wrong asset. The seed stake and the LayerZero wiring are only saved if no outsider bridges before the keep-or-trash call.
- Block C. The slow buy (Subtensor fill, then OFT to the user), the fast buy, and the same-chain sell (the user escrows the OFT, and `fill` releases it on that chain) are a later intent product. The settler accepts the fast buy and the same-chain sell from deploy. Official tokens do not require any of them. C0 is only the manual round-trip.
- Turning on production wst intents in the same change as the dark deploy. A stays on testnet until step 5.
- A Solana registry.
- v1 routes that B already defers: cross-netuid alpha → wstAlpha, wst↔wst, Alpha↔wstTao.
