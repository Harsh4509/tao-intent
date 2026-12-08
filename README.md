## Foundry

**Foundry is a blazing fast, portable and modular toolkit for Ethereum application development written in Rust.**

Foundry consists of:

- **Forge**: Ethereum testing framework (like Truffle, Hardhat and DappTools).
- **Cast**: Swiss army knife for interacting with EVM smart contracts, sending transactions and getting chain data.
- **Anvil**: Local Ethereum node, akin to Ganache, Hardhat Network.
- **Chisel**: Fast, utilitarian, and verbose solidity REPL.

## Documentation

https://book.getfoundry.sh/

## Intent flows

Scripts and commands for **opening intents** (with and without swap), **filling intents** (with and without swap), and **sending funds to the settlement chain** are described in [script/INTENT_FLOWS.md](script/INTENT_FLOWS.md).

Quick commands:

- `make open-intent-round-robin` — no-swap intents across the testnet chains in round-robin order.
- `make open-intent-random-once` — one no-swap intent with random origin, random destination (different), and random amount.

Both open-intent helpers require a quoter URL (`QUOTER_API_BASE_URL_TESTNET` / `QUOTER_API_BASE_URL_MAINNET`, resolved to `QUOTER_API_BASE_URL` at runtime) in addition to the chain RPC URLs and the env-specific private key (`INTENTS_PRIVATE_KEY_TESTNET` / `INTENTS_PRIVATE_KEY_MAINNET`, resolved to `PRIVATE_KEY` at runtime).

### GitHub cron for random open intent

This repository includes `.github/workflows/open-intent-random-once.yml` that runs:

- every 2 hours (`0 */2 * * *`)
- manually via `workflow_dispatch`

The workflow executes `make open-intent-random-once`. Its secrets live in GitHub **environments**,
never as repository secrets (any writer can read a repository secret from their own branch):

- `testnet` environment (scheduled and testnet runs): `SEPOLIA_RPC_URL`, `ARBITRUM_SEPOLIA_RPC_URL`,
  `SUBTENSOR_EVM_TESTNET_RPC_URL`, `INTENTS_PRIVATE_KEY_TESTNET` (and
  `_2`…`_5` for other creators)
- `mainnet` environment (manual mainnet runs only; `main` branch only, needs a reviewer):
  `ETH_RPC_URL`, `BASE_RPC_URL`, `SUBTENSOR_EVM_RPC_URL`, `INTENTS_PRIVATE_KEY_MAINNET`

And these repository variables:

- `QUOTER_API_BASE_URL_TESTNET`
- `QUOTER_API_BASE_URL_MAINNET` (for manual mainnet runs)

Notes:

- The private key should correspond to the configured `defaultAdmin` used by `script/OpenIntent.s.sol`.
- That account must have enough gas token and USDC balances on the possible origin chains.
- CI resolves `QUOTER_API_BASE_URL` from `QUOTER_API_BASE_URL_TESTNET` or `QUOTER_API_BASE_URL_MAINNET` based on `INTENT_ENV`.
- CI resolves `PRIVATE_KEY` from `INTENTS_PRIVATE_KEY_TESTNET` or `INTENTS_PRIVATE_KEY_MAINNET` based on `INTENT_ENV`.

## Usage

### Build

```shell
$ forge build
```

### Test

```shell
$ forge test
```

### Coverage

- **`make hcoverage`** — Unit coverage (excludes fork tests), lcov report, then HTML report in `report/` with branch coverage.

#### Fork tests

Fork suites live under `test/fork/suites/` and are bound to env matrix configs in `test/fork/env/`. Thin wrappers under `test/fork/testnet/` and `test/fork/mainnet/` inherit the same suites.

| Role | Testnet | Mainnet |
|------|---------|---------|
| Origin | Sepolia (`SEPOLIA_RPC_URL`) | Ethereum (`ETH_RPC_URL`) |
| Destination | Subtensor 945 (`SUBTENSOR_EVM_TESTNET_RPC_URL`) | Subtensor 964 (`SUBTENSOR_EVM_RPC_URL`) |
| Root | Arb Sepolia (`ARBITRUM_SEPOLIA_RPC_URL`) | Base (`BASE_RPC_URL`) |

- **`make test-fork-testnet`** / **`make coverage-fork-testnet`** — Full behavioral suite on testnet (also used in CI).
- **`make test-fork-mainnet`** / **`make coverage-fork-mainnet`** — Same suites on mainnet (local only; not in CI).

