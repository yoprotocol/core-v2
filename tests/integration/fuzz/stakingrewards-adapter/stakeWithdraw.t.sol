// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import {
    StakingRewardsAdapter_Integration_Test
} from "../../concrete/stakingrewards-adapter/StakingRewardsAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract StakeWithdraw_StakingRewardsAdapter_Integration_Fuzz_Test is StakingRewardsAdapter_Integration_Test {
    /// @dev Two vaults stake, one withdraws a part, then both exit. No USDS is created, lost, or moved
    ///      between the vaults, and the adapter and the stakers hold nothing at any step.
    function testFuzz_StakeWithdraw_ConservesEachVaultsFunds(
        uint256 stakeA,
        uint256 stakeB,
        uint256 partA,
        uint256 rewardA
    )
        external
    {
        stakeA = bound(stakeA, 1, VAULT_USDS);
        stakeB = bound(stakeB, 1, VAULT_USDS);
        partA = bound(partA, 1, stakeA);
        rewardA = bound(rewardA, 0, 10 * REWARD_AMOUNT);
        address otherVault = _secondVault();
        address stakerA = _staker();
        address stakerB = stakingAdapter.stakerOf(mockFarm, otherVault);

        _stake(stakeA);
        vm.prank(otherVault);
        stakingAdapter.stake(mockFarm, stakeB);
        mockFarm.setReward(stakerA, rewardA);

        assertBalance(address(usds), address(mockFarm), stakeA + stakeB);
        _assertNothingHeld(stakerA, stakerB);

        vm.prank(users.vault);
        stakingAdapter.withdraw(mockFarm, partA);
        assertBalance(address(usds), users.vault, VAULT_USDS - stakeA + partA);
        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), stakeA - partA, "vault position");
        assertEq(stakingAdapter.stakedOf(mockFarm, otherVault), stakeB, "other position after vault withdraw");
        _assertNothingHeld(stakerA, stakerB);

        vm.prank(users.vault);
        assertEq(stakingAdapter.claim(mockFarm), rewardA, "claimed");
        assertBalance(address(spk), users.vault, rewardA);
        assertZeroBalance(address(spk), otherVault);

        if (partA < stakeA) {
            vm.prank(users.vault);
            assertEq(stakingAdapter.withdrawAll(mockFarm), stakeA - partA, "vault withdrawAll");
        }
        vm.prank(otherVault);
        assertEq(stakingAdapter.withdrawAll(mockFarm), stakeB, "other withdrawAll");

        assertBalance(address(usds), users.vault, VAULT_USDS);
        assertBalance(address(usds), otherVault, VAULT_USDS);
        assertZeroBalance(address(usds), address(mockFarm));
        _assertNothingHeld(stakerA, stakerB);
    }

    function _assertNothingHeld(address stakerA, address stakerB) private view {
        assertZeroBalance(address(usds), address(stakingAdapter));
        assertZeroBalance(address(usds), stakerA);
        assertZeroBalance(address(usds), stakerB);
        assertZeroBalance(address(spk), address(stakingAdapter));
        assertZeroBalance(address(spk), stakerA);
        assertZeroBalance(address(spk), stakerB);
        assertZeroAllowance(address(usds), stakerA, address(mockFarm));
        assertZeroAllowance(address(usds), stakerB, address(mockFarm));
    }
}
