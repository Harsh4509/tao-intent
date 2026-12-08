// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

import {TaoAlphaSwap} from "../../src/contracts/TaoAlphaSwap.sol";
import {SubtensorStakingLib} from "../../src/libraries/SubtensorStakingLib.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {MockRouter} from "./MockRouter.sol";
import {MockStakingPrecompile} from "./MockStakingPrecompile.sol";
import {MockWETH} from "./MockWETH.sol";
import {
    ISubtensorBalanceTransfer,
    ISUBTENSOR_BALANCE_TRANSFER_ADDRESS
} from "../../src/interfaces/external/ISubtensorBalanceTransfer.sol";

abstract contract BaseTaoAlphaSwapTest is Test {
    // ============================================================================
    //                              State
    // ============================================================================

    TaoAlphaSwap public alphaSwap;
    MockWETH public mockWeth;
    ERC20Mock public tokenOut;
    ERC20Mock public tokenIn;
    MockRouter public mockRouter;
    MockStakingPrecompile public mockStakingPrecompile;

    address public admin = makeAddr("admin");
    address public user = makeAddr("user");
    address public feeClaimer = makeAddr("feeClaimer");
    /// @dev Holds `PAUSER_ROLE` only; never `DEFAULT_ADMIN_ROLE`.
    address public pauser = makeAddr("pauser");

    bytes32 constant HOTKEY = bytes32(uint256(0x1111));
    bytes32 constant CONTRACT_COLDKEY = bytes32(uint256(0x2222));
    bytes32 constant USER_COLDKEY = bytes32(uint256(0x3333));
    bytes32 constant EXPLICIT_COLDKEY = bytes32(uint256(0x4444));
    uint32 constant NETUID = 1;

    uint256 public constant ALPHA_AMOUNT = 1800;
    uint256 public constant QUOTED_TAO_WEI = 2000;
    uint256 public constant TOKEN_OUT_AMOUNT = 1000;
    uint256 public constant SWAP_AMOUNT_IN = 1500;
    /// @dev Native wei for stake; must be ≥1e9 so `receivedNativeAmount / 1e9` (RAO) is non-zero.
    uint256 public constant STAKE_NATIVE_WEI = 2 * 1e9 + 777;
    uint256 public constant STAKE_RAO_EXPECTED = STAKE_NATIVE_WEI / 1e9;

    bytes32 constant FEE_CLAIMER_ROLE = keccak256("FEE_CLAIMER_ROLE");
    bytes32 constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    bytes32 constant DEFAULT_ADMIN_ROLE = 0x00;

    uint24 public constant POOL_FEE = 3000;
    uint16 public constant MAX_FEE_BPS = type(uint16).max;
    uint16 public constant FEE_BPS = 100;
    uint16 public constant PROXY_FEE_BPS = 50;
    uint32 public deadline;

    address constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;
    address constant BALANCE_TRANSFER_PRECOMPILE = ISUBTENSOR_BALANCE_TRANSFER_ADDRESS;

    // ============================================================================
    //                              Setup
    // ============================================================================

    function setUp() public virtual {
        mockWeth = new MockWETH();
        tokenOut = new ERC20Mock();
        tokenIn = new ERC20Mock();
        mockRouter = new MockRouter();
        mockStakingPrecompile = new MockStakingPrecompile();

        vm.etch(ISTAKING_ADDRESS, address(mockStakingPrecompile).code);
        vm.deal(ISTAKING_ADDRESS, 1000 ether);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setStakeCreditBps(10_000);

        alphaSwap = new TaoAlphaSwap(address(mockWeth), admin, HOTKEY);

        vm.startPrank(admin);
        alphaSwap.setRouter(address(mockRouter));
        alphaSwap.grantRole(PAUSER_ROLE, pauser);
        vm.stopPrank();

        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(alphaSwap)),
            abi.encode(CONTRACT_COLDKEY)
        );
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, user),
            abi.encode(USER_COLDKEY)
        );

        vm.deal(address(mockWeth), 10 ether);
        mockWeth.mint(address(mockRouter), STAKE_NATIVE_WEI * 10);
        tokenOut.mint(address(mockRouter), TOKEN_OUT_AMOUNT * 10);
        tokenIn.mint(user, SWAP_AMOUNT_IN * 10);
        mockWeth.mint(user, STAKE_NATIVE_WEI * 10);

        deadline = uint32(block.timestamp + 1 days);
    }

    // ============================================================================
    //                              Helpers
    // ============================================================================

    function _setFeeBps(
        uint16 bps
    ) internal {
        vm.prank(admin);
        alphaSwap.setFeeBps(bps);
    }

    function _setProxyFeeBps(
        uint16 bps
    ) internal {
        vm.prank(admin);
        alphaSwap.setProxyFeeBps(bps);
    }

    function _mockBalanceTransfer(
        bytes32 coldkey
    ) internal {
        vm.mockCall(
            BALANCE_TRANSFER_PRECOMPILE,
            abi.encodeWithSelector(ISubtensorBalanceTransfer.transfer.selector, coldkey),
            ""
        );
        vm.deal(address(alphaSwap), 1000 ether);
    }
}
