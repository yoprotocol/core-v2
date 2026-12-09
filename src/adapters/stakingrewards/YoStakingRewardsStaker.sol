// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import { IStakingRewards } from "../../interfaces/external/IStakingRewards.sol";

/// @title  YoStakingRewardsStaker
/// @notice Per-(vault, farm) staker shim. Deployed deterministically (CREATE2) by
///         {YoStakingRewardsAdapter} on a vault's first stake in a farm.
/// @dev    `StakingRewards` keys positions and rewards by `msg.sender`, so each vault needs its own
///         staker address to keep positions apart.
///
///         INVARIANTS:
///           - Only the deploying adapter can drive it.
///           - Holds staking tokens only transiently (transferred in, staked in the same transaction).
///           - `withdraw` and `claim` forward the payout to `receiver` in the same call; the shim never
///             custodies it beyond that call.
///           - `sweep` sends the shim's whole balance of a token to `receiver`, so tokens that reach the
///             shim outside these flows are not locked.
contract YoStakingRewardsStaker {
    using SafeERC20 for IERC20;

    /// @notice Referral code passed to the farm. Fixed: not attributed to anyone.
    uint16 internal constant NO_REFERRAL = 0;

    IStakingRewards public immutable farm;
    IERC20 public immutable stakingToken;
    address public immutable adapter;

    error CallerNotAdapter();

    constructor(IStakingRewards _farm) {
        farm = _farm;
        stakingToken = _farm.stakingToken();
        adapter = msg.sender;
    }

    modifier onlyAdapter() {
        if (msg.sender != adapter) {
            revert CallerNotAdapter();
        }
        _;
    }

    /// @notice Stake `amount` of staking tokens the adapter transferred in beforehand.
    function stake(uint256 amount) external onlyAdapter {
        stakingToken.forceApprove(address(farm), amount);
        farm.stake(amount, NO_REFERRAL);
        stakingToken.forceApprove(address(farm), 0);
    }

    /// @notice Withdraw `amount` from the farm and forward it to `receiver`.
    function withdraw(uint256 amount, address receiver) external onlyAdapter {
        farm.withdraw(amount);
        stakingToken.safeTransfer(receiver, amount);
    }

    /// @notice Claim rewards and forward the whole reward-token balance to `receiver`.
    /// @return rewardsToken The farm's reward token.
    /// @return rewards Amount forwarded.
    function claim(address receiver) external onlyAdapter returns (IERC20 rewardsToken, uint256 rewards) {
        rewardsToken = farm.rewardsToken();
        farm.getReward();
        rewards = _sweep(rewardsToken, receiver);
    }

    /// @notice Forward the shim's whole balance of `token` to `receiver`.
    function sweep(IERC20 token, address receiver) external onlyAdapter returns (uint256 amount) {
        amount = _sweep(token, receiver);
    }

    function _sweep(IERC20 token, address receiver) private returns (uint256 amount) {
        amount = token.balanceOf(address(this));
        if (amount != 0) {
            token.safeTransfer(receiver, amount);
        }
    }
}
