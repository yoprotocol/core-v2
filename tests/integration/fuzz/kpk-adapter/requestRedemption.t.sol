// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IYoKpkAdapter } from "src/interfaces/IYoKpkAdapter.sol";

import { KpkAdapter_Integration_Test } from "../../concrete/kpk-adapter/KpkAdapter.t.sol";

contract RequestRedemption_KpkAdapter_Integration_Fuzz_Test is KpkAdapter_Integration_Test {
    function testFuzz_RequestRedemption_RevertsBelowFloor(
        uint256 sharesIn,
        uint256 minAssetsOut,
        uint256 feeBps
    )
        external
    {
        sharesIn = bound(sharesIn, 1e18, VAULT_SHARES);
        fund.setRedemptionFeeRate(bound(feeBps, 0, 2000));
        uint256 floor = _redemptionFloor(sharesIn);
        minAssetsOut = bound(minAssetsOut, 0, floor - 1);

        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.SlippageTooLow.selector, minAssetsOut, floor));
        kpkAdapter.requestRedemption(fund, asset, sharesIn, minAssetsOut);
    }

    /// @dev Request at the floor under any redemption fee, then settle at the last price: the vault
    ///      receives the fund's net-of-fee preview, the fee receiver the fee shares, and nothing stays
    ///      in the adapter or the investor.
    function testFuzz_RequestRedemption_SettlesToVault(uint256 sharesIn, uint256 feeBps) external {
        sharesIn = bound(sharesIn, 1e18, VAULT_SHARES);
        feeBps = bound(feeBps, 0, 2000);
        fund.setRedemptionFeeRate(feeBps);
        uint256 expectedAssets = fund.previewRedemption(sharesIn, 0, address(usdc));
        uint256 vaultBefore = usdc.balanceOf(users.vault);

        _approve(_redeem(users.vault, sharesIn));

        assertEq(usdc.balanceOf(users.vault), vaultBefore + expectedAssets, "vault USDC");
        assertEq(fund.balanceOf(users.vault), VAULT_SHARES - sharesIn, "vault shares");
        assertEq(fund.balanceOf(feeReceiver), (sharesIn * feeBps) / defaults.BPS_DENOMINATOR(), "fee shares");
        address investor = kpkAdapter.investorOf(users.vault);
        assertZeroBalance(address(fund), address(kpkAdapter));
        assertZeroBalance(address(fund), investor);
        assertZeroBalance(address(usdc), investor);
    }
}
