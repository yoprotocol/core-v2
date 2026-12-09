// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.34 <0.9.0;

import { console2 } from "forge-std/src/console2.sol";

import { YoKpkAdapter } from "../src/adapters/kpk/YoKpkAdapter.sol";
import { IYoERC4626VaultRegistry } from "../src/interfaces/IYoERC4626VaultRegistry.sol";
import { IYoRegistry } from "../src/interfaces/IYoRegistry.sol";

import { BaseScript } from "./Base.s.sol";

/// @notice Deploys the immutable {YoKpkAdapter}. One adapter serves every KPK fund on the chain: the
///         per-vault fund allowlist is the shared `YoERC4626VaultRegistry` (from {Deploy_V3_Stack}).
///
///         Per-vault {YoKpkInvestor} contracts are NOT deployed here — the adapter deploys them
///         lazily (CREATE2, salt = vault) on each vault's first call.
///
///         Post-deploy operational steps (multisig, per vault and fund):
///           - `YoERC4626VaultRegistry.setAllowed(vault, fund, true)`.
///           - `approvalRegistry.setApproval(vault, asset, adapter, cap)` then
///             `vault.approveToken(asset, adapter, cap)` per subscription asset.
///           - `approvalRegistry.setApproval(vault, fund, adapter, cap)` then
///             `vault.approveToken(fund, adapter, cap)` for redemptions.
///           - Grant the operator the adapter selectors on the vault's authority.
///
///         Required env vars:
///           - YO_REGISTRY:                live YoRegistry proxy on the target chain (adapter `rescue` auth).
///           - YO_ERC4626_VAULT_REGISTRY:  deployed YoERC4626VaultRegistry on this chain.
///         Optional env vars:
///           - KPK_MAX_SLIPPAGE_BPS: request floor in bps. Defaults to {getKpkMaxSlippageBps}.
///           - ETH_FROM, MNEMONIC:   broadcaster key (see {BaseScript}).
contract Deploy_KpkAdapter is BaseScript {
    error RegistryNotDeployed(uint256 chainId, address registry);

    /// @notice Deploy the adapter with the versioned CREATE2 `SALT`.
    function run() public broadcast returns (YoKpkAdapter adapter) {
        IYoRegistry yoRegistry = IYoRegistry(getYoRegistry());

        address registry = vm.envAddress("YO_ERC4626_VAULT_REGISTRY");
        if (registry.code.length == 0) {
            revert RegistryNotDeployed(chainId, registry);
        }
        uint256 maxSlippageBps = vm.envOr({ name: "KPK_MAX_SLIPPAGE_BPS", defaultValue: getKpkMaxSlippageBps() });

        adapter = new YoKpkAdapter{ salt: SALT }(IYoERC4626VaultRegistry(registry), maxSlippageBps, yoRegistry);

        _log(adapter, address(yoRegistry));
    }

    function _log(YoKpkAdapter adapter, address yoRegistry) internal view {
        console2.log("=== YO KPK Adapter Deployed ===");
        console2.log("Chain ID:                       ", chainId);
        console2.log("Version:                        ", YO_VERSION);
        console2.log("Salt:                           ");
        console2.logBytes32(SALT);
        console2.log("");
        console2.log("YoKpkAdapter:                   ", address(adapter));
        console2.log("YoERC4626VaultRegistry:         ", address(adapter.registry()));
        console2.log("Max slippage (bps):             ", adapter.maxSlippageBps());
        console2.log("YoRegistry (existing):          ", yoRegistry);
    }
}
