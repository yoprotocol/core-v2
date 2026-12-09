// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { stdError } from "forge-std/src/StdError.sol";

import { YoStakingRewardsAdapter } from "src/adapters/stakingrewards/YoStakingRewardsAdapter.sol";
import { IStakingRewards } from "src/interfaces/external/IStakingRewards.sol";
import { IYoStakingRewardsAdapter } from "src/interfaces/IYoStakingRewardsAdapter.sol";

import { Fork_Test } from "../Fork_Test.t.sol";

/// @dev Farm views that the test reads. Not part of the adapter's surface.
interface IStakingRewardsViews {
    function earned(address account) external view returns (uint256);
    function periodFinish() external view returns (uint256);
}

/// @dev Farm owner functions that the test calls as the farm owner.
interface IStakingRewardsAdmin {
    function owner() external view returns (address);
    function setPaused(bool paused) external;
    function recoverERC20(address token, uint256 amount) external;
}

/// @notice End-to-end: real YoVault → YoStakingRewardsAdapter → the three real Sky `StakingRewards`
///         farms on Ethereum mainnet. Covers the stake → claim → withdraw round trip per farm and the
///         per-vault isolation of positions.
contract StakingRewardsForkTest is Fork_Test {
    using SafeERC20 for IERC20;

    uint256 internal constant MAINNET_BLOCK = 0; // latest

    IERC20 internal constant USDS = IERC20(0xdC035D45d973E3EC169d2276DDab16f1e407384F);
    IStakingRewards internal constant SPK_FARM = IStakingRewards(0x173e314C7635B45322cd8Cb14f44b312e079F3af);
    IStakingRewards internal constant GROVE_FARM = IStakingRewards(0x4E41488C19cD35EB4de3083Fc3e204854c75c86a);
    IStakingRewards internal constant SKY_FARM = IStakingRewards(0x0650CAF159C5A49f711e8169D4336ECB9b950275);

    uint256 internal constant VAULT_USDS = 500_000e18;
    uint256 internal constant STAKE_AMOUNT = 100_000e18;

    YoStakingRewardsAdapter internal adapter;

    function setUp() public {
        _maybeSkip(_forkIfAvailable("MAINNET_RPC_URL", MAINNET_BLOCK), "MAINNET_RPC_URL");

        _deployStack(USDS, "Yo USDS Vault", "yoUSDS");

        adapter = new YoStakingRewardsAdapter(yieldVaultRegistry, yoRegistry);

        vm.label(address(adapter), "YoStakingRewardsAdapter");
        vm.label(address(USDS), "USDS");
        vm.label(address(SPK_FARM), "SpkFarm");
        vm.label(address(GROVE_FARM), "GroveFarm");
        vm.label(address(SKY_FARM), "SkyFarm");

        deal(address(USDS), address(yoVault), VAULT_USDS);
        _vaultApprove(USDS, address(adapter), VAULT_USDS);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                     ROUND TRIP
    //////////////////////////////////////////////////////////////////////////*/

    function test_Fork_StakingRewards_RoundTrip_SpkFarm() external {
        _roundTrip(SPK_FARM);
    }

    function test_Fork_StakingRewards_RoundTrip_GroveFarm() external {
        _roundTrip(GROVE_FARM);
    }

    function test_Fork_StakingRewards_RoundTrip_SkyFarm() external {
        _roundTrip(SKY_FARM);
    }

    function _roundTrip(IStakingRewards farm) internal {
        assertEq(address(farm.stakingToken()), address(USDS), "staking token is not USDS");
        IERC20 rewardsToken = farm.rewardsToken();
        address staker = adapter.stakerOf(farm, address(yoVault));
        bool emitting = IStakingRewardsViews(address(farm)).periodFinish() > block.timestamp;

        _allowFarm(address(yoVault), farm);
        _opManage(address(adapter), abi.encodeCall(IYoStakingRewardsAdapter.stake, (farm, STAKE_AMOUNT)));

        assertEq(farm.balanceOf(staker), STAKE_AMOUNT, "staker position");
        assertEq(adapter.stakedOf(farm, address(yoVault)), STAKE_AMOUNT, "stakedOf");
        assertEq(farm.balanceOf(address(yoVault)), 0, "position keyed to vault");
        assertEq(USDS.balanceOf(address(yoVault)), VAULT_USDS - STAKE_AMOUNT, "vault USDS after stake");
        assertEq(USDS.balanceOf(staker), 0, "staker holds USDS");
        assertEq(USDS.allowance(staker, address(farm)), 0, "staker allowance left");
        assertEq(USDS.balanceOf(address(adapter)), 0, "adapter holds USDS");

        vm.warp(block.timestamp + 1 days);

        // The claim pays exactly what the farm accrued for the staker, all of it to the vault.
        uint256 earned = IStakingRewardsViews(address(farm)).earned(staker);
        if (emitting) {
            assertGt(earned, 0, "no rewards accrued in an active period");
        }
        bytes memory claimCall = abi.encodeCall(IYoStakingRewardsAdapter.claim, (farm));
        uint256 claimed = abi.decode(_opManage(address(adapter), claimCall), (uint256));

        assertEq(claimed, earned, "claimed is not earned");
        assertEq(rewardsToken.balanceOf(address(yoVault)), earned, "vault rewards");
        assertEq(rewardsToken.balanceOf(staker), 0, "staker holds rewards");
        assertEq(rewardsToken.balanceOf(address(adapter)), 0, "adapter holds rewards");
        assertEq(farm.balanceOf(staker), STAKE_AMOUNT, "claim changed the position");

        // A partial withdrawal pays exactly the amount.
        uint256 part = STAKE_AMOUNT / 4;
        _opManage(address(adapter), abi.encodeCall(IYoStakingRewardsAdapter.withdraw, (farm, part)));
        assertEq(USDS.balanceOf(address(yoVault)), VAULT_USDS - STAKE_AMOUNT + part, "vault USDS after part");
        assertEq(farm.balanceOf(staker), STAKE_AMOUNT - part, "position after part");

        // The rest of the principal comes back.
        bytes memory withdrawCall = abi.encodeCall(IYoStakingRewardsAdapter.withdrawAll, (farm));
        uint256 received = abi.decode(_opManage(address(adapter), withdrawCall), (uint256));

        assertEq(received, STAKE_AMOUNT - part, "received");
        assertEq(USDS.balanceOf(address(yoVault)), VAULT_USDS, "vault USDS after withdraw");
        assertEq(farm.balanceOf(staker), 0, "position left");
        assertEq(USDS.balanceOf(staker), 0, "staker holds USDS after withdraw");
    }

    /*//////////////////////////////////////////////////////////////////////////
                                  PER-VAULT ISOLATION
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev The vault and a second allowlisted caller stake in the same farm. Each can withdraw only
    ///      its own position, and a caller without a position can withdraw and claim nothing.
    function test_Fork_StakingRewards_PerVaultIsolation() external {
        address other = users.alice;
        uint256 otherAmount = 30_000e18;
        _allowFarm(address(yoVault), SPK_FARM);
        _allowFarm(other, SPK_FARM);

        _opManage(address(adapter), abi.encodeCall(IYoStakingRewardsAdapter.stake, (SPK_FARM, STAKE_AMOUNT)));

        deal(address(USDS), other, otherAmount);
        vm.startPrank(other);
        USDS.forceApprove(address(adapter), otherAmount);
        adapter.stake(SPK_FARM, otherAmount);
        vm.stopPrank();

        assertTrue(
            adapter.stakerOf(SPK_FARM, address(yoVault)) != adapter.stakerOf(SPK_FARM, other), "stakers not isolated"
        );
        assertEq(adapter.stakedOf(SPK_FARM, address(yoVault)), STAKE_AMOUNT, "vault position");
        assertEq(adapter.stakedOf(SPK_FARM, other), otherAmount, "other position");

        // A caller without a position reaches nothing, even with the farm allowlisted for it.
        address eve = makeAddr("Eve");
        _allowFarm(eve, SPK_FARM);
        vm.startPrank(eve);
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, SPK_FARM));
        adapter.withdraw(SPK_FARM, 1);
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, SPK_FARM));
        adapter.withdrawAll(SPK_FARM);
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.NoPosition.selector, SPK_FARM));
        adapter.claim(SPK_FARM);
        vm.stopPrank();

        // The second caller cannot withdraw more than its own position: the farm's balance underflows.
        vm.prank(other);
        vm.expectRevert(stdError.arithmeticError);
        adapter.withdraw(SPK_FARM, otherAmount + 1);

        vm.prank(other);
        assertEq(adapter.withdrawAll(SPK_FARM), otherAmount, "other received");
        assertEq(USDS.balanceOf(other), otherAmount, "other USDS");
        assertEq(adapter.stakedOf(SPK_FARM, address(yoVault)), STAKE_AMOUNT, "vault position after other exit");

        bytes memory withdrawCall = abi.encodeCall(IYoStakingRewardsAdapter.withdrawAll, (SPK_FARM));
        assertEq(abi.decode(_opManage(address(adapter), withdrawCall), (uint256)), STAKE_AMOUNT, "vault received");
        assertEq(USDS.balanceOf(address(yoVault)), VAULT_USDS, "vault USDS");
    }

    /*//////////////////////////////////////////////////////////////////////////
                                  HOSTILE FARM ADMIN
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev The farm owner pauses the farm and takes all its reward tokens, and YO removes the farm
    ///      from the allowlist. New stakes stop and the claim can fail, but the full principal still
    ///      comes back, and the owner cannot take the staking token. This does not cover a reward rate
    ///      that overflows the farm's accounting (see `IStakingRewards`).
    function test_Fork_StakingRewards_PrincipalSurvivesPauseRewardDrainAndDelisting() external {
        IStakingRewardsAdmin farm = IStakingRewardsAdmin(address(SPK_FARM));
        IERC20 rewardsToken = SPK_FARM.rewardsToken();
        address staker = adapter.stakerOf(SPK_FARM, address(yoVault));
        address farmOwner = farm.owner();
        _allowFarm(address(yoVault), SPK_FARM);
        bytes memory stakeCall = abi.encodeCall(IYoStakingRewardsAdapter.stake, (SPK_FARM, STAKE_AMOUNT));
        bytes memory claimCall = abi.encodeCall(IYoStakingRewardsAdapter.claim, (SPK_FARM));
        _opManage(address(adapter), stakeCall);
        vm.warp(block.timestamp + 1 days);

        // A pause stops new stakes only: the claim still pays what the farm accrued.
        vm.prank(farmOwner);
        farm.setPaused(true);
        vm.prank(users.operator);
        vm.expectRevert("This action cannot be performed while the contract is paused");
        yoVault.manage(address(adapter), stakeCall, 0);
        uint256 earned = IStakingRewardsViews(address(SPK_FARM)).earned(staker);
        assertEq(abi.decode(_opManage(address(adapter), claimCall), (uint256)), earned, "claimed while paused");
        assertEq(rewardsToken.balanceOf(address(yoVault)), earned, "vault rewards");

        vm.warp(block.timestamp + 1 days);
        vm.startPrank(farmOwner);
        farm.recoverERC20(address(rewardsToken), rewardsToken.balanceOf(address(farm)));
        vm.expectRevert("Cannot withdraw the staking token");
        farm.recoverERC20(address(USDS), STAKE_AMOUNT);
        vm.stopPrank();
        vm.prank(users.owner);
        yieldVaultRegistry.setAllowed(address(yoVault), address(SPK_FARM), false);

        vm.prank(users.operator);
        vm.expectRevert(abi.encodeWithSelector(IYoStakingRewardsAdapter.FarmNotAllowed.selector, SPK_FARM));
        yoVault.manage(address(adapter), stakeCall, 0);

        // With rewards accrued and no reward tokens in the farm, the claim reverts in the reward token.
        if (IStakingRewardsViews(address(SPK_FARM)).earned(staker) != 0) {
            vm.prank(users.operator);
            vm.expectRevert();
            yoVault.manage(address(adapter), claimCall, 0);
        }

        bytes memory withdrawCall = abi.encodeCall(IYoStakingRewardsAdapter.withdrawAll, (SPK_FARM));
        assertEq(abi.decode(_opManage(address(adapter), withdrawCall), (uint256)), STAKE_AMOUNT, "received");
        assertEq(USDS.balanceOf(address(yoVault)), VAULT_USDS, "vault USDS");
    }

    /*//////////////////////////////////////////////////////////////////////////
                                       RECLAIM
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev USDS sent to the shim by mistake comes back to the vault through `manage`, and the staked
    ///      position does not change.
    function test_Fork_StakingRewards_Reclaim() external {
        uint256 stray = 1234e18;
        _allowFarm(address(yoVault), SPK_FARM);
        _opManage(address(adapter), abi.encodeCall(IYoStakingRewardsAdapter.stake, (SPK_FARM, STAKE_AMOUNT)));
        address staker = adapter.stakerOf(SPK_FARM, address(yoVault));
        deal(address(USDS), staker, stray);

        bytes memory reclaimCall = abi.encodeCall(IYoStakingRewardsAdapter.reclaim, (SPK_FARM, USDS));
        assertEq(abi.decode(_opManage(address(adapter), reclaimCall), (uint256)), stray, "reclaimed");

        assertEq(USDS.balanceOf(address(yoVault)), VAULT_USDS - STAKE_AMOUNT + stray, "vault USDS");
        assertEq(USDS.balanceOf(staker), 0, "staker holds USDS");
        assertEq(adapter.stakedOf(SPK_FARM, address(yoVault)), STAKE_AMOUNT, "position");

        // The farm is not a token: a reclaim of the farm itself cannot move the position.
        bytes memory farmAsToken =
            abi.encodeCall(IYoStakingRewardsAdapter.reclaim, (SPK_FARM, IERC20(address(SPK_FARM))));
        vm.prank(users.operator);
        vm.expectRevert();
        yoVault.manage(address(adapter), farmAsToken, 0);
        assertEq(adapter.stakedOf(SPK_FARM, address(yoVault)), STAKE_AMOUNT, "position after farm-as-token");
    }

    /*//////////////////////////////////////////////////////////////////////////
                                       HELPERS
    //////////////////////////////////////////////////////////////////////////*/

    function _allowFarm(address vault, IStakingRewards farm) internal {
        vm.prank(users.owner);
        yieldVaultRegistry.setAllowed(vault, address(farm), true);
    }
}
