// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IYoKpkAdapter } from "src/interfaces/IYoKpkAdapter.sol";

import { MockKpkShares } from "../../../mocks/MockKpkShares.sol";
import { KpkAdapter_Integration_Test } from "../../concrete/kpk-adapter/KpkAdapter.t.sol";

contract RequestSubscription_KpkAdapter_Integration_Fuzz_Test is KpkAdapter_Integration_Test {
    function testFuzz_RequestSubscription_RevertsBelowFloor(uint256 assetsIn, uint256 minSharesOut) external {
        assetsIn = bound(assetsIn, 1, 1_000_000e6);
        uint256 floor = _subscriptionFloor(assetsIn);
        minSharesOut = bound(minSharesOut, 0, floor - 1);

        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.SlippageTooLow.selector, minSharesOut, floor));
        kpkAdapter.requestSubscription(fund, asset, assetsIn, minSharesOut);
    }

    /// @dev Request at any minimum at or above the floor, then settle at a price up to 30% from the
    ///      last one. A settlement below the minimum reverts in KPK; otherwise the vault receives exactly
    ///      the shares KPK mints, and nothing stays in the adapter or the investor.
    function testFuzz_RequestSubscription_SettlesToVault(
        uint256 assetsIn,
        uint256 minSharesOut,
        uint256 settlePrice
    )
        external
    {
        assetsIn = bound(assetsIn, 1, 1_000_000e6);
        uint256 floor = _subscriptionFloor(assetsIn);
        minSharesOut = bound(minSharesOut, floor, fund.previewSubscription(assetsIn, 0, address(usdc)));
        settlePrice = bound(settlePrice, (PRICE * 7) / 10, (PRICE * 13) / 10);

        vm.prank(users.vault);
        uint256 requestId = kpkAdapter.requestSubscription(fund, asset, assetsIn, minSharesOut);
        uint256 sharesOut = fund.assetsToShares(assetsIn, settlePrice, address(usdc));
        if (sharesOut < minSharesOut) {
            vm.expectRevert(MockKpkShares.RequestPriceLowerThanOperatorPrice.selector);
            fund.processRequests(_ids(requestId), new uint256[](0), address(usdc), settlePrice);
            return;
        }
        fund.processRequests(_ids(requestId), new uint256[](0), address(usdc), settlePrice);

        assertEq(fund.balanceOf(users.vault), VAULT_SHARES + sharesOut, "vault shares");
        address investor = kpkAdapter.investorOf(users.vault);
        assertZeroBalance(address(usdc), address(kpkAdapter));
        assertZeroBalance(address(usdc), investor);
        assertZeroBalance(address(fund), investor);
        assertZeroAllowance(address(usdc), investor, address(fund));
    }
}
