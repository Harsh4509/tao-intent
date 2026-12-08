// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

import {TaoAlphaSwapV2} from "../../src/contracts/TaoAlphaSwapV2.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {MockRouter} from "./MockRouter.sol";
import {MockStakingPrecompile} from "./MockStakingPrecompile.sol";
import {MockWETH} from "./MockWETH.sol";
import {MockWstAlpha, MockWstAlphaRegistry, MockWstTao} from "./MockWst.sol";
import {NeuronEtch} from "./NeuronEtch.sol";

abstract contract BaseTaoAlphaSwapV2Test is Test {
    TaoAlphaSwapV2 public v2;
    MockWETH public mockWeth;
    ERC20Mock public tokenIn;
    ERC20Mock public tokenOut;
    MockRouter public mockRouter;
    MockWstTao public wstTao;
    MockWstAlpha public alphaVault;
    MockWstAlphaRegistry public registry;

    address public admin = makeAddr("admin");
    address public user = makeAddr("user");
    address public feeClaimer = makeAddr("feeClaimer");
    address public pauser = makeAddr("pauser");

    bytes32 constant HOTKEY = bytes32(uint256(0x1111));
    bytes32 constant CONTRACT_COLDKEY = bytes32(uint256(0x2222));
    bytes32 constant USER_COLDKEY = bytes32(uint256(0x3333));
    bytes32 constant EXPLICIT_COLDKEY = bytes32(uint256(0x4444));
    uint32 constant NETUID = 1;

    uint24 public constant POOL_FEE = 3000;
    uint16 public constant FEE_BPS = 100;
    uint256 public constant UNIT = 1e9;
    uint256 public constant UNITS = 1000;
    uint256 public constant AMOUNT = UNITS * UNIT;
    uint256 public constant FEE = (AMOUNT * FEE_BPS) / 10_000;
    uint256 public constant NET = AMOUNT - FEE;
    uint256 public constant ERC_GROSS = 10_000;
    uint256 public constant ERC_FEE = (ERC_GROSS * FEE_BPS) / 10_000;
    uint256 public constant ERC_NET = ERC_GROSS - ERC_FEE;
    uint256 public constant ALPHA = 1000;

    bytes32 constant FEE_CLAIMER_ROLE = keccak256("FEE_CLAIMER_ROLE");
    bytes32 constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    bytes32 constant DEFAULT_ADMIN_ROLE = 0x00;

    address constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    uint32 public deadline;

    function setUp() public virtual {
        mockWeth = new MockWETH();
        tokenIn = new ERC20Mock();
        tokenOut = new ERC20Mock();
        mockRouter = new MockRouter();
        wstTao = new MockWstTao();
        alphaVault = new MockWstAlpha();
        registry = new MockWstAlphaRegistry();

        MockStakingPrecompile staking = new MockStakingPrecompile();
        vm.etch(ISTAKING_ADDRESS, address(staking).code);
        vm.deal(ISTAKING_ADDRESS, 1000 ether);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setStakeCreditBps(10_000);
        NeuronEtch.etch();

        v2 = new TaoAlphaSwapV2(address(mockWeth), address(wstTao), address(registry), admin, HOTKEY);

        vm.startPrank(admin);
        v2.setRouter(address(mockRouter));
        v2.setFeeBps(FEE_BPS);
        v2.grantRole(PAUSER_ROLE, pauser);
        vm.stopPrank();

        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(v2)),
            abi.encode(CONTRACT_COLDKEY)
        );
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, user),
            abi.encode(USER_COLDKEY)
        );

        alphaVault.setHotkey(HOTKEY);
        alphaVault.setNetuid(NETUID);
        registry.setVault(NETUID, address(alphaVault));

        vm.deal(address(mockWeth), 1000 ether);
        vm.deal(address(wstTao), 1000 ether);
        vm.deal(address(alphaVault), 1000 ether);
        vm.deal(user, 1000 ether);
        mockWeth.mint(address(mockRouter), 1000 ether);
        mockWeth.mint(user, 1000 ether);
        tokenIn.mint(user, 1000 ether);
        tokenOut.mint(address(mockRouter), 1000 ether);

        vm.startPrank(user);
        tokenIn.approve(address(v2), type(uint256).max);
        tokenOut.approve(address(v2), type(uint256).max);
        mockWeth.approve(address(v2), type(uint256).max);
        wstTao.approve(address(v2), type(uint256).max);
        alphaVault.approve(address(v2), type(uint256).max);
        vm.stopPrank();

        deadline = uint32(block.timestamp + 1 days);
    }

    function _ix(
        TaoAlphaSwapV2.SwapKind kind
    ) internal view returns (TaoAlphaSwapV2.SwapInstructions memory s) {
        s.kind = kind;
        s.deadline = deadline;
        s.maxFeeBps = FEE_BPS;
        s.poolFee = POOL_FEE;
        s.amountIn = AMOUNT;
        s.netuid = NETUID;
    }

    function _swap(
        TaoAlphaSwapV2.SwapInstructions memory s
    ) internal returns (uint256) {
        vm.prank(user);
        return v2.swap(s);
    }

    function _swapValue(
        TaoAlphaSwapV2.SwapInstructions memory s,
        uint256 value
    ) internal returns (uint256) {
        vm.prank(user);
        return v2.swap{value: value}(s);
    }

    function _expectRevert(
        TaoAlphaSwapV2.SwapInstructions memory s,
        uint256 value,
        bytes4 sel
    ) internal {
        vm.expectRevert(sel);
        vm.prank(user);
        v2.swap{value: value}(s);
    }

    function _staking() internal pure returns (MockStakingPrecompile) {
        return MockStakingPrecompile(payable(ISTAKING_ADDRESS));
    }
}
