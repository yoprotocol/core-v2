// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { Vm } from "forge-std/src/Vm.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IYoStakingRewardsAdapter } from "src/interfaces/IYoStakingRewardsAdapter.sol";

import { StakingRewardsAdapter_Integration_Test } from "../StakingRewardsAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract Reclaim_StakingRewards_Integration_Concrete_Test is StakingRewardsAdapter_Integration_Test {
    uint256 internal constant DONATION = 7e18;

    function test_GivenVaultNeverStakedInFarm() external {
        usds.mint(_staker(), DONATION);

        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, mockFarm));
        stakingAdapter.reclaim(mockFarm, IERC20(address(usds)));
    }

    function test_GivenStakerHoldsNoToken() external {
        _stake(STAKE_AMOUNT);

        // The staked tokens are in the farm, not in the staker: `reclaim` cannot reach the position.
        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NothingToReclaim.selector, usds));
        stakingAdapter.reclaim(mockFarm, IERC20(address(usds)));

        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), STAKE_AMOUNT, "position");
    }

    function test_GivenCallerIsAnotherVault() external {
        _stake(STAKE_AMOUNT);
        usds.mint(_staker(), DONATION);
        address otherVault = _secondVault();

        vm.prank(otherVault);
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, mockFarm));
        stakingAdapter.reclaim(mockFarm, IERC20(address(usds)));

        assertBalance(address(usds), _staker(), DONATION);
    }

    function test_GivenStakingTokensSentToStaker() external {
        _stake(STAKE_AMOUNT);
        usds.mint(_staker(), DONATION);

        vm.recordLogs();
        vm.expectEmit(true, true, true, true, address(stakingAdapter));
        emit IYoStakingRewardsAdapter.Reclaimed(users.vault, mockFarm, IERC20(address(usds)), DONATION);
        vm.prank(users.vault);
        uint256 amount = stakingAdapter.reclaim(mockFarm, IERC20(address(usds)));

        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != YoAdapterBase.AdapterAction.selector, "AdapterAction emitted");
        }
        assertEq(amount, DONATION, "amount");
        assertBalance(address(usds), users.vault, VAULT_USDS - STAKE_AMOUNT + DONATION);
        assertZeroBalance(address(usds), _staker());
        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), STAKE_AMOUNT, "position");
    }

    function test_GivenAnotherTokenSentToStaker() external {
        _stake(STAKE_AMOUNT);
        link.mint(_staker(), DONATION);
        uint256 vaultLinkBefore = link.balanceOf(users.vault);

        vm.prank(users.vault);
        uint256 amount = stakingAdapter.reclaim(mockFarm, IERC20(address(link)));

        assertEq(amount, DONATION, "amount");
        assertBalance(address(link), users.vault, vaultLinkBefore + DONATION);
        assertZeroBalance(address(link), _staker());
    }

    function test_GivenTokenIsTheFarm() external {
        _stake(STAKE_AMOUNT);

        // `farm.balanceOf(staker)` is the staked balance, but the farm is not a token: it has no
        // `transfer`, so the sweep reverts and the position stays where it is.
        vm.prank(users.vault);
        vm.expectRevert();
        stakingAdapter.reclaim(mockFarm, IERC20(address(mockFarm)));

        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), STAKE_AMOUNT, "position");
        assertBalance(address(usds), address(mockFarm), STAKE_AMOUNT);
    }

    function test_GivenRewardTokensSentToStakerWithRewardsPending() external {
        _stake(STAKE_AMOUNT);
        mockFarm.setReward(_staker(), REWARD_AMOUNT);
        spk.mint(_staker(), DONATION);

        vm.prank(users.vault);
        uint256 amount = stakingAdapter.reclaim(mockFarm, IERC20(address(spk)));

        assertEq(amount, DONATION, "amount");
        assertBalance(address(spk), users.vault, DONATION);
        assertEq(mockFarm.rewards(_staker()), REWARD_AMOUNT, "pending rewards changed");
    }

    function test_GivenStakedBalanceZeroAndFarmRemovedFromAllowlist() external {
        _stake(STAKE_AMOUNT);
        vm.prank(users.vault);
        stakingAdapter.withdrawAll(mockFarm);
        _setFarmAllowed(users.vault, mockFarm, false);
        mockFarm.setPaused(true);
        usds.mint(_staker(), DONATION);

        vm.prank(users.vault);
        uint256 amount = stakingAdapter.reclaim(mockFarm, IERC20(address(usds)));

        assertEq(amount, DONATION, "amount");
        assertBalance(address(usds), users.vault, VAULT_USDS + DONATION);
    }

    function test_GivenTokensSentToStakerAddressBeforeFirstStake() external {
        usds.mint(_staker(), DONATION);
        vm.deal(_staker(), 1 ether);

        // A pre-funded address does not stop the deployment, and the stake uses only the vault's tokens.
        _stake(STAKE_AMOUNT);
        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), STAKE_AMOUNT, "position");
        assertBalance(address(usds), _staker(), DONATION);

        vm.prank(users.vault);
        uint256 amount = stakingAdapter.reclaim(mockFarm, IERC20(address(usds)));

        assertEq(amount, DONATION, "amount");
        assertBalance(address(usds), users.vault, VAULT_USDS - STAKE_AMOUNT + DONATION);
    }
}
