// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

import {TaoFullSettlerV2} from "../../src/contracts/bridge-specific-settlers/TaoFullSettlerV2.sol";
import {TaoGammaMintHelper} from "../../src/contracts/TaoGammaMintHelper.sol";
import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {IGammaPrecompile, IGAMMA_PRECOMPILE} from "../../src/interfaces/external/IGammaPrecompile.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {GammaMintLib} from "../../src/libraries/GammaMintLib.sol";
import {MockGammaPrecompile} from "../mocks/MockGammaPrecompile.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {StargatePoolMock} from "../mocks/StargatePoolMock.sol";
import {MockStakingPrecompile} from "../utils/MockStakingPrecompile.sol";
import {MockWETH} from "../utils/MockWETH.sol";
import {NeuronEtch} from "../utils/NeuronEtch.sol";

contract MockGammaRegistry {
    function vaultFor(
        uint256
    ) external pure returns (address) {
        return address(0);
    }

    function netuidFor(
        address
    ) external pure returns (uint256) {
        return 0;
    }
}

contract TaoFullSettlerV2GammaTest is Test {
    using AddressToBytes32 for address;

    uint256 internal constant TAO_IN = 1 ether;
    uint256 internal constant GAMMA_OUT = 1 ether;
    uint256 internal constant SUBTENSOR = 964;

    TaoFullSettlerV2 internal tao;
    MockUSDC internal usdc;
    MockWETH internal weth;
    MockGammaPrecompile internal gamma;

    address internal admin = makeAddr("admin");
    address internal user = makeAddr("user");
    address internal solver = makeAddr("solver");
    address internal recipient = makeAddr("recipient");
    address internal payTo = makeAddr("payTo");
    bytes32 internal hotkey = bytes32(uint256(0x1111));
    /// @dev Helper/settler mapped coldkey (payer).
    bytes32 internal selfColdkey = bytes32(uint256(0x2222));
    /// @dev User deposit owner — must differ from selfColdkey.
    bytes32 internal coldkey = bytes32(uint256(0x4444));

    function setUp() public {
        usdc = new MockUSDC();
        weth = new MockWETH();
        gamma = new MockGammaPrecompile();
        vm.etch(IGAMMA_PRECOMPILE, address(gamma).code);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(type(uint64).max);
        vm.etch(ISTAKING_ADDRESS, address(new MockStakingPrecompile()).code);
        vm.deal(ISTAKING_ADDRESS, 100 ether);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setStakeCreditBps(10_000);
        NeuronEtch.etch();
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(0)),
            abi.encode(bytes32(0))
        );

        TaoGammaMintHelper gammaHelper = new TaoGammaMintHelper(admin);
        tao = new TaoFullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            SUBTENSOR,
            address(new StargatePoolMock(address(usdc), true)),
            30_110,
            TaoFullSettlerV2.TaoDeps({
                wstTao: address(new ERC20Mock()),
                wstAlphaRegistry: address(new MockGammaRegistry()),
                gammaHelper: address(gammaHelper)
            })
        );
        vm.startPrank(admin);
        gammaHelper.setSettler(address(tao));
        tao.setDestinationSettler(SUBTENSOR, address(tao).toBytes32());
        tao.setDestinationSettler(block.chainid, address(tao).toBytes32());
        tao.grantRole(tao.SOLVER_ROLE(), solver);
        vm.stopPrank();

        usdc.mint(user, 10_000e6);
        vm.prank(user);
        usdc.approve(address(tao), type(uint256).max);
        vm.deal(solver, 10 ether);
        // Gamma mint runs in the helper; alpha stake still maps the settler.
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(gammaHelper)),
            abi.encode(selfColdkey)
        );
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(tao)),
            abi.encode(selfColdkey)
        );
    }

    function test_fill_gamma_credits_the_recipient_and_stores_the_delta() public {
        IFullSettlerV2.OrderData memory order = _gammaOrder(1, 1, hotkey, coldkey);
        IFullSettlerV2.OrderData memory stored = _gammaOrder(TAO_IN / 1e9, 1, hotkey, coldkey);
        vm.expectEmit(true, true, false, true, address(tao));
        emit IFullSettlerV2.IntentFilled(solver, payTo, stored);

        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(order)), abi.encode(order), _pay());

        (, bytes32 owner, uint64 balance,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(1, hotkey);
        assertEq(balance, TAO_IN / 1e9);
        assertEq(owner, coldkey);
        assertEq(IGAMMA_PRECOMPILE.balance, 0);
        assertEq(address(tao).balance, TAO_IN % 1e9);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).transferCalls(), 1);
    }

    function test_fill_gamma_stores_only_the_new_credit_on_a_funded_deposit() public {
        IFullSettlerV2.OrderData memory first = _gammaOrder(1, 1, hotkey, coldkey);
        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(first)), abi.encode(first), _pay());

        uint256 credit = TAO_IN / 1e9;
        IFullSettlerV2.OrderData memory second = _gammaOrder(1, 1, hotkey, coldkey);
        second.nonce = 2;
        IFullSettlerV2.OrderData memory emitted = _gammaOrder(credit, 1, hotkey, coldkey);
        emitted.nonce = 2;
        vm.expectEmit(true, true, false, true, address(tao));
        emit IFullSettlerV2.IntentFilled(solver, payTo, emitted);

        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(second)), abi.encode(second), _pay());

        (,, uint64 balance,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(1, hotkey);
        assertEq(balance, credit * 2);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).transferCalls(), 2);
    }

    function test_fill_gamma_reverts_on_a_shortfall_against_a_funded_deposit() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(1, hotkey, coldkey, uint64(GAMMA_OUT));
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(1);
        IFullSettlerV2.OrderData memory order = _gammaOrder(GAMMA_OUT, 1, hotkey, coldkey);
        // Mint enforces minAmountOut; a short credit never reaches the funded deposit.
        vm.expectRevert(MockGammaPrecompile.InvalidAmount.selector);
        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(order)), abi.encode(order), _pay());
        (,, uint64 balance,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(1, hotkey);
        assertEq(balance, GAMMA_OUT);
    }

    function test_fill_gamma_reverts_on_a_shortfall() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(1);
        IFullSettlerV2.OrderData memory order = _gammaOrder(GAMMA_OUT, 1, hotkey, coldkey);
        // Mint itself reverts when credited < minAmountOut.
        vm.expectRevert(MockGammaPrecompile.InvalidAmount.selector);
        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(order)), abi.encode(order), _pay());
    }

    function test_fill_gamma_reverts_when_the_deposit_has_another_owner() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(1, hotkey, bytes32(uint256(0x9999)), 1);
        IFullSettlerV2.OrderData memory order = _gammaOrder(1, 1, hotkey, coldkey);
        vm.expectRevert(GammaMintLib.GammaMintLib__InvalidDeposit.selector);
        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(order)), abi.encode(order), _pay());
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).mintCalls(), 0);
    }

    function test_open_gamma_rejects_a_zero_or_oversized_min_or_netuid() public {
        IFullSettlerV2.InputOrderData memory zeroMin = _gammaInput(1, hotkey, coldkey);
        zeroMin.subtensorData = abi.encode(
            TaoFullSettlerV2.SubtensorData({
                operationType: TaoFullSettlerV2.SubtensorOperation.GammaMint,
                netuid: 1,
                delegatorHotkey: hotkey,
                recipientColdkey: coldkey,
                amount: 0
            })
        );
        _expectOpenRevert(zeroMin, IFullSettlerV2.FullSettler__InvalidAmount.selector);

        IFullSettlerV2.InputOrderData memory bigNet = _gammaInput(1, hotkey, coldkey);
        bigNet.subtensorData = abi.encode(
            TaoFullSettlerV2.SubtensorData({
                operationType: TaoFullSettlerV2.SubtensorOperation.GammaMint,
                netuid: uint32(uint256(type(uint16).max) + 1),
                delegatorHotkey: hotkey,
                recipientColdkey: coldkey,
                amount: GAMMA_OUT
            })
        );
        _expectOpenRevert(bigNet, IFullSettlerV2.FullSettler__InvalidCall.selector);
    }

    function test_fill_gamma_reverts_when_gamma_is_disabled_or_the_price_is_stale() public {
        IFullSettlerV2.OrderData memory order = _gammaOrder(GAMMA_OUT, 1, hotkey, coldkey);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setDisabled(true);
        vm.expectRevert(MockGammaPrecompile.GammaDisabled.selector);
        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(order)), abi.encode(order), _pay());

        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setDisabled(false);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setStale(true);
        vm.expectRevert(MockGammaPrecompile.TaoUsdPriceUnavailable.selector);
        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(order)), abi.encode(order), _pay());
    }

    function test_fill_gamma_reverts_for_root_a_zero_hotkey_or_a_zero_recipient() public {
        _expectFillRevert(_gammaOrder(GAMMA_OUT, 0, hotkey, coldkey));
        _expectFillRevert(_gammaOrder(GAMMA_OUT, 1, bytes32(0), coldkey));
        _expectFillRevert(_gammaOrder(GAMMA_OUT, 1, hotkey, bytes32(0)));
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).mintCalls(), 0);
    }

    function test_open_gamma_pulls_usdc_and_does_not_mint() public {
        IFullSettlerV2.InputOrderData memory input = _gammaInput(1, hotkey, coldkey);
        OnchainCrossChainOrder memory opened = _envelope(input);
        vm.prank(user);
        tao.open(opened);

        assertEq(tao.balanceEscrowed(), 1000e6);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).mintCalls(), 0);
    }

    function test_open_gamma_rejects_a_zero_netuid_hotkey_or_recipient() public {
        _expectOpenRevert(_gammaInput(0, hotkey, coldkey), IFullSettlerV2.FullSettler__InvalidCall.selector);
        _expectOpenRevert(_gammaInput(1, bytes32(0), coldkey), IFullSettlerV2.FullSettler__InvalidCall.selector);
        _expectOpenRevert(_gammaInput(1, hotkey, bytes32(0)), IFullSettlerV2.FullSettler__InvalidRecipient.selector);
        assertEq(tao.balanceEscrowed(), 0);
    }

    function test_open_gamma_without_a_token_reverts() public {
        IFullSettlerV2.InputOrderData memory input = _gammaInput(1, hotkey, coldkey);
        input.inputToken = address(0);
        OnchainCrossChainOrder memory opened = _envelope(input);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidInputToken.selector);
        vm.prank(user);
        tao.open(opened);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).mintCalls(), 0);
    }

    function test_open_rejects_an_unknown_operation() public {
        IFullSettlerV2.InputOrderData memory input = _gammaInput(1, hotkey, coldkey);
        input.subtensorData = abi.encode(uint256(4), uint256(1), hotkey, coldkey, GAMMA_OUT);
        OnchainCrossChainOrder memory opened = _envelope(input);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(user);
        tao.open(opened);
    }

    function test_alpha_fill_does_not_call_gamma() public {
        IFullSettlerV2.OrderData memory order = _gammaOrder(1e9, 1, hotkey, coldkey);
        order.outputToken = tao.NATIVE_TOKEN();
        order.subtensorData = abi.encode(
            TaoFullSettlerV2.SubtensorData({
                operationType: TaoFullSettlerV2.SubtensorOperation.AlphaStake,
                netuid: 1,
                delegatorHotkey: hotkey,
                recipientColdkey: coldkey,
                amount: 1e9
            })
        );
        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(order)), abi.encode(order), _pay());
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).mintCalls(), 0);
        assertEq(MockStakingPrecompile(payable(ISTAKING_ADDRESS)).addStakeCalls(), 1);
    }

    function test_fill_gamma_reverts_when_helper_settler_unset() public {
        TaoGammaMintHelper unbound = new TaoGammaMintHelper(admin);
        TaoFullSettlerV2 unboundTao = new TaoFullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            SUBTENSOR,
            address(new StargatePoolMock(address(usdc), true)),
            30_110,
            TaoFullSettlerV2.TaoDeps({
                wstTao: address(new ERC20Mock()),
                wstAlphaRegistry: address(new MockGammaRegistry()),
                gammaHelper: address(unbound)
            })
        );
        // Deliberately skip unbound.setSettler(unboundTao).
        vm.startPrank(admin);
        unboundTao.setDestinationSettler(block.chainid, address(unboundTao).toBytes32());
        unboundTao.grantRole(unboundTao.SOLVER_ROLE(), solver);
        vm.stopPrank();
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(unbound)),
            abi.encode(selfColdkey)
        );

        IFullSettlerV2.OrderData memory order = _gammaOrder(1, 1, hotkey, coldkey);
        order.destinationSettler = address(unboundTao).toBytes32();
        vm.expectRevert(TaoGammaMintHelper.TaoGammaMintHelper__OnlySettler.selector);
        vm.prank(solver);
        unboundTao.fill{value: TAO_IN}(keccak256(abi.encode(order)), abi.encode(order), _pay());
    }

    function _expectFillRevert(
        IFullSettlerV2.OrderData memory order
    ) private {
        vm.expectRevert();
        vm.prank(solver);
        tao.fill{value: TAO_IN}(keccak256(abi.encode(order)), abi.encode(order), _pay());
    }

    function _expectOpenRevert(
        IFullSettlerV2.InputOrderData memory input,
        bytes4 selector
    ) private {
        OnchainCrossChainOrder memory opened = _envelope(input);
        vm.expectRevert(selector);
        vm.prank(user);
        tao.open(opened);
    }

    function _gammaOrder(
        uint256 minGamma,
        uint32 netuid,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) private view returns (IFullSettlerV2.OrderData memory order) {
        order = IFullSettlerV2.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 hours),
            inputToken: address(usdc),
            inputAmount: 1000e6,
            outputToken: tao.NATIVE_TOKEN(),
            outputAmount: TAO_IN,
            originChainId: block.chainid + 1,
            destinationChainId: block.chainid,
            recipient: recipient.toBytes32(),
            destinationSettler: address(tao).toBytes32(),
            subtensorData: abi.encode(
                TaoFullSettlerV2.SubtensorData({
                    operationType: TaoFullSettlerV2.SubtensorOperation.GammaMint,
                    netuid: netuid,
                    delegatorHotkey: depositHotkey,
                    recipientColdkey: recipientColdkey,
                    amount: minGamma
                })
            ),
            nonce: 1,
            refundTo: user,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
    }

    function _gammaInput(
        uint32 netuid,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) private view returns (IFullSettlerV2.InputOrderData memory input) {
        input = IFullSettlerV2.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: 1000e6,
            outputToken: tao.NATIVE_TOKEN(),
            outputAmount: TAO_IN,
            destinationChainId: SUBTENSOR,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: abi.encode(
                TaoFullSettlerV2.SubtensorData({
                    operationType: TaoFullSettlerV2.SubtensorOperation.GammaMint,
                    netuid: netuid,
                    delegatorHotkey: depositHotkey,
                    recipientColdkey: recipientColdkey,
                    amount: GAMMA_OUT
                })
            ),
            refundTo: user,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
    }

    function _envelope(
        IFullSettlerV2.InputOrderData memory input
    ) private view returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: tao.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(input)
        });
    }

    function _pay() private view returns (bytes memory) {
        return abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: ""}));
    }
}
