// SPDX-License-Identifier: MIT
pragma solidity ^0.8.16;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {FullSettler} from "../src/contracts/FullSettler.sol";
import {
    IOriginSettler,
    GaslessCrossChainOrder,
    OnchainCrossChainOrder,
    ResolvedCrossChainOrder,
    Output,
    FillInstruction
} from "../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../src/interfaces/IFullSettler.sol";
import {AddressToBytes32} from "../src/libraries/AddressConversion.sol";
import {SettlerCommonLib} from "../src/libraries/SettlerCommonLib.sol";
import {MockBridgeSettler} from "../test/mocks/MockBridgeSettler.sol";
import {MockRouter} from "../test/utils/MockRouter.sol";
import {MockWETH} from "../test/utils/MockWETH.sol";
import {OriginSettlerV2} from "../test/utils/OriginSettlerV2.sol";
import {ReentrantERC20} from "../test/utils/ReentrantERC20.sol";
import {TestableOriginSettler} from "../test/utils/TestableOriginSettler.sol";

abstract contract OriginSettlerBase is Test {
    using AddressToBytes32 for address;
    using AddressToBytes32 for bytes32;
    using SettlerCommonLib for IFullSettler.OrderData;

    MockBridgeSettler public originSettler;
    ERC20Mock public inputToken;
    ERC20Mock public swapInputToken;
    MockRouter public mockRouter;
    address public settlementChainUsdc = makeAddr("settlementChainUsdc");
    address public weth;
    uint256 public ORIGIN_CHAIN_ID;
    uint256 public constant DESTINATION_CHAIN_ID = 2;
    uint256 public constant SETTLEMENT_CHAIN_ID = 5;
    uint256 public constant SUBTENSOR_CHAIN_ID = 945;
    bytes32 public constant DESTINATION_SETTLER = 0x1234567890123456789012345678901234567890123456789012345678901234;

    address public user = makeAddr("user");
    address public admin = makeAddr("admin");
    address public recipient = makeAddr("recipient");
    address public rootSettler = makeAddr("rootSettler");

    uint256 public constant INPUT_AMOUNT = 1000;
    uint256 public constant SWAP_INPUT_AMOUNT = 500;
    uint256 public constant OUTPUT_AMOUNT = 2000;
    address constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    uint16 public constant PROTOCOL_FEE_BPS = 30; // 0.3%

    function setUp() public virtual {
        ORIGIN_CHAIN_ID = block.chainid;

        weth = address(new MockWETH());

        inputToken = new ERC20Mock();
        swapInputToken = new ERC20Mock();

        // Mock router
        mockRouter = new MockRouter();
        mockRouter.setAmountOutToReturn(INPUT_AMOUNT);
        inputToken.mint(address(mockRouter), INPUT_AMOUNT * 10);

        originSettler = new MockBridgeSettler(
            address(inputToken),
            SETTLEMENT_CHAIN_ID,
            address(settlementChainUsdc),
            weth,
            admin,
            rootSettler,
            SUBTENSOR_CHAIN_ID
        );

        // Set configuration as admin
        vm.startPrank(admin);
        originSettler.setDestinationSettler(DESTINATION_CHAIN_ID, DESTINATION_SETTLER);
        originSettler.setRouter(address(mockRouter));
        vm.stopPrank();

        // Mint tokens to user
        inputToken.mint(user, INPUT_AMOUNT * 10);
        swapInputToken.mint(user, SWAP_INPUT_AMOUNT * 10);
    }

    // ============================================================================
    // -------------------------- Helper Functions ------------------------------
    // ============================================================================

    function _createDefaultInputOrderData() internal view returns (IFullSettler.InputOrderData memory) {
        return IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            inputAmountToSwapFrom: 0,
            poolFee: 0,
            swapDeadline: 0,
            inputToken: address(inputToken),
            inputAmount: INPUT_AMOUNT,
            outputToken: address(settlementChainUsdc),
            outputAmount: OUTPUT_AMOUNT,
            destinationChainId: DESTINATION_CHAIN_ID,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user
        });
    }

    function _createOrderDataFromInput(
        IFullSettler.InputOrderData memory inputOrderData,
        bytes32 destinationSettler,
        uint32 fillDeadline
    ) internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: inputOrderData.user,
            fillDeadline: fillDeadline,
            inputToken: inputOrderData.inputToken,
            inputAmount: inputOrderData.inputAmount,
            outputToken: inputOrderData.outputToken,
            outputAmount: inputOrderData.outputAmount,
            originChainId: block.chainid,
            destinationChainId: inputOrderData.destinationChainId,
            recipient: inputOrderData.recipient,
            destinationSettler: destinationSettler,
            subtensorData: inputOrderData.subtensorData,
            refundTo: inputOrderData.refundTo,
            nonce: 0
        });
    }

    function _createOnchainOrder(
        IFullSettler.InputOrderData memory inputOrderData,
        uint32 fillDeadline
    ) internal view returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: originSettler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });
    }

    function _createValidOrder(
        uint32 fillDeadline
    ) internal view returns (OnchainCrossChainOrder memory) {
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        return _createOnchainOrder(inputOrderData, fillDeadline);
    }

    function _createSwapInputOrderData() internal view returns (IFullSettler.InputOrderData memory) {
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputTokenToSwapFrom = address(swapInputToken);
        inputOrderData.inputAmountToSwapFrom = SWAP_INPUT_AMOUNT;
        inputOrderData.swapDeadline = uint32(block.timestamp + 60);
        inputOrderData.inputToken = address(inputToken);
        inputOrderData.inputAmount = INPUT_AMOUNT;
        return inputOrderData;
    }

    function _openOrderWithSwap(
        OnchainCrossChainOrder memory order,
        uint256 amount
    ) internal {
        vm.startPrank(user);
        swapInputToken.approve(address(originSettler), amount);
        originSettler.open(order);
        vm.stopPrank();
    }

    function _openOrderWithDirectTransfer(
        OnchainCrossChainOrder memory order,
        uint256 amount
    ) internal {
        vm.startPrank(user);
        inputToken.approve(address(originSettler), amount);
        originSettler.open(order);
        vm.stopPrank();
    }

    function _calculateOrderIdAfterFee(
        IFullSettler.InputOrderData memory inputOrderData,
        uint32 fillDeadline,
        uint256 amountAfterFee
    ) internal view returns (bytes32) {
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        orderData.inputAmount = amountAfterFee;
        return orderData.orderIdentifier();
    }
}
