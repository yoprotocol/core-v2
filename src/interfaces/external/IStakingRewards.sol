// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Minimal interface for Sky's Synthetix-style `StakingRewards` farms (USDS → SPK / GROVE / SKY).
/// @dev    Checked against the verified source of the three Sky farms (`src/synthetix/StakingRewards.sol`,
///         solc 0.8.16, not a proxy):
///           - Positions and rewards are keyed by `msg.sender`; there is no `onBehalf` variant, so every
///             staker needs its own address (see `YoStakingRewardsStaker`). Payouts always go to
///             `msg.sender`.
///           - `stakingToken` and `rewardsToken` are immutable and never equal.
///           - Only `stake` can be paused. `withdraw` and `getReward` are always open.
///           - `getReward` reverts if the farm holds too few reward tokens; `withdraw` does not depend
///             on the reward balance.
///           - `withdraw` does depend on the reward rate: every mutative function first computes
///             `rewardPerToken()` in checked arithmetic. A reward rate large enough to overflow it makes
///             `withdraw` revert for good. Only the farm's `rewardsDistribution` can set the rate, and
///             only with that many reward tokens in the farm. Trust in a farm is thus trust in its
///             owner, its `rewardsDistribution`, and the issuer of its reward token.
interface IStakingRewards {
    function stakingToken() external view returns (IERC20);
    function rewardsToken() external view returns (IERC20);
    function balanceOf(address account) external view returns (uint256);

    function stake(uint256 amount, uint16 referral) external;
    function withdraw(uint256 amount) external;
    function getReward() external;
}
