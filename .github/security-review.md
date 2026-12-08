# Security review rules

The automated security review (`security-review / review`) reads this file from `main`. Each rule
below is a finding when a diff breaks it. Name the `file:line` and the attack: who calls what, with
which input, and what they take.

This repo holds the Solidity contracts for the intents bridge (`src/contracts`), their deploy and
operations scripts (`script/`) and the CI that runs those scripts with funded keys
(`.github/workflows`). Contracts hold user and solver funds in flight across chains, and a deployed
bug can't be patched in place. Treat any way to move funds, mint a fill, skip a refund or lock
funds as Important.

## Reentrancy

- Every external or public function that moves ETH, TAO or tokens, or calls an untrusted address
  (user, solver, `refundTo`, a token, a swap router, a precompile), keeps `nonReentrant` and follows
  checks-effects-interactions: state (intent status, balances, nonces) is written before the call.
- A new external call in a function that lacked one needs the guard too. Read-only reentrancy
  counts: a view used by another contract must not read half-updated state mid-call.
- `call{value: …}` to an arbitrary address must handle failure explicitly. A failed refund must not
  mark the intent refunded.

## Access control and ownership

- Each state-changing function names its role (`onlyRole(...)`) or says in a comment why anyone may
  call it. Report a removed or weakened modifier, and a new privileged function without one.
- `DEFAULT_ADMIN_ROLE` grants, role admins, `pause`/`unpause`, fee and address setters are admin-only.
  Report a path where `SOLVER_ROLE`, `BRIDGER_ROLE`, `REFUNDER_ROLE`, `PROPOSER_ROLE` or
  `FUNDS_RECEIVED_CALLER` can reach admin effects.
- Role wiring in `script/config/chains.json` and the deploy scripts must not grant a role to an EOA
  or address it didn't have before without saying so in the PR. `verify-roles` checks testnet only.
- Constructors and initializers set every role; a contract must not deploy with no admin or with
  the deployer left as admin when the script intends otherwise.

## Upgradeability and proxies

- The settlers are not upgradeable today. Adding a proxy, `delegatecall`, `selfdestruct` or an
  upgrade path is Important on its own and needs the reason in the PR.
- If a proxy is added: initializers are protected (`initializer`, `_disableInitializers()` in the
  constructor), storage layout only appends, and `_authorizeUpgrade` is admin-only.
- A `delegatecall` or low-level `call` to an address taken from calldata is a finding.

## Signatures, replay and EIP-712 domains

- Any signed message (intent, order, permit, solver quote) binds chain id, the verifying contract,
  a nonce or order id that is consumed on use, and an expiry. Report a hash or typehash that drops
  one of these, or a signature check that isn't followed by marking it used.
- EIP-712 domains carry `name`, `version`, `chainId` and `verifyingContract`; a typehash string
  must match the struct exactly. Changing one is a registry MAJOR bump.
- Use OpenZeppelin `ECDSA`/`SignatureChecker`; raw `ecrecover` must reject `address(0)` and
  malleable `s`.
- An intent or order id must be unique per origin chain and settler, so a fill or refund on one
  chain can't be replayed on another.

## Oracle and price trust

- Amounts, minimum outputs and fees come from the user's signed or submitted intent, not from a
  solver-supplied or spot price. A swap through a router (`IV3SwapRouter`, `TaoAlphaSwap*`) needs a
  caller-set `amountOutMinimum`; `0` is a finding outside tests.
- Do not read a pool's spot price or a single-block balance as a price. Precompile stake and
  balance reads (`IStakingPrecompile`, `IWstTao`, `IWstAlpha`) can move within a block.
- Rounding goes against the caller (down on payout, up on charge). Report unit mix-ups between
  6-decimal USDC, 18-decimal EVM TAO and 9-decimal rao.

## Token approvals and transfers

- Use `SafeERC20` (`safeTransfer`, `safeTransferFrom`, `forceApprove`). Report a raw `transfer` or
  `approve` whose return value is ignored.
- Approvals are exact and reset after use. Report `type(uint256).max` approvals to a router,
  bridge or executor that isn't fixed and trusted, and any approval to an address from calldata.
- Measure received amounts by balance difference where a token may take a fee or rebase. A
  blacklisting token (`IBlacklistable`) must not be able to block a whole batch or a refund.
- `SolverExecutor` / `BatchExecutor` must not let one caller spend another's approvals or
  balances.

## Bridge message verification

- Every cross-chain entry point (`lzReceive`/`lzCompose`, `FUNDS_RECEIVED_CALLER` paths, settlement
  messages) checks the endpoint caller, the source chain id and the source sender (peer) before
  decoding. Report a new message type, peer or endpoint setter without these checks.
- Decoded message fields (recipient, amount, intent id, chain id) are bound to the intent stored at
  origin; a message must not be able to fill or repay an intent twice, or for more than it locked.
- Settlement and repayment proposals (`RootSettler`) are bound to a root, chain and amount and can't
  be executed twice; a dispute or pause path must still work while paused.
- Native fees for LayerZero/Stargate come from the right party and leftover value is returned.

## Keys and secrets in CI

- No private key, mnemonic, RPC URL with an API key, or webhook appears in the repo, a workflow,
  a log line or a script default. Test keys (Anvil's well-known keys) are only for local chains.
- `INTENTS_PRIVATE_KEY_MAINNET`, the mainnet RPC URLs and the testnet keys are read only by jobs
  with `environment: mainnet` / `environment: testnet`, and a job passes only the chosen network's
  secrets. Report a job that reads a key without an environment, a new `secrets: inherit`, or a
  mainnet secret reachable from a scheduled, `pull_request` or non-`main` run.
- `pull_request_target`, `workflow_run` on untrusted code, or `${{ github.event.* }}` / inputs
  interpolated into `run:` are findings.
- Actions are pinned to a full commit SHA, `actions/checkout` sets `persist-credentials: false`, and
  `permissions:` stay least-privilege.
- Scripts that broadcast (`forge script --broadcast`, `cast send`) must not echo `PRIVATE_KEY` or run
  with `set -x` while it's in the environment.
