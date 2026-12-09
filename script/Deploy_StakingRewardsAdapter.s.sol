// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.34 <0.9.0;

import { console2 } from "forge-std/src/console2.sol";

import { YoStakingRewardsAdapter } from "../src/adapters/stakingrewards/YoStakingRewardsAdapter.sol";
import { IYoERC4626VaultRegistry } from "../src/interfaces/IYoERC4626VaultRegistry.sol";
import { IYoRegistry } from "../src/interfaces/IYoRegistry.sol";

import { BaseScript } from "./Base.s.sol";

/// @notice Deploys the immutable {YoStakingRewardsAdapter} for Sky `StakingRewards` farms. It reuses
///         the live {YoERC4626VaultRegistry} as the per-vault farm allowlist. The adapter binds no
///         farm: each call names the farm, and the registry decides which farms a vault can stake in.
///         The Sky farms are on Ethereum.
///
///         Per-(vault, farm) {YoStakingRewardsStaker} shims are NOT deployed here — the adapter
///         deploys them lazily (CREATE2, salt = `keccak256(abi.encode(vault))`) on each vault's first
///         `stake` in a farm. Read a shim address from `adapter.stakerOf`; do not compute it off chain.
///
///         Post-deploy operational steps (multisig, per vault):
///           - `YoERC4626VaultRegistry.setAllowed(vault, farm, true)` for each farm. An allowlisted farm
///             has custody of everything the vault stakes in it, so allowlist only an official Sky
///             farm, and check all of these on chain first:
///               - the address is in Sky's published farm list, and its verified source is the Sky
///                 `StakingRewards` (not a proxy, payouts to `msg.sender` only);
///               - `stakingToken()` is the intended token (USDS) and `rewardsToken()` is the intended
///                 reward token;
///               - `owner()` is the Sky pause proxy (0xBE8E3e3618f7474F8cB1d074A26afFef007E98FB), and
///                 `rewardsDistribution()` is a Sky contract. A copy of the same source with another
///                 owner or distributor can lock the staked tokens for good (see `IStakingRewards`).
///             Do not allowlist the legacy farm 0x10ab606B067C9C461d8893c47C7512472E19e2Ce: it has no
///             rewards token, so `claim` always reverts.
///           - Residual trust: Sky governance (the pause proxy, behind a 48 h delay) can lock or take
///             the staked USDS, through the farm's reward rate or through USDS itself, which is
///             upgradeable. The adapter cannot remove this risk.
///           - `approvalRegistry.setApproval(vault, stakingToken, adapter, cap)` then
///             `vault.approveToken(stakingToken, adapter, cap)` — the stake path only.
///           - Grant the operator the adapter selectors `stake`, `withdraw` and `withdrawAll` on the
///             vault's authority, and grant the harvester `claim` only. `reclaim` is a recovery path:
///             grant it to the role that sends the manual Safe transaction. Never grant a role access
///             to a farm or to a shim.
///           - Pool registry: one `YoPoolRegistry` pool per farm, venue kind 9 (`stakingRewards`),
///             `venueKey` = the farm address. `Configure_Pool` builds the batch with the allowlist
///             leg. Keep a delisted farm `EXIT_ONLY` while it holds a position.
///           - NAV: the position is in the shim. Read `adapter.stakedOf(farm, vault)`, not
///             `farm.balanceOf(vault)`. Take the (vault, farm) pairs from the adapter's `StakerDeployed`
///             events, not from the allowlist: a farm removed from the allowlist can still hold a
///             position. Use only events that the adapter address emitted. Unclaimed rewards are
///             `farm.earned(adapter.stakerOf(farm, vault))`; the farm does not guarantee that it holds
///             them, so do not count them at par before the claim.
///           - Do not put `claim` in the same `manage` batch as `withdraw` / `withdrawAll`: `claim`
///             reverts when the farm cannot pay rewards, and the batch would revert with it.
///
///         Required env vars:
///           - YO_REGISTRY:                live YoRegistry proxy on the target chain (adapter `rescue` auth).
///           - YO_ERC4626_VAULT_REGISTRY:  deployed YoERC4626VaultRegistry on this chain. The adapter
///                                         trusts it for every stake and cannot change it.
///         Optional env vars:
///           - ETH_FROM, MNEMONIC:         broadcaster key (see {BaseScript}).
contract DeployStakingRewardsAdapter is BaseScript {
    error RegistryNotDeployed(uint256 chainId, address registry);

    function run() public broadcast returns (YoStakingRewardsAdapter adapter) {
        IYoRegistry yoRegistry = IYoRegistry(getYoRegistry());

        address registry = vm.envAddress("YO_ERC4626_VAULT_REGISTRY");
        if (registry.code.length == 0) {
            revert RegistryNotDeployed(chainId, registry);
        }

        adapter = new YoStakingRewardsAdapter{ salt: SALT }(IYoERC4626VaultRegistry(registry), yoRegistry);

        _log(adapter);
    }

    function _log(YoStakingRewardsAdapter adapter) internal view {
        console2.log("=== YO StakingRewards Adapter Deployed ===");
        console2.log("Chain ID:                ", chainId);
        console2.log("Version:                 ", YO_VERSION);
        console2.log("Salt:                    ");
        console2.logBytes32(SALT);
        console2.log("");
        console2.log("YoStakingRewardsAdapter: ", address(adapter));
        console2.log("YoERC4626VaultRegistry:  ", address(adapter.registry()));
        console2.log("YoRegistry (existing):   ", address(adapter.yoRegistry()));
    }
}
