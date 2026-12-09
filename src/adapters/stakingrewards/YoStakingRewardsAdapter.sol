// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Create2 } from "@openzeppelin/contracts/utils/Create2.sol";

import { IStakingRewards } from "../../interfaces/external/IStakingRewards.sol";
import { IYoERC4626VaultRegistry } from "../../interfaces/IYoERC4626VaultRegistry.sol";
import { IYoRegistry } from "../../interfaces/IYoRegistry.sol";
import { IYoStakingRewardsAdapter } from "../../interfaces/IYoStakingRewardsAdapter.sol";
import { YoAdapterBase } from "../base/YoAdapterBase.sol";
import { YoStakingRewardsStaker } from "./YoStakingRewardsStaker.sol";

/// @title  YoStakingRewardsAdapter
/// @notice Immutable adapter for Sky `StakingRewards` farms: stake, withdraw and claim on behalf of
///         a vault. See `IYoStakingRewardsAdapter` for the allowlist and approval-flow contract.
/// @dev    INVARIANTS:
///           - `msg.sender` is the vault when invoked via `YoVault.manage(...)`; every payout
///             (withdrawn tokens, rewards) goes to `msg.sender`. No function takes a receiver.
///           - Positions sit in a per-(vault, farm) {YoStakingRewardsStaker} (CREATE2), so vaults
///             never commingle and one vault can never withdraw or claim another's position.
///           - A staker exists only for a (vault, farm) pair that was allowlisted at its first stake.
///             The exits need only the staker, so the registry cannot lock a position.
///           - The adapter never holds tokens: stakes go vault → staker → farm, payouts go
///             farm → staker → vault. Tokens sent to a staker by mistake go to its vault via `reclaim`.
///             Dust sent to the adapter is recoverable by registered YO vaults via `rescue` /
///             `rescueETH` (see {YoAdapterBase}).
contract YoStakingRewardsAdapter is YoAdapterBase, IYoStakingRewardsAdapter {
    using SafeERC20 for IERC20;

    /// @notice Per-vault allowlist of farms. Shared with the ERC-4626 and IPOR adapters: see
    ///         `IYoStakingRewardsAdapter` for why a shared entry cannot be used across adapters.
    IYoERC4626VaultRegistry public immutable registry;

    constructor(IYoERC4626VaultRegistry _registry, IYoRegistry _yoRegistry) YoAdapterBase(_yoRegistry) {
        registry = _registry;
    }

    /*//////////////////////////////////////////////////////////////////////////
                                       STAKE
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoStakingRewardsAdapter
    function stake(IStakingRewards farm, uint256 amount) external nonReentrant {
        if (amount == 0) {
            revert InvalidAmount();
        }
        address vault = msg.sender;
        if (!registry.isAllowed(vault, address(farm))) {
            revert FarmNotAllowed(farm);
        }

        YoStakingRewardsStaker staker = _deployStaker(farm, vault);
        // The staker's pinned token, not a second `farm.stakingToken()` read: the token pulled from
        // the vault is always the token the staker approves and stakes.
        IERC20 token = staker.stakingToken();

        token.safeTransferFrom(vault, address(staker), amount);
        staker.stake(amount);

        _emitAction(address(farm), address(token), AdapterDirection.Deposit, amount);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      WITHDRAW
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoStakingRewardsAdapter
    function withdraw(IStakingRewards farm, uint256 amount) external nonReentrant {
        if (amount == 0) {
            revert InvalidAmount();
        }
        _withdraw(farm, _existingStaker(farm, msg.sender), amount);
    }

    /// @inheritdoc IYoStakingRewardsAdapter
    function withdrawAll(IStakingRewards farm) external nonReentrant returns (uint256 amount) {
        YoStakingRewardsStaker staker = _existingStaker(farm, msg.sender);
        amount = farm.balanceOf(address(staker));
        if (amount == 0) {
            revert NoPosition(farm);
        }
        _withdraw(farm, staker, amount);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                       CLAIM
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoStakingRewardsAdapter
    function claim(IStakingRewards farm) external nonReentrant returns (uint256 rewards) {
        IERC20 rewardsToken;
        (rewardsToken, rewards) = _existingStaker(farm, msg.sender).claim(msg.sender);

        _emitAction(address(farm), address(rewardsToken), AdapterDirection.Withdraw, rewards);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      RECLAIM
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoStakingRewardsAdapter
    function reclaim(IStakingRewards farm, IERC20 token) external nonReentrant returns (uint256 amount) {
        amount = _existingStaker(farm, msg.sender).sweep(token, msg.sender);
        if (amount == 0) {
            revert NothingToReclaim(token);
        }

        // Not an `AdapterAction`: a reclaim is not a withdrawal from the position, and `token` is not
        // checked, so it must not look like one.
        emit Reclaimed(msg.sender, farm, token, amount);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                       VIEWS
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoStakingRewardsAdapter
    function stakedOf(IStakingRewards farm, address vault) external view returns (uint256) {
        address staker = stakerOf(farm, vault);
        // No staker, no position. This also stops a contract that is not a farm from reporting one.
        return staker.code.length == 0 ? 0 : farm.balanceOf(staker);
    }

    /// @inheritdoc IYoStakingRewardsAdapter
    function stakerOf(IStakingRewards farm, address vault) public view returns (address) {
        return Create2.computeAddress(_salt(vault), keccak256(_stakerInitCode(farm)), address(this));
    }

    /*//////////////////////////////////////////////////////////////////////////
                                     INTERNAL
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev Withdraw `amount` from `staker`'s position to `msg.sender` (the vault).
    function _withdraw(IStakingRewards farm, YoStakingRewardsStaker staker, uint256 amount) private {
        staker.withdraw(amount, msg.sender);

        _emitAction(address(farm), address(staker.stakingToken()), AdapterDirection.Withdraw, amount);
    }

    /// @dev The staker of `vault` for `farm`; reverts if the vault never staked in `farm`.
    function _existingStaker(IStakingRewards farm, address vault) private view returns (YoStakingRewardsStaker) {
        address staker = stakerOf(farm, vault);
        if (staker.code.length == 0) {
            revert NoPosition(farm);
        }
        return YoStakingRewardsStaker(staker);
    }

    /// @dev Deploy the vault's staker for `farm` if it does not yet exist; idempotent.
    function _deployStaker(IStakingRewards farm, address vault) private returns (YoStakingRewardsStaker) {
        address predicted = stakerOf(farm, vault);
        if (predicted.code.length == 0) {
            predicted = Create2.deploy(0, _salt(vault), _stakerInitCode(farm));
            emit StakerDeployed(vault, farm, predicted);
        }
        return YoStakingRewardsStaker(predicted);
    }

    /// @dev The farm is a constructor argument, so each (vault, farm) pair has its own address.
    function _stakerInitCode(IStakingRewards farm) private pure returns (bytes memory) {
        return abi.encodePacked(type(YoStakingRewardsStaker).creationCode, abi.encode(farm));
    }

    /// @dev The farm is already in the init code hash; the salt only needs to separate vaults.
    function _salt(address vault) private pure returns (bytes32) {
        return keccak256(abi.encode(vault));
    }
}
