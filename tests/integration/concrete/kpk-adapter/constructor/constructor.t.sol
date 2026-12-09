// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { YoKpkAdapter } from "src/adapters/kpk/YoKpkAdapter.sol";
import { IYoRegistry } from "src/interfaces/IYoRegistry.sol";

import { KpkAdapter_Integration_Test } from "../KpkAdapter.t.sol";

contract Constructor_KpkAdapter_Integration_Concrete_Test is KpkAdapter_Integration_Test {
    function test_WhenYoRegistryZero() external {
        // it should revert with ZeroRegistry
        uint256 maxSlippageBps = defaults.MAX_SLIPPAGE_BPS();
        vm.expectRevert(YoAdapterBase.ZeroRegistry.selector);
        new YoKpkAdapter(yieldVaultRegistry, maxSlippageBps, IYoRegistry(address(0)));
    }

    function test_WhenYoRegistryNonZero() external {
        YoKpkAdapter adapter = new YoKpkAdapter(yieldVaultRegistry, defaults.MAX_SLIPPAGE_BPS(), yoRegistry);

        // it should set the immutables
        assertEq(address(adapter.registry()), address(yieldVaultRegistry), "registry");
        assertEq(adapter.maxSlippageBps(), defaults.MAX_SLIPPAGE_BPS(), "maxSlippageBps");
        assertEq(address(adapter.yoRegistry()), address(yoRegistry), "yoRegistry");
    }
}
