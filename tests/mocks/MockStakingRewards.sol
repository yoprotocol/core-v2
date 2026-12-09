// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import { IStakingRewards } from "src/interfaces/external/IStakingRewards.sol";

/// @notice Test stand-in for a Sky `StakingRewards` farm. Like the real farm, it keys positions and
///         rewards by `msg.sender` and pays only `msg.sender`. Rewards do not accrue over time: tests
///         set them per account with `setReward` and fund the farm with reward tokens themselves.
contract MockStakingRewards is IStakingRewards {
    using SafeERC20 for IERC20;

    IERC20 public immutable stakingToken;
    IERC20 public immutable rewardsToken;

    mapping(address account => uint256 staked) public balanceOf;
    mapping(address account => uint256 reward) public rewards;
    uint16 public lastReferral;
    bool public paused;

    constructor(IERC20 _stakingToken, IERC20 _rewardsToken) {
        stakingToken = _stakingToken;
        rewardsToken = _rewardsToken;
    }

    function setReward(address account, uint256 reward) external {
        rewards[account] = reward;
    }

    /// @dev Like the real farm, a pause stops `stake` only.
    function setPaused(bool _paused) external {
        paused = _paused;
    }

    function stake(uint256 amount, uint16 referral) external virtual {
        require(!paused, "This action cannot be performed while the contract is paused");
        require(amount > 0, "Cannot stake 0");
        balanceOf[msg.sender] += amount;
        lastReferral = referral;
        stakingToken.safeTransferFrom(msg.sender, address(this), amount);
    }

    function withdraw(uint256 amount) external virtual {
        require(amount > 0, "Cannot withdraw 0");
        balanceOf[msg.sender] -= amount;
        stakingToken.safeTransfer(msg.sender, amount);
    }

    function getReward() external {
        uint256 reward = rewards[msg.sender];
        if (reward > 0) {
            rewards[msg.sender] = 0;
            rewardsToken.safeTransfer(msg.sender, reward);
        }
    }
}
