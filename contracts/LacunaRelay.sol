// SPDX-License-Identifier: MIT
pragma solidity 0.8.19;

import {ReentrancyGuard} from "@openzeppelin/contracts/security/ReentrancyGuard.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {LacunaPool} from "./LacunaPool.sol";

/// @notice One-shot caller. Approvals and unnamed balances die with this contract.
contract LacunaExecutor is IERC721Receiver {
    using SafeERC20 for IERC20;

    address public immutable relay;

    error BadCall();

    constructor(address relay_) {
        relay = relay_;
    }

    receive() external payable {}

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }

    function run(LacunaPool.Call[] calldata calls) external {
        if (msg.sender != relay) revert BadCall();
        for (uint256 i = 0; i < calls.length; i++) {
            address target = calls[i].target;
            if (target == relay || target == address(this) || target == address(0)) revert BadCall();
            (bool ok, ) = target.call{value: calls[i].value}(calls[i].data);
            if (!ok) revert BadCall();
        }
    }

    function pullFungible(address token) external {
        if (msg.sender != relay) revert BadCall();
        if (token == address(0)) {
            uint256 ethAmount = address(this).balance;
            if (ethAmount == 0) return;
            (bool ok, ) = relay.call{value: ethAmount}("");
            if (!ok) revert BadCall();
            return;
        }
        uint256 amount = IERC20(token).balanceOf(address(this));
        if (amount > 0) IERC20(token).safeTransfer(relay, amount);
    }

    function pullNFT(address collection, uint256 id) external {
        if (msg.sender != relay) revert BadCall();
        if (IERC721(collection).ownerOf(id) != address(this)) return;
        IERC721(collection).safeTransferFrom(address(this), relay, id);
    }
}

