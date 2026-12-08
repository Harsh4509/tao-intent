// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {TaoFullSettler} from "../../src/contracts/bridge-specific-settlers/TaoFullSettler.sol";
import {IDestinationSettler} from "../../src/interfaces/external/ERC7683.sol";
import {IV3SwapRouter} from "../../src/interfaces/external/IV3SwapRouter.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {SettlerCommonLib} from "../../src/libraries/SettlerCommonLib.sol";
import {SolverExecutor} from "../../src/contracts/SolverExecutor.sol";
import {WstFillCallBuilder} from "../../src/contracts/WstFillCallBuilder.sol";
import {MockStakingPrecompile} from "../../test/utils/MockStakingPrecompile.sol";
import {MockWETH} from "../../test/utils/MockWETH.sol";

contract WstFillCallBuilderTest is Test {
    uint256 internal constant USDC_AMOUNT = 10e6;
    uint256 internal constant MIN_WTAO_OUT = 1e18;
    uint256 internal constant MIN_UNITS_OUT = 2;
    uint256 internal constant OUTPUT_AMOUNT = 1e9;

    WstFillCallBuilder internal builder;
    SolverExecutor internal exec;
    ERC20Mock internal usdc;
    MockWETH internal wtao;
    MockExactRouter internal router;
    MockWstVault internal vault;
    MockFillSettler internal settler;
    address internal solver = makeAddr("solver");
    address internal recipient = makeAddr("recipient");

    function setUp() public {
        builder = new WstFillCallBuilder();
        exec = new SolverExecutor(solver);
        usdc = new ERC20Mock();
        wtao = new MockWETH();
        router = new MockExactRouter();
        vault = new MockWstVault();
        settler = new MockFillSettler(IERC20(address(vault)), recipient, OUTPUT_AMOUNT);
        vm.deal(address(router), 1 ether);
        usdc.mint(solver, USDC_AMOUNT);
        vm.prank(solver);
        usdc.approve(address(exec), USDC_AMOUNT);
    }

    function test_previewTokenWei_scalesUnits() public view {
        (uint256 units, uint256 tokenWei) = builder.previewTokenWei(address(vault), MIN_WTAO_OUT);
        assertEq(units, 7);
        assertEq(tokenWei, 7e9);
    }

    function test_buildWstTaoCalls_revertsWhenUnitsShort() public {
        WstFillCallBuilder.WstTaoFillParams memory params = _taoParams();
        params.outputAmount = (MIN_UNITS_OUT * 1e9) + 1;
        vm.expectRevert(
            abi.encodeWithSelector(
                WstFillCallBuilder.WstFillCallBuilder__UnitsShort.selector, MIN_UNITS_OUT * 1e9, params.outputAmount
            )
        );
        builder.buildWstTaoCalls(params);
    }

    function test_buildWstTaoCalls_revertsOnZeroExecutor() public {
        WstFillCallBuilder.WstTaoFillParams memory params = _taoParams();
        params.executor = address(0);
        vm.expectRevert(WstFillCallBuilder.WstFillCallBuilder__ZeroAddress.selector);
        builder.buildWstTaoCalls(params);
    }

    function test_buildWstTaoCalls_revertsWhenTaoNotWholeRao() public {
        WstFillCallBuilder.WstTaoFillParams memory params = _taoParams();
        params.minWtaoOut = 1e18 + 1;
        vm.expectRevert(WstFillCallBuilder.WstFillCallBuilder__TaoNotWholeRao.selector);
        builder.buildWstTaoCalls(params);
    }

    function test_buildWstAlphaCalls_revertsWhenTaoNotWholeRao() public {
        WstFillCallBuilder.WstAlphaFillParams memory params = _alphaParams();
        params.minWtaoOut = 1e18 + 1;
        vm.expectRevert(WstFillCallBuilder.WstFillCallBuilder__TaoNotWholeRao.selector);
        builder.buildWstAlphaCalls(params);
    }

    function test_buildWstAlphaCalls_revertsOnZeroHotkey() public {
        vault.setHotkey(bytes32(0));
        vm.expectRevert(WstFillCallBuilder.WstFillCallBuilder__ZeroAddress.selector);
        builder.buildWstAlphaCalls(_alphaParams());
    }

    function test_buildWstTaoCalls_executesFillFromExecutor() public {
        SolverExecutor.Call[] memory calls = builder.buildWstTaoCalls(_taoParams());
        IV3SwapRouter.ExactInputSingleParams memory swap = _decodeSwap(calls[2].data);
        assertEq(swap.tokenIn, address(usdc));
        assertEq(swap.tokenOut, address(wtao));
        assertEq(swap.recipient, address(exec));
        assertEq(swap.amountIn, USDC_AMOUNT);
        assertEq(swap.amountOutMinimum, MIN_WTAO_OUT);
        assertEq(calls[4].target, address(vault));
        assertEq(calls[4].value, MIN_WTAO_OUT);

        vm.prank(solver);
        exec.execute(calls);

        assertEq(settler.lastSolver(), address(exec));
        assertEq(settler.lastFillerDataLength(), 0);
        assertEq(vault.balanceOf(recipient), OUTPUT_AMOUNT);
        assertEq(vault.balanceOf(address(exec)), (MIN_UNITS_OUT * 1e9) - OUTPUT_AMOUNT);
    }

    function test_buildWstAlphaCalls_stakesThenDeposits() public view {
        SolverExecutor.Call[] memory calls = builder.buildWstAlphaCalls(_alphaParams());
        assertEq(calls.length, 9);
        assertEq(calls[4].target, ISTAKING_ADDRESS);
        assertEq(calls[4].value, 0);
        (bytes32 hotkey, uint256 amount, uint256 netuid) =
            abi.decode(_dropSelector(calls[4].data), (bytes32, uint256, uint256));
        assertEq(hotkey, vault.hotkey());
        assertEq(amount, MIN_WTAO_OUT / 1e9);
        assertEq(netuid, vault.i_netuid());
        (address spender, uint256 approveNetuid, uint256 alphaApproved) =
            abi.decode(_dropSelector(calls[5].data), (address, uint256, uint256));
        assertEq(spender, address(vault));
        assertEq(approveNetuid, vault.i_netuid());
        assertEq(alphaApproved, 5e9);
        assertEq(calls[8].target, address(settler));
    }

    function test_buildV2_appendsPayToAndLeavesV1Fill() public view {
        address payTo = address(0xabc);
        WstFillCallBuilder.WstTaoFillParams memory tao = _taoParams();
        SolverExecutor.Call[] memory v1 = builder.buildWstTaoCalls(tao);
        SolverExecutor.Call[] memory v2 = builder.buildWstTaoCallsV2(tao, payTo);
        assertEq(v1[6].data, abi.encodeCall(IDestinationSettler.fill, (tao.orderId, tao.originData, bytes(""))));
        assertEq(
            v2[6].data,
            abi.encodeCall(
                IDestinationSettler.fill,
                (tao.orderId, tao.originData, abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: bytes("")})))
            )
        );

        WstFillCallBuilder.WstAlphaFillParams memory alpha = _alphaParams();
        SolverExecutor.Call[] memory alphaV2 = builder.buildWstAlphaCallsV2(alpha, payTo);
        assertEq(
            alphaV2[8].data,
            abi.encodeCall(
                IDestinationSettler.fill,
                (
                    alpha.orderId,
                    alpha.originData,
                    abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: bytes("")}))
                )
            )
        );
    }

    function _taoParams() internal view returns (WstFillCallBuilder.WstTaoFillParams memory) {
        return WstFillCallBuilder.WstTaoFillParams({
            executor: address(exec),
            owner: solver,
            usdc: address(usdc),
            usdcAmount: USDC_AMOUNT,
            swapRouter: address(router),
            wtao: address(wtao),
            poolFee: 100,
            minWtaoOut: MIN_WTAO_OUT,
            wstTao: address(vault),
            minUnitsOut: MIN_UNITS_OUT,
            settler: address(settler),
            orderId: bytes32(uint256(1)),
            originData: hex"1234",
            outputAmount: OUTPUT_AMOUNT
        });
    }

    function _alphaParams() internal view returns (WstFillCallBuilder.WstAlphaFillParams memory) {
        return WstFillCallBuilder.WstAlphaFillParams({
            executor: address(exec),
            owner: solver,
            usdc: address(usdc),
            usdcAmount: USDC_AMOUNT,
            swapRouter: address(router),
            wtao: address(wtao),
            poolFee: 100,
            minWtaoOut: MIN_WTAO_OUT,
            wstAlpha: address(vault),
            alphaAmount: 5e9,
            minUnitsOut: MIN_UNITS_OUT,
            settler: address(settler),
            orderId: bytes32(uint256(1)),
            originData: hex"1234",
            outputAmount: OUTPUT_AMOUNT
        });
    }

    function _decodeSwap(
        bytes memory data
    ) internal pure returns (IV3SwapRouter.ExactInputSingleParams memory) {
        return abi.decode(_dropSelector(data), (IV3SwapRouter.ExactInputSingleParams));
    }

    function _dropSelector(
        bytes memory data
    ) internal pure returns (bytes memory payload) {
        payload = new bytes(data.length - 4);
        for (uint256 i = 0; i < payload.length; ++i) {
            payload[i] = data[i + 4];
        }
    }
}

