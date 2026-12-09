// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20Errors } from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import { IERC4626 } from "@openzeppelin/contracts/interfaces/IERC4626.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { ReentrancyGuard } from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import { Vm } from "forge-std/src/Vm.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IStakingRewards } from "src/interfaces/external/IStakingRewards.sol";
import { IYoStakingRewardsAdapter } from "src/interfaces/IYoStakingRewardsAdapter.sol";

import { MockReentrantERC20 } from "../../../../mocks/MockReentrantERC20.sol";
import { MockStakingRewards } from "../../../../mocks/MockStakingRewards.sol";
import { StakingRewardsAdapter_Integration_Test } from "../StakingRewardsAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract Stake_StakingRewards_Integration_Concrete_Test is StakingRewardsAdapter_Integration_Test {
    function test_WhenAmountZero() external whenCallerVault {
        vm.expectRevert(IYoStakingRewardsAdapter.InvalidAmount.selector);
        stakingAdapter.stake(mockFarm, 0);
    }

    function test_WhenFarmNotAllowlisted() external whenCallerVault {
        MockStakingRewards other = new MockStakingRewards(IERC20(address(usds)), IERC20(address(spk)));

        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.FarmNotAllowed.selector, other));
        stakingAdapter.stake(other, STAKE_AMOUNT);

        assertEq(stakingAdapter.stakerOf(other, users.vault).code.length, 0, "staker deployed");
    }

    function test_WhenAllowlistedTargetIsAnERC4626Vault() external {
        // `mockYieldVault` is allowlisted for the vault in the shared registry (for `YoERC4626Adapter`).
        // It has no `stakingToken()`, so the staker constructor reverts and no staker exists.
        IStakingRewards notAFarm = IStakingRewards(address(mockYieldVault));
        assertTrue(yieldVaultRegistry.isAllowed(users.vault, address(mockYieldVault)), "not allowlisted");
        vm.prank(users.vault);
        usdc.approve(address(stakingAdapter), type(uint256).max);

        vm.prank(users.vault);
        vm.expectRevert();
        stakingAdapter.stake(notAFarm, 1e6);

        assertEq(stakingAdapter.stakerOf(notAFarm, users.vault).code.length, 0, "staker deployed");
        assertEq(mockYieldVault.balanceOf(users.vault), 0, "vault got shares");
    }

    function test_WhenFarmUsedThroughTheERC4626Adapter() external {
        // The farm is allowlisted in the shared registry, but it has no `asset()`.
        vm.prank(users.vault);
        usds.approve(address(yieldAdapter), type(uint256).max);

        vm.prank(users.vault);
        vm.expectRevert();
        yieldAdapter.deposit(IERC4626(address(mockFarm)), STAKE_AMOUNT);

        assertBalance(address(usds), users.vault, VAULT_USDS);
    }

    function test_GivenVaultHasNotApprovedAdapterOnStakingToken() external {
        vm.prank(users.vault);
        usds.approve(address(stakingAdapter), 0);

        vm.prank(users.vault);
        vm.expectPartialRevert(IERC20Errors.ERC20InsufficientAllowance.selector);
        stakingAdapter.stake(mockFarm, STAKE_AMOUNT);
    }

    function test_WhenReenteredThroughTokenTransferHook() external {
        MockReentrantERC20 rent = new MockReentrantERC20();
        MockStakingRewards reentrantFarm = new MockStakingRewards(rent, IERC20(address(spk)));
        _setFarmAllowed(users.vault, reentrantFarm, true);

        rent.mint(users.vault, STAKE_AMOUNT);
        vm.prank(users.vault);
        rent.approve(address(stakingAdapter), type(uint256).max);

        rent.arm(address(stakingAdapter), abi.encodeCall(IYoStakingRewardsAdapter.stake, (reentrantFarm, 1)));

        vm.prank(users.vault);
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        stakingAdapter.stake(reentrantFarm, STAKE_AMOUNT);
    }

    function test_GivenFirstStakeInFarm() external whenCallerVault {
        address staker = _staker();
        assertEq(staker.code.length, 0, "staker exists before first stake");

        vm.expectEmit(true, true, true, true, address(stakingAdapter));
        emit IYoStakingRewardsAdapter.StakerDeployed(users.vault, mockFarm, staker);
        vm.expectEmit(true, true, true, true, address(stakingAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(mockFarm),
            address(usds),
            YoAdapterBase.AdapterDirection.Deposit,
            STAKE_AMOUNT
        );
        stakingAdapter.stake(mockFarm, STAKE_AMOUNT);

        assertGt(staker.code.length, 0, "staker not deployed at stakerOf");
        assertBalance(address(usds), users.vault, VAULT_USDS - STAKE_AMOUNT);
        assertBalance(address(usds), address(mockFarm), STAKE_AMOUNT);
        assertEq(mockFarm.balanceOf(staker), STAKE_AMOUNT, "staker position");
        assertEq(mockFarm.balanceOf(users.vault), 0, "position keyed to vault");
        assertEq(mockFarm.balanceOf(address(stakingAdapter)), 0, "position keyed to adapter");
        assertEq(mockFarm.lastReferral(), 0, "referral");
        assertZeroBalance(address(usds), staker);
        assertZeroAllowance(address(usds), staker, address(mockFarm));
        assertZeroBalance(address(usds), address(stakingAdapter));
    }

    function test_GivenLaterStakeInSameFarm() external whenCallerVault {
        stakingAdapter.stake(mockFarm, STAKE_AMOUNT);
        address staker = _staker();

        vm.recordLogs();
        stakingAdapter.stake(mockFarm, STAKE_AMOUNT);

        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i; i < logs.length; ++i) {
            assertTrue(logs[i].topics[0] != IYoStakingRewardsAdapter.StakerDeployed.selector, "staker deployed twice");
        }
        assertEq(_staker(), staker, "staker changed");
        assertEq(mockFarm.balanceOf(staker), 2 * STAKE_AMOUNT, "staker position");
        assertBalance(address(usds), users.vault, VAULT_USDS - 2 * STAKE_AMOUNT);
    }

    function test_GivenFarmPullsLessThanAmount() external {
        HalfPullStakingRewards halfFarm = new HalfPullStakingRewards(IERC20(address(usds)), IERC20(address(spk)));
        _setFarmAllowed(users.vault, halfFarm, true);
        address staker = stakingAdapter.stakerOf(halfFarm, users.vault);

        vm.startPrank(users.vault);
        stakingAdapter.stake(halfFarm, STAKE_AMOUNT);

        // The farm used half of the allowance. Nothing stays approved, and the rest is not locked.
        assertZeroAllowance(address(usds), staker, address(halfFarm));
        assertBalance(address(usds), staker, STAKE_AMOUNT / 2);
        assertEq(stakingAdapter.reclaim(halfFarm, IERC20(address(usds))), STAKE_AMOUNT / 2, "reclaimed");
        vm.stopPrank();
        assertBalance(address(usds), users.vault, VAULT_USDS - STAKE_AMOUNT / 2);
    }

    function test_GivenFarmPaused() external {
        mockFarm.setPaused(true);

        vm.prank(users.vault);
        vm.expectRevert("This action cannot be performed while the contract is paused");
        stakingAdapter.stake(mockFarm, STAKE_AMOUNT);

        assertEq(_staker().code.length, 0, "staker deployed");
        assertBalance(address(usds), users.vault, VAULT_USDS);
    }

    function test_GivenSecondFarm() external {
        MockStakingRewards other = new MockStakingRewards(IERC20(address(usds)), IERC20(address(spk)));
        _setFarmAllowed(users.vault, other, true);

        vm.startPrank(users.vault);
        stakingAdapter.stake(mockFarm, STAKE_AMOUNT);
        stakingAdapter.stake(other, 2 * STAKE_AMOUNT);
        vm.stopPrank();

        address otherStaker = stakingAdapter.stakerOf(other, users.vault);
        assertTrue(otherStaker != _staker(), "stakers not separate");
        assertEq(mockFarm.balanceOf(_staker()), STAKE_AMOUNT, "first farm position");
        assertEq(other.balanceOf(otherStaker), 2 * STAKE_AMOUNT, "second farm position");
    }

    function test_GivenSecondVault() external {
        address otherVault = _secondVault();

        _stake(STAKE_AMOUNT);
        vm.prank(otherVault);
        stakingAdapter.stake(mockFarm, 3 * STAKE_AMOUNT);

        address otherStaker = stakingAdapter.stakerOf(mockFarm, otherVault);
        assertTrue(otherStaker != _staker(), "stakers not separate");
        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), STAKE_AMOUNT, "vault position");
        assertEq(stakingAdapter.stakedOf(mockFarm, otherVault), 3 * STAKE_AMOUNT, "other vault position");
    }
}

/// @dev A farm that pulls only half of the amount it is asked to stake.
contract HalfPullStakingRewards is MockStakingRewards {
    constructor(IERC20 stakingToken_, IERC20 rewardsToken_) MockStakingRewards(stakingToken_, rewardsToken_) { }

    function stake(uint256 amount, uint16) external override {
        balanceOf[msg.sender] += amount / 2;
        require(stakingToken.transferFrom(msg.sender, address(this), amount / 2), "transfer failed");
    }
}
