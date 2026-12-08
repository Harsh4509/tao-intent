// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {BatchExecutor} from "../../src/contracts/BatchExecutor.sol";
import {OftFullSettlerV2} from "../../src/contracts/bridge-specific-settlers/OftFullSettlerV2.sol";
import {SettlementChainFullSettler} from "../../src/contracts/bridge-specific-settlers/SettlementChainFullSettler.sol";
import {
    SettlementChainFullSettlerV2
} from "../../src/contracts/bridge-specific-settlers/SettlementChainFullSettlerV2.sol";
import {TaoFullSettler} from "../../src/contracts/bridge-specific-settlers/TaoFullSettler.sol";
import {TaoFullSettlerV2} from "../../src/contracts/bridge-specific-settlers/TaoFullSettlerV2.sol";
import {TaoGammaMintHelper} from "../../src/contracts/TaoGammaMintHelper.sol";
import {RootSettler} from "../../src/contracts/RootSettler.sol";
import {RootSettlerV2} from "../../src/contracts/RootSettlerV2.sol";
import {SolverExecutor} from "../../src/contracts/SolverExecutor.sol";
import {SolverExecutorFactory} from "../../src/contracts/SolverExecutorFactory.sol";
import {TaoAlphaSwap} from "../../src/contracts/TaoAlphaSwap.sol";
import {TaoAlphaSwapV2} from "../../src/contracts/TaoAlphaSwapV2.sol";
import {IADDRESS_MAPPING_ADDRESS} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {GaslessCrossChainOrder, OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {ISUBTENSOR_BALANCE_TRANSFER_ADDRESS} from "../../src/interfaces/external/ISubtensorBalanceTransfer.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {StargatePoolMock} from "../mocks/StargatePoolMock.sol";
import {MockBalanceTransferPrecompile} from "../utils/MockBalanceTransferPrecompile.sol";
import {MockRouter} from "../utils/MockRouter.sol";
import {ForceSend, MockStakingPrecompile} from "../utils/MockStakingPrecompile.sol";
import {MockWETH} from "../utils/MockWETH.sol";
import {MockWstAlpha, MockWstTao} from "../utils/MockWst.sol";
import {INEURON_ADDRESS} from "../../src/interfaces/external/INeuronPrecompile.sol";
import {IGAMMA_PRECOMPILE} from "../../src/interfaces/external/IGammaPrecompile.sol";
import {MockNeuronPrecompile} from "../mocks/MockNeuronPrecompile.sol";
import {MockGammaPrecompile} from "../mocks/MockGammaPrecompile.sol";
import {FuzzAddressMapping} from "./FuzzAddressMapping.sol";
import {FuzzWstRegistry} from "./FuzzWstRegistry.sol";
import {Clamp} from "./utils/Clamp.sol";
import {vm} from "./utils/Hevm.sol";

interface IFuzzSettlerViews {
    function orderNonce() external view returns (uint256);
    function protocolFeeBps() external view returns (uint16);
    function balanceEscrowed() external view returns (uint256);
    function balanceInFees() external view returns (uint256);
    function chainToDestinationSettler(
        uint256 chainId
    ) external view returns (bytes32);
    function ONCHAIN_ORDER_DATA_TYPEHASH() external view returns (bytes32);
    function userNonce(
        address user
    ) external view returns (uint256);
}

interface IHarnessSettler is IAccessControl {
    function setRouter(
        address newRouter
    ) external;
    function setDestinationSettler(
        uint256 chainId,
        bytes32 destinationSettler_
    ) external;
    function SOLVER_ROLE() external view returns (bytes32);
    function BRIDGER_ROLE() external view returns (bytes32);
    function REFUNDER_ROLE() external view returns (bytes32);
    function PAUSER_ROLE() external view returns (bytes32);
}

/// @notice Base contract with state variables and setup functions
abstract contract Base is Clamp {
    string[] internal ACTOR_LABELS = ["Alice", "Bob", "Charlie"];
    uint256 internal constant BLOCK_INTERVAL = 12 seconds;
    uint256 internal constant INITIAL_ETH_BALANCE = 1000 ether;
    uint256 internal constant INITIAL_TOKEN_BALANCE = 10_000;

    uint256 internal constant ACTOR_KEY_0 = 0xA11CE;
    uint256 internal constant ACTOR_KEY_1 = 0xB0B;
    uint256 internal constant ACTOR_KEY_2 = 0xC0FFEE;

    uint256 internal constant SETTLEMENT_CHAIN_ID = 8453;
    uint256 internal constant SUBTENSOR_CHAIN_ID = 964;
    uint32 internal constant DST_EID = 30_110;
    uint32 internal constant ALPHA_NETUID = 1;
    uint32 internal constant ALPHA_NETUID_B = 2;
    bytes32 internal constant GAMMA_DEPOSIT_HOTKEY = bytes32(uint256(0x5555));
    bytes32 internal constant GAMMA_RECIPIENT_COLDKEY = bytes32(uint256(0x7777));
    bytes32 internal constant STAKE_RECIPIENT_COLDKEY = bytes32(uint256(0x8888));
    address internal constant NATIVE_SENTINEL = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    uint256 internal constant RAO = 1e9;
    bytes32 internal constant DELEGATOR_HOTKEY = bytes32(uint256(0x1111));
    bytes32 internal constant MAPPED_COLDKEY = bytes32(uint256(0x2222));
    uint256 internal constant DEST_ETHEREUM = 1;
    uint32 internal constant FILL_WINDOW = 1 hours;
    uint256 internal constant SEED_USDC = 1_000_000e6;
    uint256 internal constant SEED_TOKEN = 1_000_000e18;
    uint256 internal constant UNSTAKE_RELEASE = 10e9;

    // ―――――――――――――――――――――――――― Ghosts ――――――――――――――――――――――――――

    struct Ghosts {
        // GL-12: last observed nonces per settler / actor (monotonic)
        mapping(address settler => uint256 nonce) prevOrderNonce;
        mapping(address settler => mapping(address user => uint256 nonce)) prevUserNonce;
        // GL-09 / GL-10: last observed status and fill record per tracked orderId
        mapping(bytes32 orderId => uint8 status) orderStatusSeen;
        mapping(bytes32 orderId => bytes32 fillHash) fillRecordSeen;
        // GL-16 / GL-17: root bundle history
        uint256 prevBundleId;
        mapping(uint256 bundleId => uint8 status) bundleStatusSeen;
        // GL-13: alpha fee parked on i_feeHotkey by AlphaForGamma swaps (and claimed back, once a claim handler exists)
        mapping(uint32 netuid => uint256 amount) alphaFeeParked;
        mapping(uint32 netuid => uint256 amount) alphaFeeClaimed;
        mapping(uint32 netuid => uint256 amount) prevFeeStake;
        // GL-21: highest native balance observed on taoFullSettlerV2
        uint256 maxTaoSettlerNative;
    }

    Ghosts internal ghosts;

    mapping(address settler => IFullSettlerV2.OrderData data) internal trackedV2;
    mapping(address settler => bool exists) internal hasTrackedV2;
    mapping(address settler => IFullSettlerV2.OrderData data) internal trackedSameChain;
    mapping(address settler => bool exists) internal hasTrackedSameChain;
    mapping(address settler => IFullSettler.OrderData data) internal trackedV1;
    mapping(address settler => bool exists) internal hasTrackedV1;
    uint256 internal proposedClaimAmount;
    address internal proposedRecipient;

    // ―――――――――――――――――――――――――― Actors ――――――――――――――――――――――――――

    address[] internal actors;
    uint256[] internal actorKeys;
    address internal actor;
    address internal admin;

    modifier asActor() virtual {
        vm.startPrank(actor);
        _;
        vm.stopPrank();
    }

    modifier asAdmin() virtual {
        vm.startPrank(admin);
        _;
        vm.stopPrank();
    }

    // ―――――――――――――――――――――――― Contracts ―――――――――――――――――――――――――

    MockUSDC public usdc;
    ERC20Mock public outputToken;
    MockWETH public weth;
    MockRouter public router;
    StargatePoolMock public stargate;
    MockWstTao public wstTao;
    MockWstAlpha public alphaVault;
    MockWstAlpha public alphaVaultB;
    FuzzWstRegistry public wstRegistry;
    TaoGammaMintHelper public gammaHelper;

    RootSettler public rootSettler;
    OftFullSettlerV2 public oftFullSettlerV2;
    TaoFullSettlerV2 public taoFullSettlerV2;
    TaoFullSettler public taoFullSettler;
    SettlementChainFullSettler public settlementChainFullSettler;
    SettlementChainFullSettlerV2 public settlementChainFullSettlerV2;
    TaoAlphaSwap public taoAlphaSwap;
    TaoAlphaSwapV2 public taoAlphaSwapV2;
    SolverExecutorFactory public solverExecutorFactory;
    SolverExecutor public solverExecutor;
    BatchExecutor public batchExecutor;

    address internal lzEndpoint;
    address internal trustedComposeOApp;

    // ―――――――――――――――――――――――――― Setup ―――――――――――――――――――――――――――

    function setup() internal {
        setupActors();
        _deployDependencies();
        _deployProtocol();
        _wireProtocol();
        _seedBalances();
    }

    function setupActors() internal {
        admin = address(this);
        vm.deal(admin, INITIAL_ETH_BALANCE);
        vm.label(admin, "Admin");

        actorKeys.push(ACTOR_KEY_0);
        actorKeys.push(ACTOR_KEY_1);
        actorKeys.push(ACTOR_KEY_2);
        for (uint256 i; i < actorKeys.length; i++) {
            address _actor = vm.addr(actorKeys[i]);
            actors.push(_actor);
            vm.deal(_actor, INITIAL_ETH_BALANCE);
            vm.label(_actor, ACTOR_LABELS[i]);
        }
        actor = actors[0];
    }

    function _deployDependencies() internal {
        usdc = new MockUSDC();
        outputToken = new ERC20Mock();
        weth = new MockWETH();
        router = new MockRouter();
        router.setAmountOutToReturn(1000);
        router.setAmountInToReturn(1);
        stargate = new StargatePoolMock(address(usdc), true);
        stargate.setNativeFee(1);
        wstTao = new MockWstTao();
        alphaVault = new MockWstAlpha();
        alphaVaultB = new MockWstAlpha();
        wstRegistry = new FuzzWstRegistry();

        _etch(ISTAKING_ADDRESS, address(new MockStakingPrecompile()).code);
        _etch(ISUBTENSOR_BALANCE_TRANSFER_ADDRESS, address(new MockBalanceTransferPrecompile()).code);
        _etch(IADDRESS_MAPPING_ADDRESS, address(new FuzzAddressMapping(MAPPED_COLDKEY)).code);
        // Same low-level etch path as the other precompile mocks (Medusa: typed NeuronEtch path
        // left the Neuron mock failing with a stack underflow in the pool-hotkey constructors).
        _etch(INEURON_ADDRESS, address(new MockNeuronPrecompile()).code);
        _etch(IGAMMA_PRECOMPILE, address(new MockGammaPrecompile()).code);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(type(uint64).max);
        vm.deal(ISTAKING_ADDRESS, INITIAL_ETH_BALANCE);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setStakeCreditBps(10_000);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(UNSTAKE_RELEASE);

        alphaVault.setHotkey(DELEGATOR_HOTKEY);
        alphaVault.setNetuid(ALPHA_NETUID);
        wstRegistry.setVault(ALPHA_NETUID, address(alphaVault));
        alphaVaultB.setHotkey(DELEGATOR_HOTKEY);
        alphaVaultB.setNetuid(ALPHA_NETUID_B);
        wstRegistry.setVault(ALPHA_NETUID_B, address(alphaVaultB));
        vm.deal(address(weth), INITIAL_ETH_BALANCE);
        vm.deal(address(wstTao), INITIAL_ETH_BALANCE);
        vm.deal(address(alphaVault), INITIAL_ETH_BALANCE);
        vm.deal(address(alphaVaultB), INITIAL_ETH_BALANCE);

        lzEndpoint = address(uint160(0xE1));
        trustedComposeOApp = address(uint160(0x0A11));
        vm.label(lzEndpoint, "LzEndpoint");
        vm.label(trustedComposeOApp, "TrustedComposeOApp");
    }

    function _deployProtocol() internal {
        // V2 root: inherits RootSettler unchanged, so the RootSettler handler drives it.
        rootSettler = new RootSettlerV2(address(usdc), admin, lzEndpoint, trustedComposeOApp);

        oftFullSettlerV2 = new OftFullSettlerV2(
            address(usdc),
            SETTLEMENT_CHAIN_ID,
            address(usdc),
            address(weth),
            admin,
            address(rootSettler),
            SUBTENSOR_CHAIN_ID,
            address(stargate),
            DST_EID,
            address(wstTao),
            address(wstRegistry)
        );
        gammaHelper = new TaoGammaMintHelper(admin);
        taoFullSettlerV2 = new TaoFullSettlerV2(
            address(usdc),
            SETTLEMENT_CHAIN_ID,
            address(usdc),
            address(weth),
            admin,
            address(rootSettler),
            SUBTENSOR_CHAIN_ID,
            address(stargate),
            DST_EID,
            TaoFullSettlerV2.TaoDeps({
                wstTao: address(wstTao), wstAlphaRegistry: address(wstRegistry), gammaHelper: address(gammaHelper)
            })
        );
        vm.prank(admin);
        gammaHelper.setSettler(address(taoFullSettlerV2));
        taoFullSettler = new TaoFullSettler(
            address(usdc),
            SETTLEMENT_CHAIN_ID,
            address(usdc),
            address(weth),
            admin,
            address(rootSettler),
            SUBTENSOR_CHAIN_ID,
            address(stargate),
            DST_EID
        );
        settlementChainFullSettler = new SettlementChainFullSettler(
            address(usdc),
            SETTLEMENT_CHAIN_ID,
            address(usdc),
            address(weth),
            admin,
            address(rootSettler),
            SUBTENSOR_CHAIN_ID
        );
        // The constructor requires the settlement chain to be this chain, with the same USDC.
        settlementChainFullSettlerV2 = new SettlementChainFullSettlerV2(
            address(usdc),
            block.chainid,
            address(usdc),
            address(weth),
            admin,
            address(rootSettler),
            SUBTENSOR_CHAIN_ID,
            address(stargate),
            DST_EID,
            address(wstTao),
            address(wstRegistry)
        );

        taoAlphaSwap = new TaoAlphaSwap(address(weth), admin, DELEGATOR_HOTKEY);
        taoAlphaSwapV2 =
            new TaoAlphaSwapV2(address(weth), address(wstTao), address(wstRegistry), admin, DELEGATOR_HOTKEY);
        // Gamma mints keep the existential deposit on the pool account.
        uint256 ed = MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).EXISTENTIAL_DEPOSIT_WEI();
        vm.deal(address(taoAlphaSwapV2), ed);
        vm.deal(address(gammaHelper), ed);
        solverExecutorFactory = new SolverExecutorFactory();
        solverExecutor = SolverExecutor(payable(solverExecutorFactory.deploy(actors[0], bytes32(uint256(1)))));
        batchExecutor = new BatchExecutor();
    }

    function _wireProtocol() internal {
        _wireSettler(address(oftFullSettlerV2));
        _wireSettler(address(taoFullSettlerV2));
        _wireSettler(address(taoFullSettler));
        _wireSettler(address(settlementChainFullSettler));
        _wireSettler(address(settlementChainFullSettlerV2));

        rootSettler.grantRole(rootSettler.FUNDS_RECEIVED_CALLER(), address(settlementChainFullSettler));
        rootSettler.grantRole(rootSettler.FUNDS_RECEIVED_CALLER(), address(settlementChainFullSettlerV2));
        rootSettler.setChainSettler(block.chainid, address(settlementChainFullSettler));
        rootSettler.setChainSettler(1, address(taoFullSettler));
        rootSettler.setChainSettler(SUBTENSOR_CHAIN_ID, address(taoFullSettlerV2));
        _grantRootRoles();

        taoAlphaSwap.setRouter(address(router));
        taoAlphaSwapV2.setRouter(address(router));
        _grant(address(taoAlphaSwap), taoAlphaSwap.FEE_CLAIMER_ROLE());
        _grant(address(taoAlphaSwap), taoAlphaSwap.PAUSER_ROLE());
        _grant(address(taoAlphaSwapV2), taoAlphaSwapV2.FEE_CLAIMER_ROLE());
        _grant(address(taoAlphaSwapV2), taoAlphaSwapV2.PAUSER_ROLE());
    }

    function _wireSettler(
        address settler
    ) internal {
        IHarnessSettler wired = IHarnessSettler(settler);
        wired.setRouter(address(router));
        wired.setDestinationSettler(1, bytes32(uint256(uint160(address(settlementChainFullSettler)))));
        wired.setDestinationSettler(SUBTENSOR_CHAIN_ID, bytes32(uint256(uint160(address(taoFullSettlerV2)))));
        wired.setDestinationSettler(block.chainid, bytes32(uint256(uint160(settler))));
        _grant(settler, wired.SOLVER_ROLE());
        _grant(settler, wired.BRIDGER_ROLE());
        _grant(settler, wired.REFUNDER_ROLE());
        _grant(settler, wired.PAUSER_ROLE());
    }

    function _grantRootRoles() internal {
        _grant(address(rootSettler), rootSettler.PROPOSER_ROLE());
        _grant(address(rootSettler), rootSettler.DISPUTE_RESOLVER_ROLE());
        _grant(address(rootSettler), rootSettler.PAUSER_ROLE());
        _grant(address(rootSettler), rootSettler.FEE_CLAIMER_ROLE());
    }

    function _grant(
        address target,
        bytes32 role
    ) internal {
        for (uint256 i; i < actors.length; i++) {
            IAccessControl(target).grantRole(role, actors[i]);
        }
    }

    function _seedBalances() internal {
        address[] memory spenders = new address[](9);
        spenders[0] = address(oftFullSettlerV2);
        spenders[1] = address(taoFullSettlerV2);
        spenders[2] = address(taoFullSettler);
        spenders[3] = address(settlementChainFullSettler);
        spenders[4] = address(rootSettler);
        spenders[5] = address(taoAlphaSwap);
        spenders[6] = address(taoAlphaSwapV2);
        spenders[7] = address(solverExecutor);
        spenders[8] = address(settlementChainFullSettlerV2);

        IERC20[] memory tokens = new IERC20[](6);
        tokens[0] = usdc;
        tokens[1] = outputToken;
        tokens[2] = weth;
        tokens[3] = IERC20(address(wstTao));
        tokens[4] = IERC20(address(alphaVault));
        tokens[5] = IERC20(address(alphaVaultB));

        for (uint256 i; i < actors.length; i++) {
            usdc.mint(actors[i], SEED_USDC);
            outputToken.mint(actors[i], SEED_TOKEN);
            weth.mint(actors[i], SEED_TOKEN);
            wstTao.mint(actors[i], SEED_TOKEN);
            alphaVault.mint(actors[i], SEED_TOKEN);
            alphaVaultB.mint(actors[i], SEED_TOKEN);
            vm.startPrank(actors[i]);
            for (uint256 t; t < tokens.length; t++) {
                for (uint256 s; s < spenders.length; s++) {
                    tokens[t].approve(spenders[s], type(uint256).max);
                }
            }
            vm.stopPrank();
        }

        usdc.mint(address(router), SEED_USDC);
        outputToken.mint(address(router), SEED_TOKEN);
        weth.mint(address(router), SEED_TOKEN);
        usdc.mint(address(rootSettler), SEED_USDC);
    }

    function _etch(
        address where,
        bytes memory code
    ) internal {
        (bool ok,) = address(vm).call(abi.encodeWithSignature("etch(address,bytes)", where, code));
        require(ok, "etch");
    }

    function _actorKey(
        address who
    ) internal view returns (uint256 key) {
        for (uint256 i; i < actors.length; i++) {
            if (actors[i] == who) return actorKeys[i];
        }
        return actorKeys[0];
    }

    function _clampUsdc(
        address who,
        uint256 amount
    ) internal returns (uint256) {
        uint256 balance = usdc.balanceOf(who);
        if (balance == 0) return 0;
        return clampBetween(amount, 1, balance);
    }

    function _fillDeadline() internal view returns (uint32) {
        return uint32(block.timestamp + FILL_WINDOW);
    }

    function _netAfterFee(
        address settler,
        uint256 amount
    ) internal view returns (uint256) {
        uint256 bps = IFuzzSettlerViews(settler).protocolFeeBps();
        if (bps == 0) return amount;
        return amount - ((amount * bps) / 10_000);
    }

    function _v2Input(
        address user,
        uint256 amount,
        uint256 destinationChainId
    ) internal view returns (IFullSettlerV2.InputOrderData memory input) {
        input.user = user;
        input.inputToken = address(usdc);
        input.inputAmount = amount;
        input.outputToken = address(outputToken);
        input.outputAmount = amount;
        input.destinationChainId = destinationChainId;
        input.recipient = bytes32(uint256(uint160(user)));
        input.maxProtocolFeeBps = type(uint16).max;
        input.refundTo = user;
    }

    function _v1Input(
        address user,
        uint256 amount,
        uint256 destinationChainId
    ) internal view returns (IFullSettler.InputOrderData memory input) {
        input.user = user;
        input.inputToken = address(usdc);
        input.inputAmount = amount;
        input.outputToken = address(outputToken);
        input.outputAmount = amount;
        input.destinationChainId = destinationChainId;
        input.recipient = bytes32(uint256(uint160(user)));
        input.maxProtocolFeeBps = type(uint16).max;
        input.refundTo = user;
    }

    function _v2Envelope(
        address settler,
        address user,
        uint256 amount,
        uint256 destinationChainId
    ) internal view returns (OnchainCrossChainOrder memory order) {
        order.fillDeadline = _fillDeadline();
        order.orderDataType = IFuzzSettlerViews(settler).ONCHAIN_ORDER_DATA_TYPEHASH();
        order.orderData = abi.encode(_v2Input(user, amount, destinationChainId));
    }

    /// @dev Same-chain sell on an OFT settler: escrow wstTao, a solver later pays `usdcOut` USDC to the user.
    function _v2SameChainEnvelope(
        address settler,
        address user,
        uint256 wstAmount,
        uint256 usdcOut
    ) internal view returns (OnchainCrossChainOrder memory order, IFullSettlerV2.OrderData memory tracked) {
        IFullSettlerV2.InputOrderData memory input = _v2Input(user, wstAmount, block.chainid);
        input.inputToken = address(wstTao);
        input.outputToken = address(usdc);
        input.outputAmount = usdcOut;
        order.fillDeadline = _fillDeadline();
        order.orderDataType = IFuzzSettlerViews(settler).ONCHAIN_ORDER_DATA_TYPEHASH();
        order.orderData = abi.encode(input);
        tracked = IFullSettlerV2.OrderData({
            user: user,
            fillDeadline: order.fillDeadline,
            inputToken: address(wstTao),
            inputAmount: _netAfterFee(settler, wstAmount),
            outputToken: address(usdc),
            outputAmount: usdcOut,
            originChainId: block.chainid,
            destinationChainId: block.chainid,
            recipient: bytes32(uint256(uint160(user))),
            destinationSettler: IFuzzSettlerViews(settler).chainToDestinationSettler(block.chainid),
            subtensorData: "",
            nonce: IFuzzSettlerViews(settler).orderNonce(),
            refundTo: user,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
    }

    /// @dev Native-input open: the settler wraps msg.value and swaps it to USDC on the router.
    function _v2NativeEnvelope(
        address settler,
        address user,
        uint256 nativeAmount
    ) internal view returns (OnchainCrossChainOrder memory order) {
        IFullSettlerV2.InputOrderData memory input = _v2Input(user, 1, DEST_ETHEREUM);
        input.inputTokenToSwapFrom = NATIVE_SENTINEL;
        input.inputAmountToSwapFrom = nativeAmount;
        input.poolFee = 3000;
        input.swapDeadline = _fillDeadline();
        order.fillDeadline = _fillDeadline();
        order.orderDataType = IFuzzSettlerViews(settler).ONCHAIN_ORDER_DATA_TYPEHASH();
        order.orderData = abi.encode(input);
    }

    /// @dev Destination fill of a Subtensor order on TaoFullSettlerV2 (native output, solver pays msg.value).
    function _craftSubtensorFill(
        uint8 op,
        address solver,
        address payTo,
        uint256 outputAmount,
        uint256 nonce
    ) internal view returns (bytes32 orderId, bytes memory originData, bytes memory fillerData) {
        bytes32 hotkey =
            op == uint8(TaoFullSettlerV2.SubtensorOperation.GammaMint) ? GAMMA_DEPOSIT_HOTKEY : DELEGATOR_HOTKEY;
        bytes32 coldkey = op == uint8(TaoFullSettlerV2.SubtensorOperation.GammaMint)
            ? GAMMA_RECIPIENT_COLDKEY
            : STAKE_RECIPIENT_COLDKEY;
        IFullSettlerV2.OrderData memory order = IFullSettlerV2.OrderData({
            user: solver,
            fillDeadline: _fillDeadline(),
            inputToken: address(usdc),
            inputAmount: outputAmount,
            outputToken: NATIVE_SENTINEL,
            outputAmount: outputAmount,
            originChainId: DEST_ETHEREUM,
            destinationChainId: block.chainid,
            recipient: bytes32(uint256(uint160(payTo))),
            destinationSettler: bytes32(uint256(uint160(address(taoFullSettlerV2)))),
            subtensorData: abi.encode(
                TaoFullSettlerV2.SubtensorData({
                    operationType: TaoFullSettlerV2.SubtensorOperation(op),
                    netuid: ALPHA_NETUID,
                    delegatorHotkey: hotkey,
                    recipientColdkey: coldkey,
                    amount: 1
                })
            ),
            nonce: nonce,
            refundTo: solver,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
        originData = abi.encode(order);
        orderId = keccak256(originData);
        fillerData = abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: ""}));
    }

    function _v1Envelope(
        address settler,
        address user,
        uint256 amount,
        uint256 destinationChainId
    ) internal view returns (OnchainCrossChainOrder memory order) {
        order.fillDeadline = _fillDeadline();
        order.orderDataType = IFuzzSettlerViews(settler).ONCHAIN_ORDER_DATA_TYPEHASH();
        order.orderData = abi.encode(_v1Input(user, amount, destinationChainId));
    }

    function _rememberV2(
        address settler,
        address user,
        uint256 amount,
        uint256 destinationChainId
    ) internal {
        trackedV2[settler] = IFullSettlerV2.OrderData({
            user: user,
            fillDeadline: _fillDeadline(),
            inputToken: address(usdc),
            inputAmount: _netAfterFee(settler, amount),
            outputToken: address(outputToken),
            outputAmount: amount,
            originChainId: block.chainid,
            destinationChainId: destinationChainId,
            recipient: bytes32(uint256(uint160(user))),
            destinationSettler: IFuzzSettlerViews(settler).chainToDestinationSettler(destinationChainId),
            subtensorData: "",
            nonce: IFuzzSettlerViews(settler).orderNonce(),
            refundTo: user,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
        hasTrackedV2[settler] = true;
    }

    function _rememberV1(
        address settler,
        address user,
        uint256 amount,
        uint256 destinationChainId
    ) internal {
        trackedV1[settler] = IFullSettler.OrderData({
            user: user,
            fillDeadline: _fillDeadline(),
            inputToken: address(usdc),
            inputAmount: _netAfterFee(settler, amount),
            outputToken: address(outputToken),
            outputAmount: amount,
            originChainId: block.chainid,
            destinationChainId: destinationChainId,
            recipient: bytes32(uint256(uint160(user))),
            destinationSettler: IFuzzSettlerViews(settler).chainToDestinationSettler(destinationChainId),
            subtensorData: "",
            nonce: IFuzzSettlerViews(settler).orderNonce(),
            refundTo: user
        });
        hasTrackedV1[settler] = true;
    }

    function _craftV2Fill(
        address settler,
        address solver,
        address recipient,
        uint256 outputAmount,
        uint256 nonce
    ) internal view returns (bytes32 orderId, bytes memory originData, bytes memory fillerData) {
        IFullSettlerV2.OrderData memory order = IFullSettlerV2.OrderData({
            user: solver,
            fillDeadline: _fillDeadline(),
            inputToken: address(usdc),
            inputAmount: outputAmount,
            outputToken: address(outputToken),
            outputAmount: outputAmount,
            originChainId: DEST_ETHEREUM,
            destinationChainId: block.chainid,
            recipient: bytes32(uint256(uint160(recipient))),
            destinationSettler: bytes32(uint256(uint160(settler))),
            subtensorData: "",
            nonce: nonce,
            refundTo: solver,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
        originData = abi.encode(order);
        orderId = keccak256(originData);
        fillerData = abi.encode(IFullSettlerV2.FillData({payTo: recipient, swapData: ""}));
    }

    function _craftV1Fill(
        address settler,
        address solver,
        address recipient,
        uint256 outputAmount,
        uint256 nonce
    ) internal view returns (bytes32 orderId, bytes memory originData) {
        IFullSettler.OrderData memory order = IFullSettler.OrderData({
            user: solver,
            fillDeadline: _fillDeadline(),
            inputToken: address(usdc),
            inputAmount: outputAmount,
            outputToken: address(outputToken),
            outputAmount: outputAmount,
            originChainId: DEST_ETHEREUM,
            destinationChainId: block.chainid,
            recipient: bytes32(uint256(uint160(recipient))),
            destinationSettler: bytes32(uint256(uint160(settler))),
            subtensorData: "",
            nonce: nonce,
            refundTo: solver
        });
        originData = abi.encode(order);
        orderId = keccak256(originData);
    }

    function _clampSend(
        address settler,
        uint256 payment,
        uint256 fee
    ) internal returns (uint256, uint256) {
        uint256 escrow = IFuzzSettlerViews(settler).balanceEscrowed();
        uint256 fees = IFuzzSettlerViews(settler).balanceInFees();
        if (escrow == 0 && fees == 0) return (0, 0);
        payment = escrow == 0 ? 0 : clampBetween(payment, 1, escrow);
        fee = fees == 0 ? 0 : fee % (fees + 1);
        if (payment + fee == 0) return (0, 0);
        return (payment, fee);
    }

    function _signGasless(
        address settler,
        GaslessCrossChainOrder memory order,
        uint256 key
    ) internal returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "GaslessCrossChainOrder(address originSettler,address user,uint256 nonce,uint256 originChainId,uint32 openDeadline,uint32 fillDeadline,bytes32 orderDataType,bytes orderData)"
                ),
                order.originSettler,
                order.user,
                order.nonce,
                order.originChainId,
                order.openDeadline,
                order.fillDeadline,
                order.orderDataType,
                keccak256(order.orderData)
            )
        );
        bytes32 domainSeparator = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("FullSettlerV2"),
                keccak256("1"),
                block.chainid,
                settler
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, MessageHashUtils.toTypedDataHash(domainSeparator, structHash));
        return abi.encodePacked(r, s, v);
    }

    function _gaslessOrder(
        address settler,
        address user,
        uint256 amount
    ) internal returns (GaslessCrossChainOrder memory order, bytes memory signature) {
        OnchainCrossChainOrder memory onchain = _v2Envelope(settler, user, amount, DEST_ETHEREUM);
        order = GaslessCrossChainOrder({
            originSettler: settler,
            user: user,
            nonce: IFuzzSettlerViews(settler).userNonce(user),
            originChainId: block.chainid,
            openDeadline: _fillDeadline(),
            fillDeadline: onchain.fillDeadline,
            orderDataType: onchain.orderDataType,
            orderData: onchain.orderData
        });
        signature = _signGasless(settler, order, _actorKey(user));
    }

    function _repaymentLeaf(
        address recipient,
        uint256 amount
    ) internal view returns (bytes32 leaf) {
        bytes32 bondTokenBytes = bytes32(uint256(uint160(address(usdc))));
        assembly {
            let ptr := mload(0x40)
            mstore(ptr, recipient)
            mstore(add(ptr, 0x20), bondTokenBytes)
            mstore(add(ptr, 0x40), amount)
            leaf := keccak256(ptr, 0x60)
        }
    }

    function _donateUsdc(
        address to,
        uint256 amount
    ) internal {
        uint256 balance = usdc.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        vm.prank(actor);
        usdc.transfer(to, amount);
    }

    function _donateEth(
        address to,
        uint256 amount
    ) internal {
        if (actor.balance == 0) return;
        amount = clampBetween(amount, 1, actor.balance);
        vm.prank(actor);
        new ForceSend{value: amount}(payable(to));
    }

    // ――――――――――――――――――――――――― Helpers ――――――――――――――――――――――――――

    // Maps an arbitrary address to an actor address
    function toActor(
        address addy
    ) internal view returns (address) {
        return actors[uint256(uint160(addy)) % actors.length];
    }

    // Maps an arbitrary address to an actor address that is different from the current actor
    function toActorNotCurrent(
        address addy
    ) internal view returns (address) {
        address _actor = actors[uint256(uint160(addy)) % actors.length];
        if (_actor == actor) {
            _actor = actors[(uint256(uint160(addy)) + 1) % actors.length];
        }
        return _actor;
    }

    // Sums the native token balances of all actors
    function sumActorsBalances() internal view returns (uint256 sumOfBalances) {
        for (uint256 i; i < actors.length; i++) {
            sumOfBalances += actors[i].balance;
        }
    }

    // Sums the ERC-20 token balances of all actors for a given token
    function sumActorsERC20Balances(
        address _token
    ) internal view returns (uint256 sumOfBalances) {
        for (uint256 i; i < actors.length; i++) {
            bytes memory data = abi.encodeWithSignature("balanceOf(address)", actors[i]);
            (bool success, bytes memory result) = _token.staticcall(data);
            require(success, "sumActorsERC20Balances: failed to get balance");
            sumOfBalances += abi.decode(result, (uint256));
        }
    }

    function skipBlocks(
        uint256 blocks
    ) internal {
        vm.roll(block.number + blocks);
        vm.warp(block.timestamp + blocks * BLOCK_INTERVAL);
    }

    function skipTime(
        uint256 time
    ) internal {
        uint256 blocks = (time + BLOCK_INTERVAL - 1) / BLOCK_INTERVAL;
        vm.roll(block.number + blocks);
        vm.warp(block.timestamp + time);
    }
}