**Topology smoke** (`TopologySmokeForkSuite`): read-only checks that fork each lane (origin FullSettler, destination TaoFullSettler, root RootSettler) and assert `chains.json` addresses, settlement wiring, and basic on-chain state. No transactions, solver keys, or funded wallets — useful as a cheap CI gate before behavioral open/fill/pause suites.


### Format

Solidity CI and the org `forge-fmt` gate pin Foundry **v1.5.0**. Match that locally so `forge fmt` does not churn against CI:

```shell
$ foundryup --install v1.5.0
$ forge fmt
```

### Gas Snapshots

```shell
$ forge snapshot
```

### Anvil

```shell
$ anvil
```

### Deploy process

Deployment is driven by `script/config/chains.json` and `make` targets. Set `PRIVATE_KEY` and RPC URLs in `.env` (see `.env.example`). Optional: `ETHERSCAN_API_KEY` for contract verification.

1. **Configure `script/config/chains.json`**  
   For each chain you use, the config must include at least:
   - `usdcAddress`, `defaultAdmin`, `settlementChainId`, `settlementChainUsdcAddress`
   - `rootSettlerAddress`: leave as `0x0` until the RootSettler is deployed on the settlement chain, then set the same address for every chain that settles to that chain
   - For LayerZero settlers: `layerZero.stargateAdapter`, `layerZero.dstEid`, `layerZero.slippageBps`
   - For chains that support fill-with-swap: `wETH`, `routerAddress` (and optionally `quoterAddress`)

2. **Deploy RootSettler on the settlement chain**  
   Only one RootSettler per settlement chain and settler mesh: V1 and V2 each get their own root, because a root registers one settler per origin chain. The V2 root goes in `rootSettlerV2Address`. After deployment, set that chain’s `rootSettlerAddress` in `chains.json`, and set the same value for every other chain that uses this settlement chain (same `rootSettlerAddress` for all of them).

```shell
make deploy-root-settler RPC_URL=<settlement_chain_rpc_url>
```

