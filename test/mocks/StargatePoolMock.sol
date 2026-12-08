// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {
    SendParam,
    MessagingFee,
    MessagingReceipt,
    OFTReceipt,
    OFTLimit,
    OFTFeeDetail
} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oft/interfaces/IOFT.sol";
import {IStargate, StargateType, Ticket} from "@stargate-v2/interfaces/IStargate.sol";

/// @notice Stargate pool mock that wraps an underlying token for testing LayerZero settler.
///         Records send calls and handles fee payments. Transfers underlying tokens on send().
contract StargatePoolMock is IStargate {
    using SafeERC20 for IERC20;

    address public immutable i_underlyingToken;
    bool public approvalRequiredFlag;
    uint256 public nativeFeeAmount;
    uint256 public lzTokenFeeAmount;
    uint256 public amountLDToUseOverride;

    // Track send() calls
    SendParam public lastSendParam;
    MessagingFee public lastSendFee;
    address public lastRefundAddress;
    uint256 public sendCallCount;
    uint256 public totalNativeFeesReceived;

    /// @notice Helper function to get lastSendParam as a memory struct
    function getLastSendParam() external view returns (SendParam memory) {
        return lastSendParam;
    }

    // Track quoteSend() calls
    SendParam public lastQuoteSendParam;
    bool public lastPayInLzToken;
    uint256 public quoteSendCallCount;

    constructor(
        address _underlyingToken,
        bool _approvalRequired
    ) {
        require(_underlyingToken != address(0), "StargatePoolMock: invalid underlying token");
        i_underlyingToken = _underlyingToken;
        approvalRequiredFlag = _approvalRequired;
        nativeFeeAmount = 0.01 ether; // Default fee
        lzTokenFeeAmount = 0;
    }

    /// @notice Set whether approval is required
    function setApprovalRequired(
        bool _required
    ) external {
        approvalRequiredFlag = _required;
    }

    /// @notice Set the native fee amount returned by quoteSend
    function setNativeFee(
        uint256 _fee
    ) external {
        nativeFeeAmount = _fee;
    }

    /// @notice Set the LZ token fee amount returned by quoteSend
    function setLzTokenFee(
        uint256 _fee
    ) external {
        lzTokenFeeAmount = _fee;
    }

    /// @notice Set a custom amount of tokens to use in send() instead of amountLD.
    /// @dev When set to a non-zero value, the mock will transfer only this amount
    ///      from the sender in send(), leaving a residual allowance on the caller.
    function setAmountLDToUse(
        uint256 _amount
    ) external {
        amountLDToUseOverride = _amount;
    }

    function token() external view override returns (address) {
        return i_underlyingToken;
    }

    function approvalRequired() external view override returns (bool) {
        return approvalRequiredFlag;
    }

    function oftVersion() external pure override returns (bytes4 interfaceId, uint64 version) {
        return (0x02e49c2c, 1);
    }

    function sharedDecimals() external pure override returns (uint8) {
        return 6;
    }

    function quoteOFT(
        SendParam calldata _sendParam
    ) external pure override returns (OFTLimit memory, OFTFeeDetail[] memory oftFeeDetails, OFTReceipt memory) {
        oftFeeDetails = new OFTFeeDetail[](0);
        return (
            OFTLimit({minAmountLD: 0, maxAmountLD: type(uint256).max}),
            oftFeeDetails,
            OFTReceipt({amountSentLD: _sendParam.amountLD, amountReceivedLD: _sendParam.amountLD})
        );
    }

    function quoteSend(
        SendParam calldata,
        bool
    ) external view override returns (MessagingFee memory) {
        return MessagingFee({nativeFee: nativeFeeAmount, lzTokenFee: lzTokenFeeAmount});
    }

    bool public shouldRevertOnSend;

    /// @notice Set whether send() should revert (for testing failure scenarios)
    function setShouldRevertOnSend(
        bool _shouldRevert
    ) external {
        shouldRevertOnSend = _shouldRevert;
    }

    function send(
        SendParam calldata _sendParam,
        MessagingFee calldata _fee,
        address _refundAddress
    ) external payable override returns (MessagingReceipt memory msgReceipt, OFTReceipt memory oftReceipt) {
        return _doSend(_sendParam, _fee, _refundAddress);
    }

    function _doSend(
        SendParam calldata _sendParam,
        MessagingFee calldata _fee,
        address _refundAddress
    ) internal returns (MessagingReceipt memory msgReceipt, OFTReceipt memory oftReceipt) {
        if (shouldRevertOnSend) {
            revert("StargatePoolMock: send() reverted");
        }

        uint256 amountToUse = amountLDToUseOverride == 0 ? _sendParam.amountLD : amountLDToUseOverride;

        // Record call parameters
        lastSendParam = _sendParam;
        lastSendFee = _fee;
        lastRefundAddress = _refundAddress;
        sendCallCount++;
        totalNativeFeesReceived += msg.value;

        // Transfer underlying tokens from sender to this contract (simulating lock/burn)
        IERC20(i_underlyingToken).safeTransferFrom(msg.sender, address(this), amountToUse);

        msgReceipt = MessagingReceipt({
            guid: keccak256(abi.encodePacked(block.timestamp, msg.sender, sendCallCount)),
            nonce: uint64(sendCallCount),
            fee: _fee
        });

        oftReceipt = OFTReceipt({amountSentLD: amountToUse, amountReceivedLD: amountToUse});
    }

    function sendToken(
        SendParam calldata _sendParam,
        MessagingFee calldata _fee,
        address _refundAddress
    ) external payable override returns (MessagingReceipt memory, OFTReceipt memory, Ticket memory) {
        (MessagingReceipt memory msgReceipt, OFTReceipt memory oftReceipt) = _doSend(_sendParam, _fee, _refundAddress);
        return (msgReceipt, oftReceipt, Ticket({ticketId: 0, passengerBytes: ""}));
    }

    function stargateType() external pure override returns (StargateType) {
        return StargateType.Pool;
    }
}
