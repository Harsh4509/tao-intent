# Intents system — high-level design

Design for the next intents system: wstX on the user's network, Solana as a full peer, and a same-chain fill that pays the solver immediately.

This document is the product and system shape. It does not specify bytecode, account layouts, or a Solana program. Block A (wstX as a normal Subtensor ERC-20) and Block B (`TaoAlphaSwapV2`) stay as built. A cross-chain fill is still repaid in USDC on the settlement chain, as in `tao-intent-solver` `architecture/merkle-root-construction.md` (the single-chain, single-token tree). Same-chain fills are left out of that tree.

**Status:** decisions from the October 2026 design discussion. Open points are listed at the end and are not implied by the rest of the text. The order this is built in is [Rollout](#rollout).

## What changes

Three changes ship together.

1. **wstX on the network the user is on.** A user on Ethereum or Solana can buy wstX there, or sell wstX they already hold there. Mint and redeem still exist only on Subtensor. Phase 1 has no wst liquidity pools.
2. **Solana is a peer, on the same terms as Ethereum.** Users open and receive on Solana for every route Ethereum supports. The one special case on both networks is buying or selling wstX on that same chain.
3. **A same-chain fill pays the solver inside `fill`.** The escrow is sent to `payTo` before `fill` returns, and that order is not bridged and not included in a root. A cross-chain fill is unchanged: USDC is bridged to the settlement chain and claimed there after the root.

## What stays

- `fill` does not mint or redeem. No `WrapWst` / `UnwrapWst` operation. `subtensorData.operationType` stays `None` for wst ERC-20 fills. A bridge instruction is not encoded as an `operationType` (open reverts when that word is greater than 2). The one vault call inside a settler is Subtensor `open` redeeming wstX into the USDC escrow, described below.
- On a Subtensor fill whose output is the vault token, the solver mints inside a `SolverExecutor` batch and `fill`s from that executor. The executor is `msg.sender`. It holds `SOLVER_ROLE`. A generic multicall as `msg.sender` would be the only address that could be treated as the filler.
- Solvers do not call `TaoAlphaSwapV2`. That router is the user product and charges a fee. Solver unwinds on Subtensor use the solver's own batch.
- `wstAlpha` rejects netuid 0, so `wstAlphaRegistry.vaultFor(0)` is not wstTao and that slot cannot be registered. wstTao is the separate proxy in the intents registry (`contracts.wstTao`). `TaoAlphaSwapV2` stores that proxy as `i_wstTao`.
- Subtensor-native swaps of wstX against other Subtensor assets, in one user transaction, stay Block B. A Subtensor user who wants a token on Ethereum or Solana does not go through `TaoAlphaSwapV2`. Subtensor `open` redeems the wst itself.
- `orderId` is `keccak256(abi.encode(order))`. `open` persists `orderStatus[orderId]` and `orderFee[orderId]`. The order body is in the `Open` event. `fill` is handed the body as `originData` and requires the recomputed hash to equal `orderId`.
- Refunds after `fillDeadline`, for orders still `Deposited`, stay on the origin settler and pay `refundTo`.

## Chains and roles

| Chain | Role |
|---|---|
| Ethereum | Origin and destination, same route classes as Solana. wst there is the OFT peer, not a vault. |
| Solana | Origin and destination, same route classes as Ethereum. wst there is the OFT peer, not a vault. |
| Subtensor | Origin and destination. Only chain that can mint and redeem wstX. Alpha outputs exist only here. |
| Settlement (Base today) | Holds the bridged USDC for cross-chain fills, proposes the root, runs the challenge period, and pays `claim`. |

```mermaid
flowchart TB
  user[User]
  solver[Solver]
  eth[Ethereum]
  sol[Solana]
  sub[Subtensor]
  vault[wst vault]
  settle[Settlement chain]
  user -->|opens| eth
  user -->|opens| sol
  user -->|opens| sub
  solver -->|fills| eth
  solver -->|fills| sol
  solver -->|fills| sub
  sub -->|mints and redeems| vault
  sub -->|LayerZero delivery| eth
  sub -->|LayerZero delivery| sol
  eth -->|bridge USDC| settle
  sol -->|bridge USDC| settle
  sub -->|bridge USDC| settle
  settle -->|claim| solver
```

LayerZero, in this design, delivers the user's wstX. On a slow buy, the Subtensor settler OFT-sends the output to the user on Ethereum or Solana.

The solver's own rebalance is a separate, off-protocol use of whatever rail they choose. For a cross-chain fill, the origin settler still bridges the solver's USDC to the settlement chain. A same-chain fill does not.

## Assets

wstX means wstTao and each per-subnet wstAlpha.

| Asset | Where it can be minted | Where an intent can deliver it |
|---|---|---|
| wstTao / wstAlpha vault token | Subtensor vault only | Subtensor, as a normal ERC-20 output (Block A) |
| wst OFT | Nowhere. Peers are transfer-only | Ethereum, Solana, and later other peers |
| Alpha | Subtensor stake | Subtensor only |
| USDC | — | Any intent network that lists it |
| Native (ETH, SOL, TAO) | — | The chain of that native asset |

Phase 1 does not create wst/USDC or wst/TAO pools. A later version may add pools on Ethereum and Solana for the active wst tokens so those buys can be filled from pool liquidity on the user's network. The order format below leaves room for that quote to be a different order, not a flag flipped at fill time.

## Order

`destinationChainId` is the chain where `fill` runs. `fill` reverts unless it equals `block.chainid`. It is not "the chain where the user wants tokens" on a slow buy.

The user-signed order gains one delivery instruction, covered by `orderId`:

| Field | Meaning |
|---|---|
| `deliveryBeneficiary` | `bytes32`. Empty when the user is paid on `destinationChainId`. Otherwise the account that receives the OFT: an Ethereum address left-padded, or a Solana pubkey. |
| `deliveryEid` | LayerZero endpoint id for that OFT. Zero when `deliveryBeneficiary` is empty. |

`recipient` is who the destination settler transfers the output to **on `destinationChainId`** on a normal fill: the user. On a slow buy the settler pulls the vault tokens from the executor and OFT-sends them to `deliveryBeneficiary`. `recipient` stays the end user for indexing, and the vault token is not transferred to that address. A Solana pubkey does not fit `recipient.toAddress()`, which is why the delivery instruction is a separate `bytes32`.

`payTo` is not in the signed order. `fill` keeps the ERC-7683 arguments. `fillerData` is `abi.encode(FillData)`, where `payTo` names who is paid and `swapData` is empty or the existing swap encoding. `msg.sender` remains the authorized filler. `payTo` is who is paid:

- On a same-chain fill, `payTo` receives the escrow on that chain.
- On a cross-chain fill, `payTo` is the account credited in the settlement-chain leaf. It is the solver's account, not the `SolverExecutor`.

`payTo` on the EVM settler is an `address`: the settlement-chain account `claim` pays. A dirty high half is rejected. A Solana same-chain fill names its pubkey in the Solana program, which does not decode this `FillData`. The user does not sign `payTo`.

Empty `deliveryBeneficiary` with a non-zero `deliveryEid`, or the reverse, is rejected at open and at fill. A non-empty delivery instruction is valid only when `destinationChainId` is Subtensor and `outputToken` is a wst vault token the settler knows how to OFT. That is the slow buy. `deliveryEid` may be any configured OFT peer, including a chain that is not the origin. Every other order pays `recipient` on `destinationChainId`.

## Repayment

A cross-chain fill is paid on the settlement chain, in USDC, after the root. A same-chain fill is paid on that chain, in the escrowed token, inside `fill`.

| Fill | When the solver is paid | What they receive |
|---|---|---|
| `originChainId == destinationChainId` | Inside `fill`, before it returns | The escrow for that order, sent to `payTo` |
| Cross-chain | On the settlement chain, after the challenge period | USDC, aggregated for `payTo`, via `claim` |

```mermaid
sequenceDiagram
  participant Solver
  participant Dest as Destination settler
  participant Origin as Origin settler
  participant Bundle as Bundler
  participant Settle as Settlement chain

  alt Same chain
    Solver->>Origin: fill, with payTo
    Origin->>Solver: Escrow to payTo before fill returns
    Note over Bundle: Skipped. Not bridged and not in the root
  else Cross chain
    Solver->>Dest: fill, with payTo
    Note over Origin: USDC stays escrowed
    Origin->>Settle: sendFundsToSettlementChain
    Bundle->>Settle: proposeRootBundle. Same-chain fills omitted
    Note over Settle: Challenge period
    Solver->>Settle: claim
    Settle->>Solver: USDC for that payTo
  end
```

Same-chain release has no merkle proof and no challenge wait. The settler holds the escrow and has just filled the order. It marks the order filled, then transfers. `payTo` must not be the settler. A same-chain fill is excluded from the bundle and is not bridged. Including it would pay the solver twice. Same-chain net and fee are counted per escrow token, apart from the bridgeable balances. `OftFullSettlerV2.fill` releases the net to `payTo` in the escrowed token. The admin withdraws the fee with `withdrawSameChainFees`.

A cross-chain fill keeps the settlement-chain tree already used in production:

- Leaf: `keccak256(abi.encode(payTo, tokenId, amount))`.
- `tokenId` is USDC on the settlement chain. One leaf per `payTo` per bundle.
- The leaf recipient is `payTo` from the fill event, not `msg.sender`. The `SolverExecutor` is not the account that claims.
- The origin settler bridges the USDC with `sendFundsToSettlementChain`. The settlement chain pays `claim`.

The executor can still hold mint dust and swap surplus on Subtensor. Sweeping those leftovers remains. Sweeping it is not how the solver collects the USDC repayment.

`protocolFeeBps` is still taken at `open` from the escrowed token and recorded in `orderFee`. On a cross-chain fill the fee is bridged with the repayment, as it is today. On a same-chain fill the origin settler keeps the fee in that token. `withdrawSameChainFees` sends it to an admin-chosen address.

## Quotes

The frontend asks the backend, which asks the quoter. The solver chooses the route then, because only the solver knows its balances, and because the route is sealed into `destinationChainId` and the delivery instruction. `fill` cannot switch routes.

For "pay on this chain, receive wstX on this chain" the quoter may offer two orders:

| Quote | `destinationChainId` | Delivery instruction | User wait | Solver payment |
|---|---|---|---|---|
| Fast | The opening chain | Empty. `recipient` is the user. Output token is the wst OFT on that chain. | The fill transaction | Escrow released to `payTo` inside `fill` |
| Slow | Subtensor | `deliveryBeneficiary` = the user on the chain where the OFT is delivered, `deliveryEid` = that peer. Output token is the vault token. | Minutes, for LayerZero after a successful `send` | USDC on the settlement chain, after the root |

The fast quote is offered only against wstX the solver already holds on the chain where the user will receive it, and that amount is reserved for the quote. The slow quote does not depend on inventory. Its price includes the LayerZero fee and the delay. Each quote is a different order. A fast order the solver can no longer fill refunds after `fillDeadline`. It does not fall through to the slow route.

A reservation lasts until the quote's `validUntil`. Quotes already carry that timestamp; the default validity is 60 seconds. When it passes, the reserved wstX is free for another quote. If the user opens the fast order before then, the reservation stays until that order is filled or refunded, so a second quote cannot spend the same tokens while the first order is still open.

Sells on a chain are what stock the fast buy. The user escrowed wstX, the solver received it on that chain, and a later fast buy spends it. The solver bridges the remainder to Subtensor and unwraps when they want out of the price exposure. That bridge is their rebalance, not a settler call.

## Routes

Solana and Ethereum support the same classes. "The user's chain" below means whichever of the two they opened on. Alpha is Subtensor-only. wstX on Ethereum or Solana is the OFT.

```mermaid
flowchart TD
  q{What was signed?}
  q -->|OFT out, on the opening chain, solver holds it| fast[Fast buy. Fill on that chain. USDC released inside fill]
  q -->|OFT out, on another chain, solver holds it there| inventory[Fill on the receive chain. Claim USDC on the settlement chain after the root]
  q -->|OFT out, no inventory on the receive chain| slow[Slow buy. Fill on Subtensor. OFT to the beneficiary. Claim USDC on the settlement chain after the root]
  q -->|OFT in, USDC or native out, same chain| sell[Escrow the OFT. Fill on that chain. Release it inside fill]
  q -->|OFT in, output on another chain| rejected[Rejected]
  q -->|Vault token in on Subtensor, output on another chain| redeem[Open redeems to USDC. Fill on the destination. Claim USDC on the settlement chain after the root]
  q -->|Vault token, swap on Subtensor| blockb[Block B]
  q -->|Any other pair| other[Fill on the destination. Claim USDC on the settlement chain after the root]
```

### Buy wstX on the user's chain

Input is USDC, or another token swapped to USDC at `open` the way non-USDC inputs work today. Escrow is USDC.

**Fast.** `originChainId == destinationChainId`. The solver transfers the OFT to `recipient` and passes `payTo`. The settler releases the USDC escrow to `payTo` in the same transaction. No LayerZero message. No root leaf.

**Slow.** `destinationChainId` is Subtensor. The solver's `SolverExecutor` batch is the Block A buy (USDC → wTAO → unwrap → vault deposit → `fill`), and `fill`'s `payTo` is the solver's account that will claim on the settlement chain. The settler OFT-sends to `deliveryBeneficiary` on `deliveryEid` and does not transfer the vault token to `recipient`. `recipient` stays the end user for indexing. A reverted `send` reverts the fill; the origin escrow stays refundable. A successful `send` whose message never lands does not: the order is filled and the user has paid. The UI treats that interval as bridging, not as an open order. Refunds follow the Subtensor fill record, not whether the OFT has credited yet.

`sharedDecimals = 6` can leave a remainder on Subtensor after `send`. The settler returns that remainder to the executor in the same transaction. It is swept with other executor leftovers. It does not stay on the settler.

The same slow buy delivers wstX onto a different L1 than the one that opened. A user on Solana who wants the OFT on Ethereum, and a user on Ethereum who wants it on Solana, get `deliveryEid` set to that other peer. The fast quote for that pair exists only when the solver already holds the OFT on the chain where the user is paid.

### Sell wstX the user already holds on Ethereum or Solana

`open` escrows the wst OFT. It does not swap it to USDC. The protocol fee is taken in that wst token. The only allowed output is USDC or the native asset on that same chain. The solver delivers the output to `recipient`. The settler releases the wst escrow to `payTo` inside `fill`. The solver is long wstX on that chain until they rebalance.

An order that escrows the OFT on Ethereum or Solana and pays the user on any other chain is rejected. That route would leave the solver short the output they already delivered and unable to sell the wst until the root lands.

The settler knows wstTao by its configured address and a wstAlpha OFT by `netuidFor` on the registry: zero means that address is not current. On Subtensor the redeem still looks the vault up with `vaultFor`, and both vault minimums it passes are 0. A user who holds wstX on Subtensor and wants a token on Ethereum or Solana opens on Subtensor with that wst as `inputTokenToSwapFrom`. The settler does not escrow the wst, and it does not call `TaoAlphaSwapV2`.

In that `open`, on Subtensor only:

```mermaid
sequenceDiagram
  participant User
  participant Settler as Subtensor settler
  participant Vault as wst vault
  participant Router as Swap router

  User->>Settler: open, wst as the input
  Settler->>User: Pull the wst
  Settler->>Vault: redeem or redeemToTao, both minimums 0
  Vault->>Settler: Native TAO
  Settler->>Settler: Wrap to wTAO
  Settler->>Router: exactInputSingle, USDC floor is inputAmount
  Router->>Settler: USDC
  Note over Settler: Protocol fee is taken. The rest is escrowed as USDC
  Note over Settler: A short redeem misses the floor and the open reverts
```

1. Pull the wst from the user. `inputAmountToSwapFrom` is the token wei to redeem.
2. Redeem it to native TAO. wstTao uses `redeem`. wstAlpha uses `redeemToTao`, which pays native TAO to the settler. A paused, recovering, or otherwise reverting vault fails the open.
3. Wrap the TAO to wTAO and run the existing `exactInputSingle` to USDC. `inputAmount` is already `amountOutMinimum`. The vault still requires a `minTaoOut` argument (`minStakeToUnstake` as well on wstTao). The settler passes `0` for both. The vault accepts that. The USDC floor is the check: redeem, wrap, and the swap are one transaction, so a short redeem misses `inputAmount` and reverts the redeem with it.
4. Escrow the USDC that comes out, after the protocol fee, as a normal intent.

The solver fills the destination from USDC inventory and is repaid that USDC on the settlement chain after the root. The solver does not hold wstX on this path. Same-chain Subtensor intents that start from wstX are still Block B, not this open.

### Every other intent

Unchanged in shape, repaid under the new rule.

The user opens on Ethereum, Solana, or Subtensor. Non-wst inputs are still swapped to USDC at `open` when the deployment requires USDC escrow. `fill` runs on `destinationChainId` and pays `recipient` there. The solver claims the USDC on the settlement chain after the root, unless the fill was same-chain.

Same-chain opens are limited to the wstX cases above. This system is not a general same-chain exchange.

### Concrete Solana opens

| User pays on Solana | User receives | Where `fill` runs |
|---|---|---|
| SOL or USDC | wstX on Solana | Solana, if the fast quote was signed. Subtensor plus OFT, if the slow quote was signed. |
| SOL or USDC | SOL or USDC on Solana | Only as the wst sell below. A SOL→USDC same-chain intent is out of scope. |
| SOL or USDC | Alpha, USDC, wst vault token, or other Subtensor outputs | Subtensor |
| SOL or USDC | USDC, wst OFT, or other Ethereum outputs | Ethereum, from inventory. Subtensor plus OFT, when the output is wst and the slow quote was signed. |
| wstX | SOL or USDC on Solana | Solana. Escrow released inside `fill`. |
| wstX | Anything on another chain | Rejected. A Subtensor vault token can be redeemed at `open` there. The OFT on Solana cannot. |

Ethereum opens are the mirror, including Ethereum → Solana. A Subtensor user buying the vault token is Block A. A Subtensor user swapping wst against other Subtensor assets in one transaction is Block B.

## Slow-buy fill

```mermaid
sequenceDiagram
  participant User
  participant Origin as Origin settler
  participant Solver
  participant Exec as SolverExecutor
  participant Sub as Subtensor settler
  participant Peer as Receive chain

  User->>Origin: open. Escrow USDC
  Solver->>Exec: Batch mints the vault token
  Exec->>Sub: fill, payTo is the solver's settlement claim
  Sub->>Exec: Take the vault tokens
  Sub->>Peer: OFT send to deliveryBeneficiary
  Sub->>Exec: Return the sharedDecimals remainder
  Note over Origin: USDC is bridged and claimed on the settlement chain
  Note over Sub,Peer: A reverted send reverts the fill. A send that never credits stays filled
```

On Subtensor, in one transaction from the solver's point of view:

1. The executor batch swaps and mints at least `outputAmount` of the vault token, the same as Block A. `minUnitsOut * 1e9 >= outputAmount`. Leftover units stay on the executor.
2. The last call is `fill(orderId, originData, fillerData)`. `fillerData` carries `payTo`.
3. The settler checks the order hash, the deadline, `destinationChainId`, and that the delivery instruction is present and names a known peer. The known peer is `peers(deliveryEid)` on the vault, and the dust left by `sharedDecimals` is returned to the executor.
4. The settler takes the vault tokens from the executor. It does not transfer them to `recipient` or to the user's Subtensor address.
5. The settler `send`s the OFT to `deliveryBeneficiary` on `deliveryEid`, then returns any `sharedDecimals` remainder to the executor. The LayerZero fee is paid in that transaction, funded by the solver, and was part of the quoted price.
6. `IntentFilled` records `msg.sender` (the executor) and `payTo` (the account that will claim on the settlement chain).

The bundler learns `payTo` from that event. It does not learn it from a mapping written at `open`.

## Same-chain fill

Fast buy, when the output is the wst OFT the solver already holds on this chain:

```mermaid
sequenceDiagram
  participant User
  participant Solver
  participant Settler as Settler

  Note over Solver: OFT on this chain is reserved until validUntil
  User->>Settler: open. Escrow USDC
  Note over Solver: Opened in time, so the reservation holds until fill or refund
  Solver->>User: OFT to recipient
  Solver->>Settler: fill, with payTo
  Settler->>Solver: USDC escrow to payTo
  Note over Settler: No LayerZero and no root. A miss does not fall through to the slow buy
```

`open` and `fill` are the same settler.

1. The solver delivers `outputToken` of `outputAmount` to `recipient` and calls `fill` with `payTo`.
2. The settler checks `originChainId == destinationChainId == block.chainid`, and that the order is one of the wst same-chain pairs.
3. It marks the order filled, transfers the escrowed token to `payTo`, and retains the protocol fee.
4. It emits `IntentFilled` with `payTo`. The bundler skips this order.

There is no root, so there is no dispute window on that payment. The check is the settler's own fill rules for the order it is holding escrow for.

## Cross-chain repayment

1. Fills complete on their destination chains. Users hold their output. USDC remains on each origin.
2. The origin settler bridges that USDC to the settlement chain with `sendFundsToSettlementChain`. Same-chain fills are not bridged.
3. The off-chain bundler gathers the cross-chain fills, skips same-chain fills, and builds the settlement-chain tree. Amounts are the bridged USDC per `payTo`.
4. `proposeRootBundle` on the settlement chain starts the challenge period.
5. The solver calls `claim` on the settlement chain. The contract checks the leaf against the stored root and transfers USDC to `payTo`.

A fraudulent leaf fails the proof. A filled order that was omitted can be included in a later bundle. Same-chain fills stay out of the bundle so they are not paid twice.

## Solana, as a system change

Phase 1 needs a Solana origin settler and a Solana destination settler. The Subtensor `SolverExecutor` cannot fill an order whose `destinationChainId` is Solana.

What Solana must do:

- `open` escrow for USDC, the wst OFT, and SOL or wSOL swapped to USDC through one allowlisted program. That program is the Solana counterpart of the EVM `exactOutputSingle` router: one known program id, not an aggregator route that can call arbitrary programs. Native SOL is wrapped in that instruction the way the EVM settler deposits ETH into WETH before the router call.
- `refund` after the deadline.
- `fill` when the user is paid on Solana: fast wst buy, same-chain wst sell, and any cross-chain intent whose output is SOL, USDC, or wstX on Solana.
- Bridge a cross-chain fill's USDC to the settlement chain, and leave the claim there. No root is stored on Solana.
- Receive wst OFTs (slow buy) and be a peer the Subtensor settler can `send` to.

What Solana does not do:

- Mint or redeem. No vault, no staking precompile, no `TaoAlphaSwap`.
- Fill a slow wst buy. That `fill` is on Subtensor.

Prerequisites outside the intent program: a wstTao and wstAlpha OFT peer on Solana, and a USDC path from Solana to the settlement chain for cross-chain fills. Same-chain Solana fills do not use that path.

System assumptions that are EVM-only today and have to grow a chain kind:

- Quotes, `Open` / `IntentFilled`, the indexer, and the token registry key by EVM chain id and a 20-byte address. Solana orders use an ed25519 signature and 32-byte pubkeys. `recipient` and `deliveryBeneficiary` are `bytes32` so an EVM order can name a Solana account. `payTo` on this settler is an address. The signature scheme and the account model cannot.
- Refund and expiry jobs assume EVM blocks and confirmation counts.
- Rebalance among Subtensor, Ethereum, and Solana needs a USDC rail that speaks all three. The current bridge path is EVM-only. Solver inventory on Solana (SOL, USDC, and any wst they choose to hold) is the solver's problem; the protocol only requires that a destination fill on Solana be possible.

The solver needs a Solana identity that can submit `fill` and that can be named as `payTo` on a same-chain Solana fill. A cross-chain `payTo` is the account that claims USDC on the settlement chain. That identity is not the Subtensor executor address.

## SolverExecutor

The Subtensor executor stays the filler for vault mints. Its batch gains `payTo` on the `fill` call and, for a slow buy, approves the settler for the amount that will be OFT-sent rather than transferred to a Subtensor user.

No new executor is required for the send itself: the settler performs the OFT. A Solana fill uses a Solana filler, not a Solidity executor.

`sweep` on the executor remains for leftover tokens on Subtensor. It is not how the solver collects the USDC repayment.

## Refunds, deadlines, and stuck bridges

`fillDeadline` bounds the fill transaction, including the OFT `send` on a slow buy. It does not bound LayerZero finality.

| Outcome | User | Solver |
|---|---|---|
| Never filled, deadline passed | Refund of escrow and protocol fee to `refundTo` | Nothing |
| `send` reverts inside `fill` | Order stays open and refundable | Batch reverts; no inventory committed on-chain |
| `send` succeeds, delivery pending | Order is filled. Status is bridging until the OFT credits. | USDC stays escrowed until it is bridged and claimed. `payTo` is already fixed. |
| `send` succeeds, message never credits | Order stays filled. Recovery is an OFT / LayerZero problem, not a refund. | Same as a normal filled order |
| Same-chain fill succeeds | Holds the output | Holds the escrow token on that chain |

## Gasless opens

On EVM, a gasless open is `openFor` and `resolveFor` on `FullSettlerV2`. The V1 settler in production reverts both with `FullSettler__NotSupported`. This is not patched onto that contract. A relayer sends the transaction and pays the gas. The user signs. The settler pulls the input from `order.user`.

The user signs an EIP-712 `GaslessCrossChainOrder`. `openFor` checks that signature against `order.user`, checks `openDeadline`, and writes the signed nonce into `OrderData.nonce`. `orderId` is still `keccak256(abi.encode(order))`, so `fill` recomputes the same id. `originFillerData` is empty: the relayer has no place to attach an instruction the user did not sign. This slice checks an EOA signature. Contract-wallet signatures (EIP-1271) are a later slice. Partner attribution stays the ERC-8021 suffix already appended to the open transaction. `openFor` does not take a partner fee.

### Nonces

`open` and `openFor` use different counters. Both values are stored in `OrderData.nonce`. The order id hashes the whole order and does not record which counter produced the nonce. The same integer from each counter can be the same id, and the second open reverts.

| Call | Nonce |
|---|---|
| `open` | The global `orderNonce`. The transaction increments it and then stores it on the order. The id does not exist until that transaction. |
| `resolve` | `0`. The returned id is a preview. The id to index is the one in the `Open` event. |
| `resolveFor` | `userNonce[user]`, whatever is stored for that user now. That nonce is part of the returned id. The id matches `openFor` only when `inputTokenToSwapFrom` is zero. For a swap or a redeem, the id to index is the one in the `Open` event. |
| `openFor` | Requires the signed nonce to equal `userNonce[user]`, then increments it. A gap is rejected. |

One gasless signature can be outstanding per user. A second signature at the same nonce dies when the first `openFor` is mined. `resolveFor` after that returns the next nonce and a different id. If another `openFor` for that user lands between the signature and submission, the submitted signature no longer matches and the preview id from the earlier `resolveFor` is stale.

### Inputs

`openFor` pulls the input from `order.user` with `transferFrom`. It does not call `permit`. A gasless USDC open is two calls in the relayer's transaction: `USDC.permit`, with the settler as spender, then `openFor`. The permit signature is the allowance. Circle USDC implements it. `wTAO`, the wst vaults, and the wst OFTs do not, so a gasless open of those tokens needs an `approve` rather than a permit. Native stays rejected: there is nothing to permit. `AlphaStake` as the input stays rejected, because the Subtensor settler unstakes `msg.sender`. A gasless USDC order whose output is an alpha stake on Subtensor is allowed.

Permit2 is not in this bytecode. It would require the settler to call the Permit2 contract, and the user's first use of a token is an `approve` of Permit2 rather than a gasless open.

### Solana

Solana does not call `openFor` and does not use EIP-712, Permit, or Permit2.

The user signs the token debit inside the open transaction. The relayer is the fee payer, adds its signature, and submits. That user signature is what authorizes the debit, so there is no separate permit. This is the gasless open on Solana.

An order signed off-chain and checked later by the ed25519 program is the Solana shape of `openFor`. It would be our own program. Token-2022 does not provide it. Phase 1 does not build it.

## Partner fees

Partner fees need no contract change. An EVM open already carries an ERC-8021 suffix on its calldata naming the partner. The settler ignores those extra bytes, so the order is unchanged. Attribution is read off the calldata and tracked off-chain, and partner fees are paid out from that record on a later schedule.

## Out of scope for this design

- wst pools, and filling wst from those pools on Ethereum or Solana.
- The settler bridging the solver's wstX to Subtensor.
- Paying a cross-chain fill on the origin chain. The settlement chain keeps that USDC claim.
- Choosing the fast versus slow route inside `fill`.
- General same-chain swaps.
- Escrowing the wst OFT on Ethereum or Solana and paying the user on a different chain.
- Escrowing wstX itself on Subtensor. `open` may redeem it, and the escrow is the USDC that redeem-and-swap produced.
- Vault mint, or any vault call, inside `fill`.
- Third-party `SOLVER_ROLE`. Partner fees stay on the existing ERC-8021 attribution.
- Solvers calling `TaoAlphaSwapV2`.
- A shared wrap helper and `fillOnBehalf`.

## Rollout

The sections above are the end state. This is the order it turns on.

The settlers are not upgradeable, so the EVM contracts are written and deployed once, with every EVM path live. There is no flag. Quote, solver, indexer, UI, and SDK use fast fill and gasless opens when those pieces are ready. Solana waits. Everything else above is the first release.

### Contracts, once

New settlers replace the ones in production. The old ones are not upgraded. Orders already open on them finish there, including their roots, claims, and refunds. New orders go to the new settlers. The solver and the crons run against both books until the old one is empty.

The first deploy contains the whole EVM design:

- `payTo` on `fill`. A same-chain fill pays that account inside the transaction and stays out of the bundle. A cross-chain fill names that account in the settlement-chain USDC leaf. The origin settler still bridges that USDC.
- The delivery instruction on the signed order, and the slow buy: Subtensor `fill` OFT-sends to `deliveryBeneficiary` and returns the `sharedDecimals` remainder to the executor.
- Subtensor `open` redeeming wstX into a USDC escrow. `minTaoOut` and `minStakeToUnstake` are passed as 0.
- Same-chain `fill`, which releases escrow to `payTo` inside the transaction and stays out of the bundle.
- Rejection of an order that escrows the wst OFT on Ethereum and pays the user on another chain.
- `openFor` and `resolveFor`. `openFor` pulls from `order.user` with `transferFrom`. The relayer submits the USDC `permit`. Permit2 is not in this bytecode.
- Owner-set OFT peers. Adding Solana later is a new program, not a new EVM settler.

The EVM settler accepts the two same-chain wst opens, and `openFor` is live. A path that is only missing from the quote API can still be opened by a raw transaction and then sits until refund. A same-chain order that is not one of the two wst pairs still reverts.

Partner fees stay the ERC-8021 suffix already on the open calldata. No settler work.

The permit standard is not a later choice. `openFor` only `transferFrom`s. A gasless USDC open depends on the relayer calling `permit` on the token. That call cannot be swapped for a Permit2 pull after this deploy.

### First release

EVM only. The quote API offers the routes the solver fills today, repaid in USDC on the settlement chain, plus the slow wst buy and the Subtensor wst redeem.

| Piece | What changes |
|---|---|
| Settlers | Deployed as above. The EVM settler fills the two same-chain wst opens. `openFor` is live. Peers are the EVM chains that already have a wst OFT. |
| Solver | Fills with `payTo`. The slow-buy batch mints and calls `fill`. The settler does the OFT send. Cross-chain USDC is bridged and claimed on the settlement chain. Same-chain fills are not bridged. |
| Quote API | Slow wst quote only: `destinationChainId` is Subtensor and the delivery instruction names the user's chain. No fast quote. A slow buy can deliver to another EVM peer that is already configured. |
| Bundler | The settlement-chain tree. Leaf recipient is `payTo`. Same-chain fills are omitted. |
| Indexer, API, UI, SDK | New order fields. A successful `send` shows as bridging until the OFT credits. Refunds follow the fill record. |

Subtensor `open` that starts from wstX is in this release. The settler redeems, wraps, and swaps to USDC. The solver fills the destination from USDC and is claimed on the settlement chain. Same-chain Subtensor wst swaps stay Block B.

A fast order is not quoted. The EVM settler already accepts one.

### Later: fast fill

Quote the same-chain wst routes. The EVM settler already fills them.

The quote API can return a fast order when the solver holds the OFT on the chain where the user is paid. The solver reserves that inventory until `validUntil`, or until fill or refund if the user opens in time. On a same-chain fast buy the solver transfers the OFT and `fill` releases the USDC escrow to `payTo`. There is no root.

The same settler is the same-chain wst sell: the user escrows the OFT, the solver delivers USDC or the native asset on that chain, and `fill` releases the OFT to `payTo`. The quote waits for this phase.

A fast quote for an OFT on a different chain than the origin also waits for this phase. The solver fills on the receive chain from inventory, and the USDC is claimed on the settlement chain after the root. Open points 1 and 2 (both quotes, and how long the reservation lasts) are decided here, before the quote API returns a fast order.

### Later: gasless opens

`openFor` is already live. No new settler.

The SDK signs the EIP-712 order and the USDC `permit`. A relayer submits `permit` and `openFor` and pays the gas. The settler pulls from `order.user`. Native stays rejected, and so does an `AlphaStake` input. The solver discovers the order from the `Open` event, the same way it discovers an `open` today.

This is a gasless open, not a gasless fill. The solver still sends `fill` and pays that gas.

### Later: Solana

A new program, written once, with the same rules as the EVM settler: origin escrow, `payTo`, slow buy delivered by the Subtensor settler, same-chain fill, and fee-payer opens. It is not upgraded into shape afterward. Same-chain fill and fee-payer opens are live in that program. Quote, solver, and UI use them when those pieces are ready.

Around that program:

- A wstTao and wstAlpha OFT peer on Solana, and `deliveryEid` configured on the Subtensor settler.
- A USDC path from Solana to the settlement chain for cross-chain fills. Same-chain fills do not use it.
- A solver identity that can `fill` on Solana and be named as `payTo` on a same-chain fill. A cross-chain `payTo` claims on the settlement chain.
- Quote, indexer, and UI growing a chain kind for ed25519 signatures and 32-byte accounts. `recipient` and `deliveryBeneficiary` are `bytes32`. A Solana `payTo` belongs to the Solana program.

Open point 3 (which Solana outputs a same-chain wst sell can pay) is decided in this phase, and only matters once the quote API returns a fast order.

### Stays out

Unchanged from [Out of scope](#out-of-scope-for-this-design): wst pools, the settler bridging the solver's wst, paying a cross-chain fill on the origin, switching fast versus slow inside `fill`, general same-chain swaps, escrowing an OFT and paying another chain, escrowing wstX itself on Subtensor, any vault call inside `fill`, third-party solvers, and solvers calling `TaoAlphaSwapV2`.

## Open points

These are the items the discussion did not close. The sections above do not depend on a particular answer, except where noted.

| # | Question | Leaning |
|---|---|---|
| 1 | When both the fast and the slow wst buy are fillable, does the quote API return both orders or only the one the solver prefers? | Return both. The price and the wait differ, and each one is a different signed order. |
| 2 | How long is wst inventory reserved for a fast quote? | Until `validUntil` (default 60 seconds) if the user does not open. Until fill or refund if they do. |
| 3 | On Solana, which outputs can a same-chain wst sell pay in phase 1? | USDC for certain, native SOL if the solver inventories it. Any other Solana token needs a local swap program, which this design does not assume. |
