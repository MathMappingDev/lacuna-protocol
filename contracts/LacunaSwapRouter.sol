// SPDX-License-Identifier: MIT
pragma solidity 0.8.19;

import {ReentrancyGuard} from "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

/// @notice Takes one fee, then forwards the rest to whichever router the off-chain
///         quoter picked. The owner can change the fee and the fee address at any time.
///         The fee is capped at 1%. This contract does not keep user funds after the swap.
contract LacunaSwapRouter is ReentrancyGuard {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_FEE_BPS = 100;
    uint256 public constant BPS_DENOMINATOR = 10000;
    address public constant ETH = address(0);

    address public owner;
    address public feeRecipient;
    uint256 public feeBps;

    event FeeRecipientUpdated(address indexed previous, address indexed next);
    event FeeUpdated(uint256 previousBps, uint256 nextBps);
    event Swapped(
        address indexed payer,
        address indexed tokenIn,
        address indexed tokenOut,
        uint256 amountIn,
        uint256 fee,
        uint256 bought
    );

    error NotOwner();
    error BadValue();
    error BadFee();
    error BadCall();
    error Slippage();

    constructor(address feeRecipient_, uint256 feeBps_) {
        if (feeRecipient_ == address(0) || feeBps_ > MAX_FEE_BPS) revert BadFee();
        owner = msg.sender;
        feeRecipient = feeRecipient_;
        feeBps = feeBps_;
    }

    receive() external payable {}

    /// @notice Where the fee is sent. Takes effect on the next swap.
    function setFeeRecipient(address next) external {
        if (msg.sender != owner) revert NotOwner();
        if (next == address(0) || next == address(this)) revert BadValue();
        emit FeeRecipientUpdated(feeRecipient, next);
        feeRecipient = next;
    }

    /// @notice One fee, in basis points. 20 is 0.20%. The maximum is 100 (1%).
    function setFeeBps(uint256 next) external {
        if (msg.sender != owner) revert NotOwner();
        if (next > MAX_FEE_BPS) revert BadFee();
        emit FeeUpdated(feeBps, next);
        feeBps = next;
    }

    struct Hop {
        address tokenIn;
        uint256 amountIn;
        address tokenOut;
        uint256 minOut;
        address allowanceTarget;
        address router;
    }

    /// @notice ETH is address(0). For an ETH input, `msg.value` must equal `amountIn`.
    ///         `allowanceTarget` is who the router pulls tokens from. `data` is the quoter calldata.
    function swap(Hop calldata hop, bytes calldata data) external payable nonReentrant returns (uint256 bought) {
        if (hop.amountIn == 0 || hop.minOut == 0 || hop.tokenIn == hop.tokenOut) revert BadValue();
        if (hop.router == address(0) || hop.router == address(this) || data.length == 0) revert BadCall();
        if (hop.tokenIn != ETH && hop.allowanceTarget == address(0)) revert BadCall();

        uint256 received = _pull(hop.tokenIn, hop.amountIn);
        uint256 fee = (received * feeBps) / BPS_DENOMINATOR;
        uint256 net = received - fee;
        if (net == 0) revert BadValue();
        if (fee > 0) _pay(hop.tokenIn, feeRecipient, fee);
        bought = _forward(hop, net, data);
        if (bought < hop.minOut) revert Slippage();
        _pay(hop.tokenOut, msg.sender, bought);
        emit Swapped(msg.sender, hop.tokenIn, hop.tokenOut, received, fee, bought);
    }

    function _forward(Hop calldata hop, uint256 net, bytes calldata data) internal returns (uint256 bought) {
        uint256 valueSent = hop.tokenIn == ETH ? net : 0;
        if (hop.tokenIn != ETH) {
            IERC20(hop.tokenIn).safeApprove(hop.allowanceTarget, 0);
            IERC20(hop.tokenIn).safeApprove(hop.allowanceTarget, net);
        }
        uint256 beforeOut = _balance(hop.tokenOut);
        (bool ok, ) = hop.router.call{value: valueSent}(data);
        if (!ok) revert BadCall();
        if (hop.tokenIn != ETH) IERC20(hop.tokenIn).safeApprove(hop.allowanceTarget, 0);
        bought = _balance(hop.tokenOut) - beforeOut;
        if (hop.tokenOut == ETH) bought += valueSent;
    }

    function _pull(address token, uint256 amount) internal returns (uint256 received) {
        if (token == ETH) {
            if (msg.value != amount) revert BadValue();
            return amount;
        }
        if (msg.value != 0) revert BadValue();
        uint256 beforeBalance = IERC20(token).balanceOf(address(this));
        IERC20(token).safeTransferFrom(msg.sender, address(this), amount);
        received = IERC20(token).balanceOf(address(this)) - beforeBalance;
        if (received != amount) revert BadValue();
    }

    function _pay(address token, address to, uint256 amount) internal {
        if (token == ETH) {
            (bool ok, ) = to.call{value: amount}("");
            if (!ok) revert BadCall();
            return;
        }
        IERC20(token).safeTransfer(to, amount);
    }

    function _balance(address token) internal view returns (uint256) {
        return token == ETH ? address(this).balance : IERC20(token).balanceOf(address(this));
    }
}
