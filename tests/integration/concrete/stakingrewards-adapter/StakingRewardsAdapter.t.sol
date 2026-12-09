// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { YoStakingRewardsAdapter } from "src/adapters/stakingrewards/YoStakingRewardsAdapter.sol";
import { IStakingRewards } from "src/interfaces/external/IStakingRewards.sol";

import { MockERC20 } from "../../../mocks/MockERC20.sol";
import { MockStakingRewards } from "../../../mocks/MockStakingRewards.sol";
import { Integration_Test } from "../../Integration.t.sol";

/// @notice Shared set-up for `YoStakingRewardsAdapter` tests: a mock USDS → SPK farm, allowlisted for
///         `users.vault` in the shared `YoERC4626VaultRegistry`, and the adapter.
///         The vault holds USDS and approves the adapter, as `vault.approveToken` would. The farm
///         holds SPK to pay rewards.
// solhint-disable-next-line contract-name-capwords
abstract contract StakingRewardsAdapter_Integration_Test is Integration_Test {
    uint256 internal constant VAULT_USDS = 1_000_000e18;
    uint256 internal constant STAKE_AMOUNT = 10_000e18;
    uint256 internal constant REWARD_AMOUNT = 500e18;

    MockERC20 internal usds;
    MockERC20 internal spk;
    MockStakingRewards internal mockFarm;
    YoStakingRewardsAdapter internal stakingAdapter;

    function setUp() public virtual override {
        Integration_Test.setUp();

        usds = new MockERC20("USDS Stablecoin", "USDS", 18);
        spk = new MockERC20("Spark", "SPK", 18);
        mockFarm = new MockStakingRewards(IERC20(address(usds)), IERC20(address(spk)));
        stakingAdapter = new YoStakingRewardsAdapter(yieldVaultRegistry, yoRegistry);
        vm.label(address(usds), "USDS");
        vm.label(address(spk), "SPK");
        vm.label(address(mockFarm), "MockStakingRewards");
        vm.label(address(stakingAdapter), "YoStakingRewardsAdapter");

        _setFarmAllowed(users.vault, mockFarm, true);

        usds.mint(users.vault, VAULT_USDS);
        vm.prank(users.vault);
        usds.approve(address(stakingAdapter), type(uint256).max);
        spk.mint(address(mockFarm), 10 * REWARD_AMOUNT);
    }

    function _setFarmAllowed(address vault, IStakingRewards farm, bool allowed) internal {
        vm.prank(users.owner);
        yieldVaultRegistry.setAllowed(vault, address(farm), allowed);
    }

    /// @dev Stake `amount` of USDS in `mockFarm` as `users.vault`.
    function _stake(uint256 amount) internal {
        vm.prank(users.vault);
        stakingAdapter.stake(mockFarm, amount);
    }

    /// @dev The staker of `users.vault` for `mockFarm`.
    function _staker() internal view returns (address) {
        return stakingAdapter.stakerOf(mockFarm, users.vault);
    }

    /// @dev A second vault that holds USDS, approves the adapter, and has `mockFarm` allowlisted.
    function _secondVault() internal returns (address other) {
        other = makeAddr("OtherVault");
        _setFarmAllowed(other, mockFarm, true);
        usds.mint(other, VAULT_USDS);
        vm.prank(other);
        usds.approve(address(stakingAdapter), type(uint256).max);
    }
}
