// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { KpkAdapter_Integration_Test } from "../../concrete/kpk-adapter/KpkAdapter.t.sol";

contract Reclaim_KpkAdapter_Integration_Fuzz_Test is KpkAdapter_Integration_Test {
    /// @dev Two vaults' requests are rejected in one batch; each reclaim returns only that vault's
    ///      escrow, in either order.
    function testFuzz_Reclaim_IsolatesVaults(
        uint256 vaultAssets,
        uint256 aliceAssets,
        uint256 vaultShares,
        bool aliceFirst
    )
        external
    {
        _setUpVault(users.alice);
        vaultAssets = bound(vaultAssets, 1, ASSETS * 10);
        aliceAssets = bound(aliceAssets, 1, ASSETS * 10);
        vaultShares = bound(vaultShares, 1e18, VAULT_SHARES);

        uint256[] memory rejectIds = new uint256[](3);
        rejectIds[0] = _subscribe(users.vault, vaultAssets);
        rejectIds[1] = _subscribe(users.alice, aliceAssets);
        rejectIds[2] = _redeem(users.vault, vaultShares);
        fund.processRequests(new uint256[](0), rejectIds, address(usdc), PRICE);

        uint256 vaultUsdcBefore = usdc.balanceOf(users.vault);
        uint256 aliceUsdcBefore = usdc.balanceOf(users.alice);
        if (aliceFirst) {
            vm.prank(users.alice);
            kpkAdapter.reclaim(asset);
        }
        vm.startPrank(users.vault);
        kpkAdapter.reclaim(asset);
        kpkAdapter.reclaim(IERC20(address(fund)));
        vm.stopPrank();
        if (!aliceFirst) {
            vm.prank(users.alice);
            kpkAdapter.reclaim(asset);
        }

        assertEq(usdc.balanceOf(users.vault), vaultUsdcBefore + vaultAssets, "vault USDC");
        assertEq(usdc.balanceOf(users.alice), aliceUsdcBefore + aliceAssets, "alice USDC");
        assertEq(fund.balanceOf(users.vault), VAULT_SHARES, "vault shares");
        assertZeroBalance(address(usdc), kpkAdapter.investorOf(users.vault));
        assertZeroBalance(address(usdc), kpkAdapter.investorOf(users.alice));
    }
}
