-include .env

.PHONY: all test clean clean-all deploy install snapshot format anvil registry open-intent-round-robin open-intent-random-once open-intent-direct-subtensor test-intent-scenarios gas-destination-fills intent-gas-lookup eth-subtensor-quote-matrix eth-subtensor-quote-matrix-mainnet coverage-fork-mainnet preflight-testnet preflight-mainnet deploy-tao-alpha-swap-v2 deploy-root-settler-v2 deploy-settlementchain-settler-v2 deploy-oft-settler-v2 deploy-tao-settler-v2

DEFAULT_ANVIL_KEY := 0x2a871d0798f97d79848a013d4936a73bf4cc922c825d33c1cf7073dff6d409c6

all: clean remove install update build

clean  :; forge clean

clean-all :; forge clean && rm -rf broadcast && rm -rf cache

# Remove modules
remove :; rm -rf .gitmodules && rm -rf .git/modules/* && rm -rf lib && touch .gitmodules


install :; 	git submodule update --init --recursive

update:; forge update

build:; forge build

# Regenerate registry/ (the machine-readable single source of truth consumed by FE/BE/solver/observability).
# CI fails PRs where this produces a diff — contract/config changes must ship with their registry update.
registry :; forge build && forge script script/registry/ExportRegistry.s.sol:ExportRegistry && node script/registry/export-abis.mjs && node script/registry/build-chains.mjs && node script/registry/validate.mjs

test :; forge test

testv :; forge test -vvvv

# Same excludes as the CI coverage step. Fork targets below share the profile but not the path filter.
COVERAGE_CMD := FOUNDRY_PROFILE=coverage forge coverage --nmp "test/fork/*" --no-match-coverage "(script|test|mocks)" --skip 'test/fizz/**'

coverage :; $(COVERAGE_CMD)

# Fork tests — one target per environment (suites create any extra forks they need).
# Testnet needs SEPOLIA_RPC_URL, SUBTENSOR_EVM_TESTNET_RPC_URL, ARBITRUM_SEPOLIA_RPC_URL.
test-fork-testnet :; forge test --match-path "test/fork/testnet/*" --fork-url ${SEPOLIA_RPC_URL} -vv

# Mainnet (local only). Needs ETH_RPC_URL, SUBTENSOR_EVM_RPC_URL, BASE_RPC_URL.
test-fork-mainnet :; forge test --match-path "test/fork/mainnet/*" --fork-url ${ETH_RPC_URL} -vv

coverage-fork-testnet :; FOUNDRY_PROFILE=coverage forge coverage --match-path "test/fork/testnet/*" --no-match-coverage "(script|test|mocks)" --fork-url ${SEPOLIA_RPC_URL} -j 1 -vvv

# -j 1 / --isolate: forge coverage + multi-fork can panic under parallel rayon
# ("slice index starts at N but ends at M" in revm checkpoint_revert).
# Per-file loop: a Subtensor RPC 429 mid-suite can abort the whole forge process;
# isolating files keeps remaining suites runnable. Prefer a rate-limit-friendly
# SUBTENSOR_EVM_RPC_URL (public lite endpoints often 429 during coverage).
coverage-fork-mainnet:
	@bash -euo pipefail -c '\
	for f in test/fork/mainnet/*.t.sol; do \
	  echo "=== coverage $$f ==="; \
	  FOUNDRY_PROFILE=coverage forge coverage --match-path "$$f" --no-match-coverage "(script|test|mocks)" \
	    --fork-url "$(ETH_RPC_URL)" -j 1 --isolate \
	    --fork-retries 5 --fork-retry-backoff 2000 -vv; \
	  sleep 3; \
	done'

# Cross-swap pre-flight (RPC, solver/quoter, role grants).
# Requires matching .env RPCs + QUOTER_API_BASE_URL_TESTNET / QUOTER_API_BASE_URL_MAINNET.
preflight-testnet :; ./script/testing/preflight.sh testnet
preflight-mainnet :; ./script/testing/preflight.sh mainnet

dcoverage :; $(COVERAGE_CMD) --report debug > coverage.txt

hcoverage:; $(COVERAGE_CMD) --report lcov && genhtml lcov.info -o report --branch-coverage

snapshot :; forge snapshot --nmp "test/fork/*"

format :; forge fmt

anvil :; anvil -m 'test test test test test test test test test test test junk' --steps-tracing --block-time 1

# Round-robin open intents (Sepolia, Arbitrum Sepolia, Subtensor); 15 min between each. Set RPC URLs, PRIVATE_KEY, and QUOTER_API_BASE_URL_TESTNET in .env.
open-intent-round-robin:; bash script/open-intent-round-robin.sh

# Open one random no-swap intent: random origin, random destination (different), random USDC amount.
open-intent-random-once:; bash script/open-intent-random-once.sh

# Open one Subtensor-origin no-swap intent via direct Node RPC txs (mint-if-needed, approve, open).
open-intent-direct-subtensor:; node script/js/open-intent-direct.js

# Sequential live intent-creation E2E scenarios (requires .env RPC URLs, PRIVATE_KEY, QUOTER_API_BASE_URL_TESTNET / QUOTER_API_BASE_URL_MAINNET).
test-intent-scenarios:; cd script/js && npm run test:intents

# Destination fill/open gas benchmark (6 sequential legs; requires solver + stake env for P44/P43).
gas-destination-fills:; cd script/js && npm run test:intents:gas-destination-fills

# Look up open + fill gas for existing intent txs. CASES = path to JSON or inline array.
intent-gas-lookup:; cd script/js && npm run intent-gas-lookup -- --cases "$(CASES)"

# ETH ↔ Subtensor quote matrix (USDC notionals × destination assets; 1s between quoter calls).
eth-subtensor-quote-matrix:; cd script/js && npm run quote:eth-subtensor-matrix
eth-subtensor-quote-matrix-mainnet:; cd script/js && INTENT_ENV=mainnet npm run quote:eth-subtensor-matrix

RPC_URL ?= http://localhost:8545
PRIVATE_KEY ?= ${DEFAULT_ANVIL_KEY}
GAS_PRICE = 2000000000 # 2 Gwei
ADDITIONAL_ARGS_BASE = --account mainnetIntentsDeployer --sender 0x8db35401167ef9047d6bec1b6ba32c14a0d19d38 #--with-gas-price $(GAS_PRICE)

# Flag: set to 1 to use private key, 0 to use base args
USE_PRIVATE_KEY ?= 0

ifeq ($(USE_PRIVATE_KEY),1)
  ADDITIONAL_ARGS = --private-key $(PRIVATE_KEY)
else
  ADDITIONAL_ARGS = $(ADDITIONAL_ARGS_BASE)
endif

# Optional verification (matches script: only when ETHERSCAN_API_KEY is set)
ifdef ETHERSCAN_API_KEY
  VERIFY_ARGS = --verify --etherscan-api-key $(ETHERSCAN_API_KEY)
else
  VERIFY_ARGS =
endif

# Base args for deploy scripts. Pass RPC_URL=... when invoking.
DEPLOY_BASE_ARGS = --broadcast ${ADDITIONAL_ARGS} $(VERIFY_ARGS)
NETWORK_ARGS = --rpc-url $(RPC_URL) $(DEPLOY_BASE_ARGS)

# Deployment targets (pass RPC_URL=... for each chain)
deploy-root-settler:; forge script script/DeploySettlers.s.sol:DeploySettlers --sig "deployRootSettler()" $(NETWORK_ARGS)

deploy-layerzero-settler:; forge script script/DeploySettlers.s.sol:DeploySettlers --sig "deployLayerZeroSettler()" $(NETWORK_ARGS)

deploy-settlementchain-settler:; forge script script/DeploySettlers.s.sol:DeploySettlers --sig "deploySettlementChainSettler()" $(NETWORK_ARGS)

deploy-tao-settler:; forge script script/DeploySettlers.s.sol:DeploySettlers --sig "deployTaoSettler()" --evm-version london $(NETWORK_ARGS)

# V2 mesh: its own root (rootSettlerV2Address in chains.json). Pass RPC_URL=... for each chain.
deploy-root-settler-v2:; forge script script/DeploySettlersV2.s.sol:DeploySettlersV2 --sig "deployRootSettlerV2()" $(NETWORK_ARGS)

deploy-settlementchain-settler-v2:; forge script script/DeploySettlersV2.s.sol:DeploySettlersV2 --sig "deploySettlementChainSettlerV2()" $(NETWORK_ARGS)

deploy-oft-settler-v2:; forge script script/DeploySettlersV2.s.sol:DeploySettlersV2 --sig "deployOftSettlerV2()" $(NETWORK_ARGS)

# Subtensor EVM: forge script fails (missing prevrandao). Deploys TaoGammaMintHelper + TaoFullSettlerV2 with forge create.
deploy-tao-settler-v2:; bash script/deploy-tao-settler-v2.sh

# EIP-7702 delegate target. Needs a Prague-enabled chain (Subtensor EVM is not one).
deploy-batch-executor:; forge script script/DeployBatchExecutor.s.sol:DeployBatchExecutor --sig "deployBatchExecutor()" $(NETWORK_ARGS)

# Subtensor EVM: forge script fails (missing prevrandao in block headers). Uses forge create + cast.
deploy-tao-alpha-swap:; bash script/deploy-tao-alpha-swap.sh

deploy-tao-alpha-swap-v2:; bash script/deploy-tao-alpha-swap-v2.sh

# Direct deploy for chains where forge script fails (e.g. Bittensor EVM — missing prevrandao in block headers).
# Required .env vars: USDC_ADDRESS, SETTLEMENT_CHAIN_ID, SETTLEMENT_CHAIN_USDC_ADDRESS,
#                     WETH_ADDRESS, DEFAULT_ADMIN, ROOT_SETTLER_ADDRESS,
#                     SUBTENSOR_CHAIN_ID, STARGATE_ADAPTER, DST_EID
deploy-tao-settler-direct:; forge create src/contracts/bridge-specific-settlers/TaoFullSettler.sol:TaoFullSettler \
	${NETWORK_ARGS} \
	--legacy \
	--constructor-args \
		$(USDC_ADDRESS) \
		$(SETTLEMENT_CHAIN_ID) \
		$(SETTLEMENT_CHAIN_USDC_ADDRESS) \
		$(WETH_ADDRESS) \
		$(DEFAULT_ADMIN) \
		$(ROOT_SETTLER_ADDRESS) \
		$(SUBTENSOR_CHAIN_ID) \
		$(STARGATE_ADAPTER) \
		$(DST_EID)