/// @notice Submits a Lacuna proof whose public output is this contract, runs the
///         call list from a fresh executor, then shields the tokens named in the proof.
///         Each shielded amount is only what that executor gained, and the return pays no shield fee.
///         ETH and the unshielded tokens must be fully spent or shielded. Anything left reverts.
///         An unnamed token stays on the executor. A later transaction cannot take it.
///         No wallet should approve this relay.
contract LacunaRelay is ReentrancyGuard, IERC721Receiver {
    using SafeERC20 for IERC20;

    uint256 public constant MAX_CALLS = 16;
    uint256 public constant MAX_SHIELDS = 8;

    LacunaPool public immutable pool;

    error BadCall();

    constructor(address pool_) {
        pool = LacunaPool(pool_);
    }

    receive() external payable {}

    function onERC721Received(address, address, uint256, bytes calldata) external pure returns (bytes4) {
        return IERC721Receiver.onERC721Received.selector;
    }

    /// @notice Address of the executor `transactAndCall` will deploy for this nullifier.
    ///         Call data must treat this address as the caller. The salt is the first spent nullifier.
    function executorAddress(bytes32 salt) public view returns (address) {
        return address(
            uint160(
                uint256(
                    keccak256(
                        abi.encodePacked(
                            bytes1(0xff),
                            address(this),
                            salt,
                            keccak256(abi.encodePacked(type(LacunaExecutor).creationCode, abi.encode(address(this))))
                        )
                    )
                )
            )
        );
    }

    function transactAndCall(
        uint256[2] calldata pA,
        uint256[2][2] calldata pB,
        uint256[2] calldata pC,
        uint256[17] calldata pubSignals,
        bytes calldata ciphertext0,
        bytes calldata ciphertext1,
        LacunaPool.NftLeg calldata nft0,
        LacunaPool.NftLeg calldata nft1,
        LacunaPool.Call[] calldata calls,
        LacunaPool.ShieldPlan[] calldata shields
    ) external nonReentrant {
        if (calls.length == 0 || calls.length > MAX_CALLS || shields.length > MAX_SHIELDS) revert BadCall();
        if (pubSignals[7] != uint256(uint160(address(this)))) revert BadCall();
        if (pubSignals[15] != pool.callCommitment(calls, shields)) revert BadCall();

        uint256 ethFloor = address(this).balance;
        uint256 before0 = _beforeFungible(pubSignals[5], pubSignals[8], nft0);
        uint256 before1 = _beforeFungible(pubSignals[6], pubSignals[9], nft1);
        for (uint256 i = 0; i < shields.length; i++) {
            if (shields[i].ownerHash == 0) revert BadCall();
            for (uint256 j = 0; j < i; j++) {
                if (
                    shields[j].token == shields[i].token &&
                    shields[j].nft == shields[i].nft &&
                    shields[j].tokenId == shields[i].tokenId
                ) revert BadCall();
            }
        }

        pool.transact(pA, pB, pC, pubSignals, ciphertext0, ciphertext1, nft0, nft1);
        _checkArrived(pubSignals[5], pubSignals[8], before0, nft0);
        if (pubSignals[10] == 1) _checkArrived(pubSignals[6], pubSignals[9], before1, nft1);

        bytes32 salt = bytes32(pubSignals[1] != 0 ? pubSignals[1] : pubSignals[2]);
        LacunaExecutor executor = new LacunaExecutor{salt: salt}(address(this));
        if (address(executor) != executorAddress(salt)) revert BadCall();

        uint256 ethIn = address(this).balance - ethFloor;
        if (ethIn > 0) {
            (bool sent, ) = address(executor).call{value: ethIn}("");
            if (!sent) revert BadCall();
        }
        _forward(pubSignals[5], pubSignals[8], nft0, executor);
        if (pubSignals[10] == 1) _forward(pubSignals[6], pubSignals[9], nft1, executor);

        for (uint256 i = 0; i < calls.length; i++) {
            address target = calls[i].target;
            if (
                target == address(pool) ||
                target == address(this) ||
                target == address(executor) ||
                target == address(0)
            ) revert BadCall();
        }
        executor.run(calls);

        for (uint256 i = 0; i < shields.length; i++) {
            if (shields[i].nft) {
                executor.pullNFT(shields[i].token, shields[i].tokenId);
                if (!_owns(shields[i].token, shields[i].tokenId)) {
                    if (shields[i].minAmount > 0) revert BadCall();
                    continue;
                }
                IERC721(shields[i].token).approve(address(pool), shields[i].tokenId);
                pool.shieldERC721(
                    shields[i].token,
                    shields[i].tokenId,
                    shields[i].ownerHash,
                    shields[i].ciphertext
                );
            } else {
                executor.pullFungible(shields[i].token);
                uint256 gained = _balance(shields[i].token) - _base(shields[i].token, ethFloor, before0, before1, pubSignals, nft0, nft1);
                if (gained < shields[i].minAmount) revert BadCall();
                if (gained == 0) continue;
                _shield(shields[i], gained);
            }
        }

        if (address(this).balance != ethFloor) revert BadCall();
        _assertSwept(pubSignals[5], pubSignals[8], before0, nft0);
        if (pubSignals[10] == 1) _assertSwept(pubSignals[6], pubSignals[9], before1, nft1);
    }

    function _base(
        address token,
        uint256 ethFloor,
        uint256 before0,
        uint256 before1,
        uint256[17] calldata pubSignals,
        LacunaPool.NftLeg calldata nft0,
        LacunaPool.NftLeg calldata nft1
    ) internal pure returns (uint256) {
        if (token == address(0)) return ethFloor;
        if (pubSignals[5] > 0 && nft0.collection == address(0) && address(uint160(pubSignals[8])) == token) return before0;
        if (pubSignals[10] == 1 && pubSignals[6] > 0 && nft1.collection == address(0) && address(uint160(pubSignals[9])) == token) {
            return before1;
        }
        return 0;
    }

    /// @dev A private bucket publishes token id 0 and amount 0. That is not an ETH exit.
    function _privateBucket(uint256 amount, LacunaPool.NftLeg calldata nft) internal pure returns (bool) {
        return amount == 0 && nft.collection == address(0);
    }

    function _beforeFungible(uint256 amount, uint256 token, LacunaPool.NftLeg calldata nft) internal view returns (uint256) {
        if (_privateBucket(amount, nft) || nft.collection != address(0) || token > type(uint160).max) return 0;
        return token == 0 ? address(this).balance : IERC20(address(uint160(token))).balanceOf(address(this));
    }

    function _checkArrived(
        uint256 expected,
        uint256 token,
        uint256 beforeBalance,
        LacunaPool.NftLeg calldata nft
    ) internal view {
        if (_privateBucket(expected, nft)) return;
        if (nft.collection != address(0)) {
            if (expected == 1 && !_owns(nft.collection, nft.id)) revert BadCall();
            return;
        }
        uint256 afterBalance = token == 0 ? address(this).balance : IERC20(address(uint160(token))).balanceOf(address(this));
        if (afterBalance - beforeBalance != expected) revert BadCall();
    }

    function _forward(uint256 amount, uint256 token, LacunaPool.NftLeg calldata nft, LacunaExecutor executor) internal {
        if (_privateBucket(amount, nft) || amount == 0) return;
        if (nft.collection != address(0)) {
            IERC721(nft.collection).safeTransferFrom(address(this), address(executor), nft.id);
            return;
        }
        if (token == 0) return;
        IERC20(address(uint160(token))).safeTransfer(address(executor), amount);
    }

    function _assertSwept(uint256 amount, uint256 token, uint256 beforeBalance, LacunaPool.NftLeg calldata nft) internal view {
        if (_privateBucket(amount, nft)) return;
        if (nft.collection != address(0)) {
            if (_owns(nft.collection, nft.id)) revert BadCall();
            return;
        }
        if (token == 0) return;
        if (IERC20(address(uint160(token))).balanceOf(address(this)) != beforeBalance) revert BadCall();
    }

    function _shield(LacunaPool.ShieldPlan calldata plan, uint256 amount) internal {
        if (plan.token == address(0)) {
            pool.reshieldETH{value: amount}(plan.ownerHash, plan.ciphertext);
            return;
        }
        IERC20(plan.token).safeApprove(address(pool), 0);
        IERC20(plan.token).safeApprove(address(pool), amount);
        pool.reshieldERC20(plan.token, amount, plan.ownerHash, plan.ciphertext);
        IERC20(plan.token).safeApprove(address(pool), 0);
    }

    function _owns(address collection, uint256 id) internal view returns (bool) {
        (bool ok, bytes memory data) = collection.staticcall(abi.encodeWithSignature("ownerOf(uint256)", id));
        if (!ok || data.length < 32) return false;
        return abi.decode(data, (address)) == address(this);
    }

    function _balance(address token) internal view returns (uint256) {
        if (token == address(0)) return address(this).balance;
        return IERC20(token).balanceOf(address(this));
    }
}