contract MockExactRouter {
    function exactInputSingle(
        IV3SwapRouter.ExactInputSingleParams calldata params
    ) external returns (uint256) {
        IERC20(params.tokenIn).transferFrom(msg.sender, address(this), params.amountIn);
        MockWETH(payable(params.tokenOut)).deposit{value: params.amountOutMinimum}();
        IERC20(params.tokenOut).transfer(params.recipient, params.amountOutMinimum);
        return params.amountOutMinimum;
    }
}

contract MockWstVault is ERC20Mock {
    bytes32 public hotkey = bytes32(uint256(0xA11CE));
    uint256 public i_netuid = 42;

    function setHotkey(
        bytes32 hotkey_
    ) external {
        hotkey = hotkey_;
    }

    function previewDeposit(
        uint256
    ) external pure returns (uint256) {
        return 7;
    }

    function deposit(
        address receiver,
        uint256 minUnitsOut
    ) external payable returns (uint256, uint256) {
        _mint(receiver, minUnitsOut * 1e9);
        return (minUnitsOut, msg.value / 1e9);
    }

    function deposit(
        uint256 alphaAmount,
        address receiver,
        uint256 minUnitsOut
    ) external returns (uint256, uint256) {
        _mint(receiver, minUnitsOut * 1e9);
        return (minUnitsOut, alphaAmount);
    }
}

