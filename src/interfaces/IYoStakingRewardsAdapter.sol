// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { IStakingRewards } from "./external/IStakingRewards.sol";

/// @notice Immutable adapter that stakes a vault's tokens in Sky `StakingRewards` farms, withdraws
///         them, and claims the farm rewards. Functions are intended to be invoked exclusively via
///         `YoVault.manage(...)` so that `msg.sender == vault`.
/// @dev    The farm keys positions by `msg.sender` and has no `onBehalf` entrypoint, so a shared
///         adapter would pool every vault into one position. Each (vault, farm) pair therefore
///         stakes through its own `YoStakingRewardsStaker` shim (CREATE2, deployed on first stake).
///         The position lives in the shim: `stakedOf` is what NAV accounting must read, not
///         `farm.balanceOf(vault)`.
///
///         REGISTRY: the per-vault farm allowlist is the shared `YoERC4626VaultRegistry`
///         (`setAllowed(vault, farm, true)`), as for the IPOR adapter. An entry passes the allowlist
///         check of every adapter on that registry, so the target's own functions keep the adapters
///         apart: a farm has no `asset()`, so `YoERC4626Adapter` reverts on it, and an ERC-4626 vault
///         has no `stakingToken()`, so `stake` reverts on it before a shim exists. An allowlisted farm
///         has custody of everything the vault stakes in it: allowlist only the official Sky farms
///         (see `Deploy_StakingRewardsAdapter`).
///
///         ALLOWLIST: only `stake` needs the farm to be allowlisted for the vault. The exits
///         (`withdraw`, `withdrawAll`, `claim`, `reclaim`) need only the vault's shim for that farm, which exists
///         only after an allowlisted stake. Removing a farm from the allowlist thus stops new stakes
///         and never locks a position.
///
///         APPROVAL FLOW (one `approveToken` per staking token):
///           - **Stake path**: vault approves the adapter on the farm's *staking token* (USDS).
///           - **Withdraw / claim paths**: no approval. Payouts go from the shim straight to the vault.
///         Claimed rewards (SPK, GROVE, ...) land in the vault as-is; selling them is the swap
///         adapter's job.
interface IYoStakingRewardsAdapter {
    error FarmNotAllowed(IStakingRewards farm);
    error InvalidAmount();
    error NoPosition(IStakingRewards farm);
    error NothingToReclaim(IERC20 token);

    /// @notice Emitted when the adapter deploys the shim of `vault` for `farm`, on the vault's first
    ///         stake in that farm. The position of the pair is `farm.balanceOf(staker)` from then on.
    event StakerDeployed(address indexed vault, IStakingRewards indexed farm, address staker);

    /// @notice Emitted when `reclaim` sends `amount` of `token` from the shim of `vault` for `farm` to the
    ///         vault. `token` is the caller's argument and is not checked: do not use this event for
    ///         position or NAV accounting.
    event Reclaimed(address indexed vault, IStakingRewards indexed farm, IERC20 indexed token, uint256 amount);

    /// @notice Stake `amount` of the farm's staking token from the calling vault.
    /// @dev    Requires the farm to be allowlisted for the vault, and the vault to have approved the
    ///         adapter on the staking token.
    function stake(IStakingRewards farm, uint256 amount) external;

    /// @notice Withdraw `amount` of staked tokens to the calling vault. Rewards keep accruing.
    function withdraw(IStakingRewards farm, uint256 amount) external;

    /// @notice Withdraw the calling vault's full staked balance to the vault.
    /// @return amount Staking tokens sent to the vault.
    function withdrawAll(IStakingRewards farm) external returns (uint256 amount);

    /// @notice Claim accrued rewards to the calling vault.
    /// @return rewards Amount of `farm.rewardsToken()` received.
    function claim(IStakingRewards farm) external returns (uint256 rewards);

    /// @notice Send the whole `token` balance of the calling vault's shim for `farm` to the vault.
    /// @dev    Recovery path for tokens that reach the shim outside `stake` / `withdraw` / `claim`
    ///         (a transfer by mistake, an airdrop). It does not touch the staked position or the
    ///         unclaimed rewards, which are in the farm. Reverts with `NothingToReclaim` if the
    ///         balance is zero.
    /// @return amount Amount of `token` received.
    function reclaim(IStakingRewards farm, IERC20 token) external returns (uint256 amount);

    /// @notice Staked balance of `vault` in `farm` (held by its shim); 0 before the first stake.
    /// @dev    Returns 0 when the pair has no shim, so only a farm that was allowlisted for `vault` at
    ///         its first stake can report a balance. Unclaimed rewards and tokens that sit in the
    ///         shim are not included.
    function stakedOf(IStakingRewards farm, address vault) external view returns (uint256);

    /// @notice Deterministic address of the shim staking for `vault` in `farm`.
    function stakerOf(IStakingRewards farm, address vault) external view returns (address);
}
