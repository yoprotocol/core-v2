// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { stdError } from "forge-std/src/StdError.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IYoStakingRewardsAdapter } from "src/interfaces/IYoStakingRewardsAdapter.sol";

import { MockStakingRewards } from "../../../../mocks/MockStakingRewards.sol";
import { StakingRewardsAdapter_Integration_Test } from "../StakingRewardsAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract Withdraw_StakingRewards_Integration_Concrete_Test is StakingRewardsAdapter_Integration_Test {
    uint256 internal constant WITHDRAW_AMOUNT = 4000e18;

    function test_WhenAmountZero() external whenCallerVault {
        vm.expectRevert(IYoStakingRewardsAdapter.InvalidAmount.selector);
        stakingAdapter.withdraw(mockFarm, 0);
    }

    function test_GivenVaultNeverStakedInFarm() external whenCallerVault {
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, mockFarm));
        stakingAdapter.withdraw(mockFarm, WITHDRAW_AMOUNT);
    }

    function test_GivenAmountExceedsStakedBalance() external {
        _stake(STAKE_AMOUNT);

        vm.prank(users.vault);
        vm.expectRevert(stdError.arithmeticError);
        stakingAdapter.withdraw(mockFarm, STAKE_AMOUNT + 1);
    }

    function test_GivenCallerIsAnotherVault() external {
        _stake(STAKE_AMOUNT);
        address otherVault = _secondVault();

        // The other vault is allowlisted for the farm, but it has no staker: it cannot reach the
        // position of `users.vault`.
        vm.prank(otherVault);
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, mockFarm));
        stakingAdapter.withdraw(mockFarm, WITHDRAW_AMOUNT);

        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), STAKE_AMOUNT, "vault position changed");
    }

    function test_WhenReenteredThroughTheFarm() external {
        ReentrantStakingRewards reentrantFarm =
            new ReentrantStakingRewards(IERC20(address(usds)), IERC20(address(spk)), stakingAdapter);
        _setFarmAllowed(users.vault, reentrantFarm, true);

        vm.startPrank(users.vault);
        stakingAdapter.stake(reentrantFarm, STAKE_AMOUNT);

        // The farm calls `adapter.claim` from inside `withdraw`: the shared guard rejects it.
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        stakingAdapter.withdraw(reentrantFarm, WITHDRAW_AMOUNT);
        vm.stopPrank();
    }

    function test_GivenFarmRemovedFromAllowlist() external {
        _stake(STAKE_AMOUNT);
        _setFarmAllowed(users.vault, mockFarm, false);

        vm.prank(users.vault);
        stakingAdapter.withdraw(mockFarm, WITHDRAW_AMOUNT);

        assertBalance(address(usds), users.vault, VAULT_USDS - STAKE_AMOUNT + WITHDRAW_AMOUNT);
    }

    function test_GivenFarmPaused() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setPaused(true);

        vm.prank(users.vault);
        stakingAdapter.withdraw(mockFarm, WITHDRAW_AMOUNT);

        assertBalance(address(usds), users.vault, VAULT_USDS - STAKE_AMOUNT + WITHDRAW_AMOUNT);
    }

    function test_GivenAmountWithinStakedBalance() external {
        _stake(STAKE_AMOUNT);

        vm.expectEmit(true, true, true, true, address(stakingAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(mockFarm),
            address(usds),
            YoAdapterBase.AdapterDirection.Withdraw,
            WITHDRAW_AMOUNT
        );
        vm.prank(users.vault);
        stakingAdapter.withdraw(mockFarm, WITHDRAW_AMOUNT);

        assertBalance(address(usds), users.vault, VAULT_USDS - STAKE_AMOUNT + WITHDRAW_AMOUNT);
        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), STAKE_AMOUNT - WITHDRAW_AMOUNT, "position");
        assertZeroBalance(address(usds), _staker());
        assertZeroBalance(address(usds), address(stakingAdapter));
    }
}

/// @dev A farm that calls back into the adapter from `withdraw`.
contract ReentrantStakingRewards is MockStakingRewards {
    IYoStakingRewardsAdapter internal immutable ADAPTER;

    constructor(
        IERC20 stakingToken_,
        IERC20 rewardsToken_,
        IYoStakingRewardsAdapter adapter_
    )
        MockStakingRewards(stakingToken_, rewardsToken_)
    {
        ADAPTER = adapter_;
    }

    function withdraw(uint256) external override {
        ADAPTER.claim(this);
    }
}
