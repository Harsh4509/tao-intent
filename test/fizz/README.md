# Fizz Suite

## What Is Here

- `Base.sol`: shared setup, deployed contract references, actors, helpers, and ghost state
- `Snapshots.sol`: before/after state capture used by properties
- `Properties.sol`: global and function-specific invariants
- `handlers/`: protocol actions exposed to the fuzzers
- `utils/`: assertions, clamping, string helpers, and logging
- `FuzzTester.sol`: main Echidna/Medusa fuzzing entry point
- `FoundryTester.sol`: Foundry harness for quick debugging and local repros

## Inheritance Chain

```
Base (is Clamp)
        └─► Snapshots (is Base)
              └─► Properties (is PropertiesAsserts, Snapshots)
                    └─► <Contract>Handler (is Properties)   — one per target contract
                          └─► Handlers (is <all handlers>)  — aggregator + actor switching
                                ├─► FuzzTester (is Handlers)       — Echidna/Medusa entry point
                                └─► FoundryTester (is Test, Handlers) — Foundry quick debug/PoC entry point
```

## Related Paths Outside This Directory

- `../../fizz_data/`: local corpus, crytic-export, and logs. Gitignored.
- `../../echidna.yaml`: Echidna config
- `../../medusa.json`: Medusa config

## How To Run

From the project root. `FOUNDRY_PROFILE=fuzz` turns `via_ir` off for the fuzzer build. `FullSettlerV2`, `OftFullSettlerV2`, and `TaoFullSettlerV2` still compile with IR, because `[profile.fuzz]` inherits the default `compilation_restrictions`.

```bash
forge test --match-contract FoundryTester
FOUNDRY_PROFILE=fuzz echidna . --contract FuzzTester --config echidna.yaml
FOUNDRY_PROFILE=fuzz medusa fuzz --config medusa.json
```

## How To Read The Suite

Recommended order:

1. `README.md`
2. `Base.sol`
3. `handlers/Handlers.sol`
4. individual handler files under `handlers/`
5. `Snapshots.sol`
6. `Properties.sol`
7. `utils/` when you need to understand helper behavior
8. `FuzzTester.sol`
9. `FoundryTester.sol`
