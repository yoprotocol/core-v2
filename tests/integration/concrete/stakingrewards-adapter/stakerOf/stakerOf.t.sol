// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { YoStakingRewardsStaker } from "src/adapters/stakingrewards/YoStakingRewardsStaker.sol";
import { IStakingRewards } from "src/interfaces/external/IStakingRewards.sol";

import { StakingRewardsAdapter_Integration_Test } from "../StakingRewardsAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract StakerOf_StakingRewards_Integration_Concrete_Test is StakingRewardsAdapter_Integration_Test {
    function test_GivenVaultNeverStakedInFarm() external view {
        assertEq(_staker().code.length, 0, "staker has code");
        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), 0, "staked");

        // A contract that reports a balance for every account is not a position without a staker.
        assertEq(stakingAdapter.stakedOf(IStakingRewards(address(usdc)), users.vault), 0, "fake farm");
        assertGt(usdc.balanceOf(users.vault), 0, "the fake farm must report a balance for the vault");
    }

    function test_GivenVaultStakedInFarm() external {
        address predicted = _staker();
        _stake(STAKE_AMOUNT);

        assertEq(_staker(), predicted, "stakerOf changed");
        bytes32 initCodeHash =
            keccak256(abi.encodePacked(type(YoStakingRewardsStaker).creationCode, abi.encode(mockFarm)));
        bytes32 salt = keccak256(abi.encode(users.vault));
        assertEq(predicted, vm.computeCreate2Address(salt, initCodeHash, address(stakingAdapter)), "CREATE2 address");
        assertGt(predicted.code.length, 0, "staker not deployed");

        YoStakingRewardsStaker staker = YoStakingRewardsStaker(predicted);
        assertEq(address(staker.farm()), address(mockFarm), "farm");
        assertEq(address(staker.stakingToken()), address(usds), "stakingToken");
        assertEq(staker.adapter(), address(stakingAdapter), "adapter");

        assertEq(stakingAdapter.stakedOf(mockFarm, users.vault), STAKE_AMOUNT, "staked");
    }
}