3. **Deploy FullSettler(s) per chain (by bridge type)**  
   Run the appropriate target for each origin/settlement chain; then update `chains.json` with the new `fullSettler` address for that chain.

   - **LayerZero** (e.g. Sepolia):

     ```shell
     make deploy-layerzero-settler RPC_URL=<chain_rpc_url>
     ```

   - **Settlement chain (same chain as RootSettler)** – e.g. Arbitrum Sepolia as settlement:

     ```shell
     make deploy-settlementchain-settler RPC_URL=<settlement_chain_rpc_url>
     ```

   - **TaoFullSettler** (Bittensor / TAO chain; LayerZero + subnet staking, same config as LayerZero). This command uses london evm version since Subtensor EVM does not have prevrandao support:

     ```shell
     make deploy-tao-settler RPC_URL=<chain_rpc_url>
     ```

   **RootSettler role grants (funds notification)**  
   After deploying settlers, grant roles on the **RootSettler** (on the settlement chain) so it can receive `fundsReceived` notifications:

  - **FUNDS_RECEIVED_CALLER** — Grant to the **SettlementChainFullSettler** address so it can call `fundsReceived(fromChain, bundleId, sentAtTimestamp, paymentAmount, feeAmount)` after transferring funds.

     ```shell
     cast send <ROOT_SETTLER_ADDRESS> "grantRole(bytes32,address)" $(cast call <ROOT_SETTLER_ADDRESS> "FUNDS_RECEIVED_CALLER()(bytes32)" --rpc-url <RPC_URL>) <SETTLEMENT_CHAIN_FULL_SETTLER_ADDRESS> \
       --rpc-url <RPC_URL> --private-key <PRIVATE_KEY>
     ```

  - **PAUSER_ROLE** — Grant to a fast-reacting pause key (EOA or low-threshold multisig, e.g. 2-of-3) on `RootSettler`, every `FullSettler`, and `TaoAlphaSwap`. `pause()` is gated on `PAUSER_ROLE`; `unpause()` stays on `DEFAULT_ADMIN_ROLE`, so a compromised pauser can only cause downtime and can never resume a broken system. The constructor already grants `PAUSER_ROLE` to `defaultAdmin`, so this grant is only needed to add the dedicated fast key. `TaoAlphaSwapV2` pauses the same way; the integrator reference is [assets/tao-alpha-swap-v2.md](assets/tao-alpha-swap-v2.md). V1 keeps serving alpha ↔ ERC-20 until cutover, and solvers must not call V2.

     ```shell
     cast send <CONTRACT_ADDRESS> "grantRole(bytes32,address)" $(cast call <CONTRACT_ADDRESS> "PAUSER_ROLE()(bytes32)" --rpc-url <RPC_URL>) <PAUSER_ADDRESS> \
       --rpc-url <RPC_URL> --private-key <PRIVATE_KEY>
     ```

  - **FEE_CLAIMER_ROLE** — Grant on `RootSettler` when a fee claimer is configured (`feeClaimer` in `chains.json`; starts at `0x0`). Gates `withdrawFees`; not granted in the constructor. Admin alone cannot withdraw fees.

     ```shell
     cast send <ROOT_SETTLER_ADDRESS> "grantRole(bytes32,address)" $(cast keccak "FEE_CLAIMER_ROLE") <FEE_CLAIMER_ADDRESS> \
       --rpc-url <RPC_URL> --private-key <PRIVATE_KEY>
     ```

   **LayerZero `lzCompose` (RootSettler)** — `RootSettler` stores the **LayerZero endpoint** and **trusted OFT/OApp** as immutable constructor parameters. Set `layerZero.layerZeroEndpoint` and `layerZero.trustedComposeOApp` in `script/config/chains.json` for the settlement chain before deploying so `lzCompose` only accepts calls from the endpoint with the expected `from` address.

   **Orphan fund recovery (`accountOrphanFunds`)** — If USDC arrives on RootSettler but `lzCompose` fails or is delayed, an admin can credit the funds manually. Each transfer is keyed by its LayerZero message GUID to prevent double-crediting when `lzCompose` later succeeds.

   1. On the **origin chain**, find the `sendFundsToSettlementChain` transaction hash (the Stargate `send()` call on the origin FullSettler).
   2. Open [LayerZero Scan](https://layerzeroscan.com) (testnet: use the testnet Scan) and search by that source transaction hash.
   3. On the message detail page, copy the `guid` field (`bytes32`, `0x` + 64 hex characters).
   4. Call `accountOrphanFunds(guid, fromChain, bundleId, sentAtTimestamp, paymentAmount, feeAmount, actualReceived)` on RootSettler with the values from the origin send context and the on-chain USDC amount received.

   If `lzCompose` later retries with the same GUID, accounting is idempotent (no second credit). Calling `accountOrphanFunds` again with the same GUID reverts with `RootSettler__AlreadyAccounted`.

4. **Set router and destination settlers**

   - **Router** — On each destination/settlement FullSettler that supports fill-with-swap, set the Uniswap router (use the `routerAddress` from `chains.json` for that chain):

    ```shell
    cast send <FULL_SETTLER_ADDRESS> "setRouter(address)" <ROUTER_ADDRESS> \
      --rpc-url <RPC_URL> --private-key <PRIVATE_KEY>
    ```

   - **Destination settler** — On each origin-chain FullSettler, register the settlement chain’s FullSettler so intents know where to bridge. Encode the settlement FullSettler address as `bytes32`: `0x000000000000000000000000` + the 40 hex chars of the address (lowercase, no `0x`). Example for address `0xA70762a196102da8379f384EE6e21fC52D736e33`:

     ```shell
     cast send <ORIGIN_FULL_SETTLER_ADDRESS> "setDestinationSettler(uint256,bytes32)" <SETTLEMENT_CHAIN_ID> 0x000000000000000000000000a70762a196102da8379f384ee6e21fc52d736e33 \
       --rpc-url <RPC_URL> --private-key <PRIVATE_KEY>
     ```

     Replace `<ORIGIN_FULL_SETTLER_ADDRESS>`, `<SETTLEMENT_CHAIN_ID>`, and the `bytes32` value with your origin settler, settlement chain id (e.g. `421614`), and the settlement chain’s FullSettler address encoded as above. Alternatively, the open-intent script sets the destination settler from config when it is missing (see [script/INTENT_FLOWS.md](script/INTENT_FLOWS.md)).

### Cast

```shell
$ cast <subcommand>
```

### Help

```shell
$ forge --help
$ anvil --help
$ cast --help
```
#   t a o - i n t e n t  
 