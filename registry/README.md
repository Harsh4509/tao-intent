# Intents Registry — single source of truth

Machine-readable registry of every value external services must keep in sync with these
contracts. Consumers: `cross-swap-ui`, `cross-swap-backend-service`, `tao-intent-solver`,
`tao-intents-observability`, `browser-extension`. Motivating incident: the FE hardcoded a stale
`ONCHAIN_ORDER_DATA_TYPEHASH` and every `open()` reverted (`docs/subtensor-data-migration.md`).

## Generated vs hand-edited

**Never edit generated files** — regenerate with `make registry` (CI fails PRs where
regeneration changes anything, so a contract/config change must ship with its registry update).

| Path | Source | How |
|---|---|---|
| `contracts/typehashes.json` | generated | `script/registry/ExportRegistry.s.sol` reads deployed-in-simulation getters; preimage asserted in the same compilation unit. `ONCHAIN_ORDER_DATA_TYPEHASH` is V1. `ONCHAIN_ORDER_DATA_TYPEHASH_V2` is `FullSettlerV2` and is not a replacement. |
| `contracts/{constants,roles,enums}.json` | generated | same forge script |
| `contracts/abis/*.json` | generated | `script/registry/export-abis.mjs` from `forge build` output, contract list = `script/ci/settler-abi-contracts.json`. V2 settlers are `FullSettlerV2`, `OftFullSettlerV2`, `TaoFullSettlerV2`, and `RootSettlerV2`. |
| `contracts/{errors,events,structs}.json` | generated | same script; selectors/topic0 via `cast keccak`; struct layouts via `script/registry/StructAbiHelper.sol`. These stay the V1 shapes. `InputOrderDataV2` and `OrderDataV2` are extra keys in `structs.json`. |
| `contracts/{errors,events}-v2.json` | generated | same script, from the four V2 settlers only. `IntentFilled` has a different signature, so those contracts are not emitters in `events.json`. |
| `chains/*.json`, `environments/*.json` | generated | `script/registry/build-chains.mjs` = `script/config/chains.json` (addresses + operational role holders — `solver` is the full address list; `bridger`, `refunder`, `proposer`, `disputeResolver`, `pauser` stay one address — hand-edited SSOT) ⊕ `script/config/chains.meta.json` (identity/env/EIDs/precompiles). `operationalRoles.solverExecutor` is published as `contracts.solverExecutor` (address array, or null). `fullSettlerV2` and `rootSettlerV2` (from `fullSettlerV2` / `rootSettlerV2Address`) publish the V2 mesh beside V1; V2 has its own root because a root registers one settler per origin chain. Also publishes `taoAlphaSwapV2`, `solverExecutorFactory`, `wstFillCallBuilder`, `wstTao`, and `wstAlphaRegistry`. `taoAlphaSwapV2` is Subtensor-only. Missing keys are null. |
| `index.json` | generated | `script/registry/validate.mjs` (sha256 manifest, deterministic — no timestamps) |
| `consumers.json` | **hand-edited** | consumer repo → paths map for dispatch/notifications |
| `package.json` | hand-edited | bump `version` whenever registry content changes (CI-enforced once the gate is wired org-wide) |

## Consuming

- **npm (TS repos):** `@tao-com-official/intents-registry` from GitHub Packages; commit the
  files your sync script generates so production builds need no registry auth.
- **Release tarball (solver/CI):** pin a `registry-vX.Y.Z` release; vendor the JSONs.
- Never read values at runtime from this repo's git URL at a floating ref.

Versioning: MAJOR = typehash/struct/event/enum breaking change; MINOR = new chain/contract or
address change on an existing chain; PATCH = metadata only.

## Known gaps (nulls, pending verification)

- Mainnet `operationalRoles` in the registry come from `chains.json`; observability may track additional holders not listed there.
- `pauser` is still the same address as `defaultAdmin` on every chain (functional placeholder). It must be repointed to a dedicated low-threshold multisig and granted `PAUSER_ROLE` on-chain; `PAUSER_ROLE` only exists on contracts deployed after the role was added.
- 964 `taoAlphaSwap` missing from chains.json; 945 own LayerZero EID unknown.
- Stage `operationalRoles.solver` lists two wallets in `chains.json` (`SOLVER_ADDRESS`, then `SOLVER_2`).
- `deployBlock`/`deployTx` per contract not yet captured (planned field).
- Prod Subtensor (`964`) and Base (`8453`) list the same `solverExecutorFactory` and `solverExecutor`. `964` also lists `wstFillCallBuilder`, `wstTao`, and `wstAlphaRegistry`. Base does not list those three. Stage Subtensor (`945`) has the stage factory, executors, builder, `wstTao`, and `wstAlphaRegistry`. Ethereum Sepolia (`11155111`) publishes `wstTao` and `wstAlphaRegistry` for the transfer-only OFT and the basic registry. Arb Sepolia (`421614`) has the matching factory and executors. `wstFillCallBuilder` and `taoAlphaSwapV2` are Subtensor-only. `taoAlphaSwapV2` is deployed on stage (`945`) and still the zero address on prod (`964`). Factory and every `solverExecutor` must be identical on Subtensor and that env's settlement chain.

## Not in the registry (by design)

**Anything token-related.** The registry holds only values born in contract PRs. The token
list (supported tokens, subnet tokens, decimals, tUSDC→USDC pricing stand-ins, CMC/CoinGecko
price ids) is born in the solver — it lives as a single hand-edited tokenlist in the
`tao-intent-solver` repo, published/served from there and vendored by UI/BE at build time.
The only token facts here are USDC and wrapped-native per chain, because the settlers are
deployed with them (`chains/<id>.json` `tokens`). Also excluded: alert thresholds
(deliberately per-service), service URLs and secrets.
