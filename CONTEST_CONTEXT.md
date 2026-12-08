Scope

Repository: tao-com-official/tao-intents-smart-contracts
Commit: 3f87341 (main).

Full review (~2,790 nSLOC, never audited)
• FullSettlerV2.sol: 721
• OftFullSettlerV2.sol: 81
• SettlementChainFullSettlerV2.sol: 52
• TaoFullSettlerV2.sol: 257
• RootSettlerV2.sol: 10
• TaoAlphaSwapV2.sol: 1112
• TaoGammaMintHelper.sol: 68
• GammaMintLib.sol: 133
• GammaPoolHotkeyLib.sol: 28
• WstFillCallBuilder.sol: 251
• SolverExecutor.sol: 50
• SolverExecutorFactory.sol: 25

Changes since our last audit (0098c61..3f87341)
• RootSettler.sol (377 nSLOC): +82/−22. Adds deduplication by LayerZero GUID in fundsReceived, a pauser role, and FEE_CLAIMER_ROLE on withdrawFees. RootSettlerV2 inherits it without changes.
• IRootSettler.sol (90 nSLOC): +21/−5
• SubtensorStakingLib.sol (126 nSLOC): +12/−3
• SettlerCommonLib.sol (19 nSLOC): +4/−1

Interfaces: check they match the deployed ABIs
• Ours: IFullSettlerV2, ERC7683
• Subtensor precompiles:
◦ IGammaPrecompile (0x814) matters most. This precompile has not been audited, and we recently fixed a mismatch against Subtensor release-498. We want to quote also the actual substrate code for the precompile, if you can give us a separate quote/estimation for that, it would be great.
◦ Also IStakingPrecompile (0x805), INeuronPrecompile (0x804), IAddressMappingPrecompile (0x80C) and ISubtensorBalanceTransfer. Just the usage.
• External: IWstTao, IWstAlpha, IWstAlphaRegistry, IV3SwapRouter, IWETH9, IBlacklistable

Out of scope
• V1 contracts: FullSettler, LayerZeroFullSettler, SettlementChainFullSettler, TaoFullSettler and TaoAlphaSwap. They were audited between March and November 2026.
• BatchExecutor, LZComposeOptions, AddressConversion: audited and unchanged since.
• wstTAO, wstAlpha and WstAlphaRegistry: audited separately and treated as trusted. Please review only how our contracts call them.
• OpenZeppelin, LayerZero, Stargate

Focus areas

Gamma minting (GammaMintLib, TaoGammaMintHelper, TaoFullSettlerV2): debit and credit accounting against the pool deposit, and the one-time setSettler.
TaoAlphaSwapV2.swapFor: the EIP-712 signature, nonces including invalidateNonce, the deadline, and which account pays.
Parked AlphaForGamma fees: the fee hotkey keeps no per-fee record. claimAlphaFees unstakes everything staked on it, including stake that isn't fees.
Cross-chain settlement: how V2 settlers move funds to RootSettler, both through Stargate/OFT and through the settlement-chain transfer, and how RootSettler accounts for them.
Solver executors: custody of solver funds in SolverExecutor, and how WstFillCallBuilder builds calls into FullSettlerV2.
Supporting material
• Tests: unit, fuzz, Foundry invariant and Medusa suites. The coverage run (fork tests excluded) gives 100% line and 98.5% branch coverage for src/. (I'll take it to 100% next)
• Pre-audit report: x-ray/ in the repo, with entry points, invariants and an architecture diagram.

One more thing for focus areas:
Getting wstX in Ethereum. This happen 2 ways:

Slow fill where the intent is filled in subtensor, where the settlers initiates a cross chain transfer of the token, the ethereum settler receives it and pays the user and the solver. It takes ~4 mins.
Fast fill where the intent is filled in ethereum directly by a solver preholding the destination token. The ethereum settler pays both user and solver immediately.
Both share this immediate payment to the solver, since the origin and destination chain is the same. fill chain is subtensor in slow fill, and ethereum in fast fill, the fill chain is part of the order data which prevents an order to be filled in the 2 chains by mistake.
