// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20Errors } from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IYoStakingRewardsAdapter } from "src/interfaces/IYoStakingRewardsAdapter.sol";

import { StakingRewardsAdapter_Integration_Test } from "../StakingRewardsAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract Claim_StakingRewards_Integration_Concrete_Test is StakingRewardsAdapter_Integration_Test {
    function test_GivenVaultNeverStakedInFarm() external whenCallerVault {
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, mockFarm));
        stakingAdapter.claim(mockFarm);
    }

    function test_GivenCallerIsAnotherVault() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setReward(_staker(), REWARD_AMOUNT);
        address otherVault = _secondVault();

        vm.prank(otherVault);
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, mockFarm));
        stakingAdapter.claim(mockFarm);

        assertEq(mockFarm.rewards(_staker()), REWARD_AMOUNT, "vault rewards changed");
    }

    function test_GivenNoRewardsAccrued() external {
        _stake(STAKE_AMOUNT);

        vm.expectEmit(true, true, true, true, address(stakingAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(mockFarm),
            address(spk),
            YoAdapterBase.AdapterDirection.Withdraw,
            0
        );
        vm.prank(users.vault);
        uint256 rewards = stakingAdapter.claim(mockFarm);

        assertEq(rewards, 0, "rewards");
        assertZeroBalance(address(spk), users.vault);
    }

    function test_GivenFarmCannotPayRewards() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setReward(_staker(), REWARD_AMOUNT);
        spk.burn(address(mockFarm), spk.balanceOf(address(mockFarm)));

        vm.startPrank(users.vault);
        vm.expectPartialRevert(IERC20Errors.ERC20InsufficientBalance.selector);
        stakingAdapter.claim(mockFarm);

        // The principal does not depend on the farm's reward balance.
        assertEq(stakingAdapter.withdrawAll(mockFarm), STAKE_AMOUNT, "received");
        vm.stopPrank();
        assertBalance(address(usds), users.vault, VAULT_USDS);
    }

    function test_GivenFarmRemovedFromAllowlist() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setReward(_staker(), REWARD_AMOUNT);
        _setFarmAllowed(users.vault, mockFarm, false);

        vm.prank(users.vault);
        uint256 rewards = stakingAdapter.claim(mockFarm);

        assertEq(rewards, REWARD_AMOUNT, "rewards");
        assertBalance(address(spk), users.vault, REWARD_AMOUNT);
    }

    function test_GivenRewardTokensSentDirectlyToStaker() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setReward(_staker(), REWARD_AMOUNT);
        spk.mint(_staker(), 3e18);

        vm.prank(users.vault);
        uint256 rewards = stakingAdapter.claim(mockFarm);

        assertEq(rewards, REWARD_AMOUNT + 3e18, "rewards");
        assertBalance(address(spk), users.vault, REWARD_AMOUNT + 3e18);
        assertZeroBalance(address(spk), _staker());
    }

    function test_GivenPositionFullyWithdrawn() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setReward(_staker(), REWARD_AMOUNT);

        vm.startPrank(users.vault);
        stakingAdapter.withdrawAll(mockFarm);
        uint256 rewards = stakingAdapter.claim(mockFarm);
        vm.stopPrank();

        assertEq(rewards, REWARD_AMOUNT, "rewards");
        assertBalance(address(spk), users.vault, REWARD_AMOUNT);
    }

    function test_GivenRewardsAccrued() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setReward(_staker(), REWARD_AMOUNT);

        vm.expectEmit(true, true, true, true, address(stakingAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(mockFarm),
            address(spk),
            YoAdapterBase.AdapterDirection.Withdraw,
            REWARD_AMOUNT
        );
        vm.prank(users.vault);
        uint256 rewards = stakingAdapter.claim(mockFarm);

        assertEq(rewards, REWARD_AMOUNT, "rewards");
        assertBalance(address(spk), users.vault, REWARD_AMOUNT);
        assertZeroBalance(address(spk), _staker());
        assertZeroBalance(address(spk), address(stakingAdapter));
        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), STAKE_AMOUNT, "position");
        assertBalance(address(usds), users.vault, VAULT_USDS - STAKE_AMOUNT);
    }
}
