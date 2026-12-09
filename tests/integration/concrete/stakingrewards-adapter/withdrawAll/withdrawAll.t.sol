// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IYoStakingRewardsAdapter } from "src/interfaces/IYoStakingRewardsAdapter.sol";

import { StakingRewardsAdapter_Integration_Test } from "../StakingRewardsAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract WithdrawAll_StakingRewards_Integration_Concrete_Test is StakingRewardsAdapter_Integration_Test {
    function test_GivenVaultNeverStakedInFarm() external whenCallerVault {
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, mockFarm));
        stakingAdapter.withdrawAll(mockFarm);
    }

    function test_GivenStakedBalanceZero() external {
        _stake(STAKE_AMOUNT);

        vm.startPrank(users.vault);
        stakingAdapter.withdrawAll(mockFarm);

        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, mockFarm));
        stakingAdapter.withdrawAll(mockFarm);
        vm.stopPrank();
    }

    function test_GivenFarmRemovedFromAllowlist() external {
        _stake(STAKE_AMOUNT);
        _setFarmAllowed(users.vault, mockFarm, false);

        vm.prank(users.vault);
        uint256 received = stakingAdapter.withdrawAll(mockFarm);

        assertEq(received, STAKE_AMOUNT, "received");
        assertBalance(address(usds), users.vault, VAULT_USDS);
    }

    function test_GivenVaultRemovedFromYoRegistry() external {
        _stake(STAKE_AMOUNT);
        yoRegistry.setVault(users.vault, false);

        vm.prank(users.vault);
        uint256 received = stakingAdapter.withdrawAll(mockFarm);

        assertEq(received, STAKE_AMOUNT, "received");
        assertBalance(address(usds), users.vault, VAULT_USDS);
    }

    function test_GivenFarmPaused() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setPaused(true);

        vm.prank(users.vault);
        uint256 received = stakingAdapter.withdrawAll(mockFarm);

        assertEq(received, STAKE_AMOUNT, "received");
        assertBalance(address(usds), users.vault, VAULT_USDS);
    }

    function test_GivenFarmAllowlisted() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setReward(_staker(), REWARD_AMOUNT);

        vm.expectEmit(true, true, true, true, address(stakingAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(mockFarm),
            address(usds),
            YoAdapterBase.AdapterDirection.Withdraw,
            STAKE_AMOUNT
        );
        vm.prank(users.vault);
        uint256 received = stakingAdapter.withdrawAll(mockFarm);

        assertEq(received, STAKE_AMOUNT, "received");
        assertBalance(address(usds), users.vault, VAULT_USDS);
        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), 0, "position");
        assertEq(mockFarm.rewards(_staker()), REWARD_AMOUNT, "rewards claimed");
        assertZeroBalance(address(spk), users.vault);
        assertZeroBalance(address(usds), _staker());
        assertZeroBalance(address(usds), address(stakingAdapter));
    }
}
