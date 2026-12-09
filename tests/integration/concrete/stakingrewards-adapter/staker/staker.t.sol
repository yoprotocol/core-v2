// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { YoStakingRewardsStaker } from "src/adapters/stakingrewards/YoStakingRewardsStaker.sol";

import { StakingRewardsAdapter_Integration_Test } from "../StakingRewardsAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract Staker_StakingRewards_Integration_Concrete_Test is StakingRewardsAdapter_Integration_Test {
    uint256 internal constant DONATION = 7e18;

    YoStakingRewardsStaker internal staker;

    function setUp() public override {
        StakingRewardsAdapter_Integration_Test.setUp();

        _stake(STAKE_AMOUNT);
        mockFarm.setReward(_staker(), REWARD_AMOUNT);
        usds.mint(_staker(), DONATION);
        staker = YoStakingRewardsStaker(_staker());
    }

    function test_WhenCallerNotAdapter() external {
        _expectAllRevertFor(users.eve);
    }

    function test_WhenCallerTheVaultThatOwnsThePosition() external {
        // The vault reaches its position only through the adapter, which pins the receiver to the vault.
        _expectAllRevertFor(users.vault);
    }

    function _expectAllRevertFor(address caller) private {
        vm.startPrank(caller);

        vm.expectRevert(YoStakingRewardsStaker.CallerNotAdapter.selector);
        staker.stake(1);

        vm.expectRevert(YoStakingRewardsStaker.CallerNotAdapter.selector);
        staker.withdraw(STAKE_AMOUNT, caller);

        vm.expectRevert(YoStakingRewardsStaker.CallerNotAdapter.selector);
        staker.claim(caller);

        vm.expectRevert(YoStakingRewardsStaker.CallerNotAdapter.selector);
        staker.sweep(IERC20(address(usds)), caller);

        vm.stopPrank();

        assertEq(mockFarm.balanceOf(address(staker)), STAKE_AMOUNT, "position changed");
        assertEq(mockFarm.rewards(address(staker)), REWARD_AMOUNT, "rewards changed");
        assertBalance(address(usds), address(staker), DONATION);
    }
}