contract MockFillSettler {
    address public lastSolver;
    uint256 public lastFillerDataLength;
    IERC20 public wst;
    address public recipient;
    uint256 public outputAmount;

    constructor(
        IERC20 wst_,
        address recipient_,
        uint256 outputAmount_
    ) {
        wst = wst_;
        recipient = recipient_;
        outputAmount = outputAmount_;
    }

    function fill(
        bytes32,
        bytes calldata,
        bytes calldata fillerData
    ) external {
        lastSolver = msg.sender;
        lastFillerDataLength = fillerData.length;
        wst.transferFrom(msg.sender, recipient, outputAmount);
    }
}

/// @dev Both wst batches against TaoFullSettler and the staking precompile mock, including the missing-role revert.
contract WstFillCallBuilderSettlerTest is Test {
    using AddressToBytes32 for address;
    using SettlerCommonLib for IFullSettler.OrderData;

    uint256 internal constant USDC_AMOUNT = 10e6;
    uint256 internal constant MIN_WTAO_OUT = 1e18;
    uint256 internal constant MIN_UNITS_OUT = 2;
    uint256 internal constant OUTPUT_AMOUNT = 1e9;
    uint256 internal constant ALPHA_AMOUNT = 5e9;
    bytes32 internal constant EXECUTOR_COLDKEY = bytes32(uint256(0x2222));

    WstFillCallBuilder internal builder;
    SolverExecutor internal exec;
    TaoFullSettler internal taoSettler;
    ERC20Mock internal usdc;
    MockWETH internal wtao;
    MockExactRouter internal router;
    MockWstVault internal vault;
    address internal admin = makeAddr("admin");
    address internal solver = makeAddr("solver");
    address internal recipient = makeAddr("recipient");

    function setUp() public {
        builder = new WstFillCallBuilder();
        exec = new SolverExecutor(solver);
        usdc = new ERC20Mock();
        wtao = new MockWETH();
        router = new MockExactRouter();
        vault = new MockWstVault();
        vm.deal(address(router), 1 ether);
        vm.deal(address(wtao), 10 ether);

        MockStakingPrecompile staking = new MockStakingPrecompile();
        vm.etch(ISTAKING_ADDRESS, address(staking).code);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setStakeCreditBps(10_000);
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(exec)),
            abi.encode(EXECUTOR_COLDKEY)
        );

        taoSettler = new TaoFullSettler(
            address(usdc),
            5,
            address(usdc),
            address(wtao),
            admin,
            makeAddr("rootSettler"),
            945,
            makeAddr("stargateAdapter"),
            30_110
        );
        vm.prank(admin);
        taoSettler.setRouter(address(router));

        usdc.mint(solver, USDC_AMOUNT * 2);
        vm.prank(solver);
        usdc.approve(address(exec), type(uint256).max);
    }

    function test_buildWstTaoCalls_fillsOnTaoFullSettler() public {
        _grantSolver();

        SolverExecutor.Call[] memory calls = builder.buildWstTaoCalls(_taoParams());
        vm.prank(solver);
        exec.execute(calls);

        assertEq(vault.balanceOf(recipient), OUTPUT_AMOUNT);
        assertEq(vault.balanceOf(address(exec)), (MIN_UNITS_OUT * 1e9) - OUTPUT_AMOUNT);
        assertEq(
            taoSettler.fillRecords(_orderId()), SettlerCommonLib.fillRecordHash(address(exec), uint32(block.timestamp))
        );
    }

    function test_buildWstTaoCalls_revertsWithoutSolverRole() public {
        SolverExecutor.Call[] memory calls = builder.buildWstTaoCalls(_taoParams());
        bytes32 solverRole = taoSettler.SOLVER_ROLE();
        vm.expectRevert(
            abi.encodeWithSelector(
                SolverExecutor.SolverExecutor__CallFailed.selector,
                6,
                abi.encodeWithSelector(
                    IAccessControl.AccessControlUnauthorizedAccount.selector, address(exec), solverRole
                )
            )
        );
        vm.prank(solver);
        exec.execute(calls);
    }

    function test_buildWstAlphaCalls_fillsOnTaoFullSettler() public {
        _grantSolver();

        SolverExecutor.Call[] memory calls = builder.buildWstAlphaCalls(_alphaParams());
        vm.prank(solver);
        exec.execute(calls);

        assertEq(vault.balanceOf(recipient), OUTPUT_AMOUNT);
        assertEq(
            MockStakingPrecompile(payable(ISTAKING_ADDRESS))
                .getStake(vault.hotkey(), EXECUTOR_COLDKEY, vault.i_netuid()),
            MIN_WTAO_OUT / 1e9
        );
        assertEq(
            taoSettler.fillRecords(_orderId()), SettlerCommonLib.fillRecordHash(address(exec), uint32(block.timestamp))
        );
    }

    function test_buildWstAlphaCalls_revertsWithoutSolverRole() public {
        SolverExecutor.Call[] memory calls = builder.buildWstAlphaCalls(_alphaParams());
        bytes32 solverRole = taoSettler.SOLVER_ROLE();
        vm.expectRevert(
            abi.encodeWithSelector(
                SolverExecutor.SolverExecutor__CallFailed.selector,
                8,
                abi.encodeWithSelector(
                    IAccessControl.AccessControlUnauthorizedAccount.selector, address(exec), solverRole
                )
            )
        );
        vm.prank(solver);
        exec.execute(calls);
    }

    function _grantSolver() internal {
        bytes32 solverRole = taoSettler.SOLVER_ROLE();
        vm.prank(admin);
        taoSettler.grantRole(solverRole, address(exec));
    }

    function _taoParams() internal view returns (WstFillCallBuilder.WstTaoFillParams memory) {
        IFullSettler.OrderData memory order = _order();
        return WstFillCallBuilder.WstTaoFillParams({
            executor: address(exec),
            owner: solver,
            usdc: address(usdc),
            usdcAmount: USDC_AMOUNT,
            swapRouter: address(router),
            wtao: address(wtao),
            poolFee: 100,
            minWtaoOut: MIN_WTAO_OUT,
            wstTao: address(vault),
            minUnitsOut: MIN_UNITS_OUT,
            settler: address(taoSettler),
            orderId: order.orderIdentifier(),
            originData: abi.encode(order),
            outputAmount: OUTPUT_AMOUNT
        });
    }

    function _alphaParams() internal view returns (WstFillCallBuilder.WstAlphaFillParams memory) {
        IFullSettler.OrderData memory order = _order();
        return WstFillCallBuilder.WstAlphaFillParams({
            executor: address(exec),
            owner: solver,
            usdc: address(usdc),
            usdcAmount: USDC_AMOUNT,
            swapRouter: address(router),
            wtao: address(wtao),
            poolFee: 100,
            minWtaoOut: MIN_WTAO_OUT,
            wstAlpha: address(vault),
            alphaAmount: ALPHA_AMOUNT,
            minUnitsOut: MIN_UNITS_OUT,
            settler: address(taoSettler),
            orderId: order.orderIdentifier(),
            originData: abi.encode(order),
            outputAmount: OUTPUT_AMOUNT
        });
    }

    function _order() internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: solver,
            fillDeadline: uint32(block.timestamp + 1 days),
            inputToken: address(usdc),
            inputAmount: USDC_AMOUNT,
            outputToken: address(vault),
            outputAmount: OUTPUT_AMOUNT,
            originChainId: 1,
            destinationChainId: block.chainid,
            recipient: recipient.toBytes32(),
            destinationSettler: address(taoSettler).toBytes32(),
            subtensorData: "",
            refundTo: address(0),
            nonce: 1
        });
    }

    function _orderId() internal view returns (bytes32) {
        return _order().orderIdentifier();
    }
}
