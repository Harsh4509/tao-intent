# Solver executor and wst fill path

Reference for `SolverExecutor`, `SolverExecutorFactory`, and `WstFillCallBuilder` in this repo. Settlers are unchanged; they never call these contracts.

**Solver implementers (fill / execute / sweep):** see [`docs/solver-executor-usage.md`](../docs/solver-executor-usage.md).

---

## Roles

For **wst** destination fills, the **`SolverExecutor`** is the on-chain **filler** (`msg.sender` on `TaoFullSettler.fill`). The **solver EOA** is the executor’s immutable **`owner`**: only the owner may call `execute`.

Non-wst fills still run from the **solver EOA** directly. Merkle leaves on **RootSettler** therefore exist for **both** the EOA and the executor address. The **claim cron must claim both**. On the settlement chain, `claim` pays USDC to the **executor**; anyone may then call **`sweep`** (or `sweepNative`) to move balances to the **owner**.

Before the first wst fill on **Subtensor**, an admin must **`grantRole(SOLVER_ROLE, executor)`** on **`TaoFullSettler`**. `FullSettler.fill` is **`onlyRole(SOLVER_ROLE)`**, and the recorded filler is the **executor**, not the solver EOA. Claiming on the settlement chain does not require that role.

---

## Deploy

Use **`cast`**, not `forge script`. The executor address must match on **Subtensor** and on the **settlement chain** (Base in production).

1. Deploy **`SolverExecutorFactory`** at **nonce 0** on Subtensor and on the settlement chain with the **same deployer key** (`script/deploy-solver-executor.sh` enforces nonce 0 when the predicted factory is missing). Build with **`FOUNDRY_PROFILE=default`** only. The script refuses any other profile: `ci` (`via_ir = false`, `optimizer_runs = 200`) changes `SolverExecutor` bytecode, so the executor address would not match across chains.
2. Set **`EXPECTED_EXECUTOR`** before any chain deploy (no factory tx required). After `forge build`, factory address is `cast compute-address $DEPLOYER --nonce 0`; executor is local CREATE2 over `SolverExecutor` initcode (`bytecode` + `abi.encode(OWNER)`) with that factory and **`SALT`**: `cast create2 --deployer $FACTORY --salt $SALT --init-code $INIT`. The deploy script computes the same values and refuses to broadcast if they differ from **`EXPECTED_EXECUTOR`**.
3. On each chain, run `script/deploy-solver-executor.sh` with the same **`OWNER`**, **`SALT`**, and **`EXPECTED_EXECUTOR`**. It deploys the factory only when the predicted address has no code and deployer nonce is 0, then checks on-chain `predict` matches before `deploy`.
4. On **Subtensor only**, deploy **`WstFillCallBuilder`** with `script/deploy-wst-fill-call-builder.sh`. Do **not** deploy the builder on the settlement chain.

Env: `RPC_URL`, `OWNER`, `EXPECTED_EXECUTOR`, and `PRIVATE_KEY` or `CAST_SEND_ACCOUNT`. Optional: `SALT`, `FACTORY` (reuse an existing factory and skip factory deploy).

---

## USDC before `execute`

The batch’s first step pulls USDC from the **owner** via `transferFrom`. The owner must **`approve` the executor** for at least the fill’s USDC amount before calling `execute`. Do not pre-fund the executor with USDC.

---

## wstTao fill batch (`WstFillCallBuilder.buildWstTaoCalls`)

Single `SolverExecutor.execute` from the owner. Calls run in order; inner `msg.sender` is the executor.

1. `USDC.transferFrom(owner → executor, usdcAmount)`
2. `USDC.approve(swapRouter, usdcAmount)`
3. Uni V3 `exactInputSingle` USDC → wTAO (recipient = executor; minimum = **`minWtaoOut`**)
4. `wTAO.withdraw(minWtaoOut)` → native TAO on the executor
5. `wstTao.deposit{value: minWtaoOut}(receiver = executor, minUnitsOut)` — **`minWtaoOut` must be divisible by `1e9`**
6. `wstTao.approve(settler, outputAmount)`
7. `TaoFullSettler.fill(orderId, originData, "")` — **`fillerData` is empty**

The builder reverts unless **`minWtaoOut` is divisible by `1e9`** and **`minUnitsOut * 1e9 >= outputAmount`**. `wstTao.deposit` stakes `msg.value / 1e9` RAO and does not refund the remainder, so sub-RAO wei would stay on the vault. Vault shares mint to the **executor** so `fill` can `transferFrom` the executor. Any **token wei above `outputAmount`** (dust) stays on the executor and is recoverable with **`sweep`**.

Uni output above **`minWtaoOut`** remains as **wTAO** on the executor (also **`sweep`**).

---

## wstAlpha fill batch (`WstFillCallBuilder.buildWstAlphaCalls`)

Same USDC pull, swap, and unwrap through step 4 as wstTao. Then:

5. Staking precompile **`addStake(wstAlpha.hotkey(), minWtaoOut / 1e9, wstAlpha.i_netuid())`** with **`value: 0`** — the RAO amount is the argument; native TAO from step 4 stays on the executor for the precompile debit ( **`minWtaoOut` must be divisible by `1e9`** ). The builder reads the hotkey and netuid from the vault. `deposit` pulls stake from those, so a caller-supplied pair would stake somewhere else.
6. Staking precompile **`approve(wstAlpha, wstAlpha.i_netuid(), alphaAmount)`**
7. **`wstAlpha.deposit(alphaAmount, receiver = executor, minUnitsOut)`**
8. `wstAlpha.approve(settler, outputAmount)`
9. `TaoFullSettler.fill(orderId, originData, "")` — empty **`fillerData`**

Same **`minUnitsOut * 1e9 >= outputAmount`** check. Dust wst stays on the executor (**`sweep`**).

Surplus **wTAO** above **`minWtaoOut`** stays on the executor (**`sweep`**). Alpha stake above **`alphaAmount`** remains on the **executor coldkey**; recover it with a later **`removeStake`** batched through **`execute`**, not **`sweep`**.

Staking the executor's whole free balance still succeeds, but Subtensor leaves the existential deposit on the coldkey when that transfer would reap the account. The deposit is **500 rao**, so the stake that lands is up to 500 rao short of `minWtaoOut / 1e9` whenever free balance equals the stake amount. Quote **`alphaAmount`** from a sim of the TAO that actually moves (requested RAO minus up to 500 rao), not from the full `minWtaoOut`. If a previous fill already left 500 rao of native TAO on the executor, the full amount can be staked. That leftover is recoverable with **`sweepNative`**; leave it unswept when later fills should stake the full `minWtaoOut`. The builder does not subtract 500, because the shortfall is zero once the deposit is already there. Subnet swap fees are a separate haircut the sim must include.

---

## Builder vs production solver

**`WstFillCallBuilder`** is a **convenience**: it holds no funds and only returns calldata. Production solvers should mirror the same call sequence (or call the builder off-chain) and **validate** every target and that the **last call is `fill` on the settler** before submitting `execute`.

---

## Settlers

**FullSettler**, **TaoFullSettler**, and **RootSettler** are not modified for this path. They do not invoke the factory, executor, or builder.
