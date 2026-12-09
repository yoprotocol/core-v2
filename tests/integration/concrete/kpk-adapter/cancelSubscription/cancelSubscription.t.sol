// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IKpkShares } from "src/interfaces/external/IKpkShares.sol";

import { MockKpkShares } from "../../../../mocks/MockKpkShares.sol";
import { KpkAdapter_Integration_Test } from "../KpkAdapter.t.sol";

contract CancelSubscription_KpkAdapter_Integration_Concrete_Test is KpkAdapter_Integration_Test {
    uint256 internal requestId;

    function setUp() public override {
        KpkAdapter_Integration_Test.setUp();
        requestId = _subscribe(users.vault, ASSETS);
    }

    function test_GivenRequestBelongsToAnotherVault() external {
        // it should revert with NotAuthorized
        _setUpVault(users.alice);
        _pastTtl();
        vm.prank(users.alice);
        vm.expectRevert(MockKpkShares.NotAuthorized.selector);
        kpkAdapter.cancelSubscription(fund, requestId);
    }

    function test_GivenRequestTTLNotElapsed() external {
        // it should revert with RequestNotPastTtl
        vm.warp(block.timestamp + fund.REQUEST_TTL() - 1);
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.RequestNotPastTtl.selector);
        kpkAdapter.cancelSubscription(fund, requestId);
    }

    function test_GivenRequestNotPending() external {
        // it should revert with RequestNotPending
        _approve(requestId);
        _pastTtl();
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.RequestNotPending.selector);
        kpkAdapter.cancelSubscription(fund, requestId);
    }

    function test_GivenRequestIsARedemption() external {
        // it should revert with RequestTypeMismatch
        uint256 redemptionId = _redeem(users.vault, SHARES);
        _pastTtl();
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.RequestTypeMismatch.selector);
        kpkAdapter.cancelSubscription(fund, redemptionId);
    }

    modifier givenOwnPendingSubscriptionPastItsTTL() {
        _pastTtl();
        _;
    }

    function test_GivenFundRemovedFromTheVaultAllowlist() external givenOwnPendingSubscriptionPastItsTTL {
        vm.prank(users.owner);
        yieldVaultRegistry.setAllowed(users.vault, address(fund), false);
        uint256 vaultBefore = usdc.balanceOf(users.vault);

        vm.prank(users.vault);
        uint256 assetsReturned = kpkAdapter.cancelSubscription(fund, requestId);

        // it should still cancel and return the assets
        assertEq(uint8(_request(requestId).requestStatus), uint8(IKpkShares.RequestStatus.CANCELLED), "status");
        assertEq(assetsReturned, ASSETS, "assetsReturned");
        assertEq(usdc.balanceOf(users.vault), vaultBefore + ASSETS, "vault USDC");
    }

    function test_GivenInvestorHoldsEarlierReturnedEscrowOfTheAsset() external givenOwnPendingSubscriptionPastItsTTL {
        uint256 earlierAssets = ASSETS / 4;
        _reject(_subscribe(users.vault, earlierAssets));
        address investor = kpkAdapter.investorOf(users.vault);
        uint256 vaultBefore = usdc.balanceOf(users.vault);

        vm.prank(users.vault);
        uint256 assetsReturned = kpkAdapter.cancelSubscription(fund, requestId);

        // it should send only the assets of this request
        assertEq(assetsReturned, ASSETS, "assetsReturned");
        assertEq(usdc.balanceOf(users.vault), vaultBefore + ASSETS, "vault USDC");
        assertEq(usdc.balanceOf(investor), earlierAssets, "earlier escrow left for reclaim");
    }

    function test_GivenFundStillAllowlisted() external givenOwnPendingSubscriptionPastItsTTL {
        address investor = kpkAdapter.investorOf(users.vault);
        uint256 vaultBefore = usdc.balanceOf(users.vault);

        // it should emit AdapterAction
        vm.expectEmit(true, true, true, true, address(kpkAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(fund),
            address(usdc),
            YoAdapterBase.AdapterDirection.Withdraw,
            ASSETS
        );
        vm.prank(users.vault);
        uint256 assetsReturned = kpkAdapter.cancelSubscription(fund, requestId);

        // it should cancel the request
        assertEq(uint8(_request(requestId).requestStatus), uint8(IKpkShares.RequestStatus.CANCELLED), "status");

        // it should send the returned assets to the vault
        assertEq(usdc.balanceOf(users.vault), vaultBefore + ASSETS, "vault USDC");
        assertEq(usdc.balanceOf(address(fund)), FUND_USDC, "fund escrow");

        // it should leave zero assets in the investor
        assertZeroBalance(address(usdc), investor);

        // it should return the assets sent
        assertEq(assetsReturned, ASSETS, "assetsReturned");
    }
}
