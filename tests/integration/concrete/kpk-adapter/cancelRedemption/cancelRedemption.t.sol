// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IKpkShares } from "src/interfaces/external/IKpkShares.sol";

import { MockKpkShares } from "../../../../mocks/MockKpkShares.sol";
import { KpkAdapter_Integration_Test } from "../KpkAdapter.t.sol";

contract CancelRedemption_KpkAdapter_Integration_Concrete_Test is KpkAdapter_Integration_Test {
    uint256 internal requestId;

    function setUp() public override {
        KpkAdapter_Integration_Test.setUp();
        requestId = _redeem(users.vault, SHARES);
    }

    function test_GivenRequestBelongsToAnotherVault() external {
        // it should revert with NotAuthorized
        _setUpVault(users.alice);
        _pastTtl();
        vm.prank(users.alice);
        vm.expectRevert(MockKpkShares.NotAuthorized.selector);
        kpkAdapter.cancelRedemption(fund, requestId);
    }

    function test_GivenRequestTTLNotElapsed() external {
        // it should revert with RequestNotPastTtl
        vm.warp(block.timestamp + fund.REQUEST_TTL() - 1);
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.RequestNotPastTtl.selector);
        kpkAdapter.cancelRedemption(fund, requestId);
    }

    function test_GivenRequestNotPending() external {
        // it should revert with RequestNotPending
        _reject(requestId);
        _pastTtl();
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.RequestNotPending.selector);
        kpkAdapter.cancelRedemption(fund, requestId);
    }

    function test_GivenRequestIsASubscription() external {
        // it should revert with RequestTypeMismatch
        uint256 subscriptionId = _subscribe(users.vault, ASSETS);
        _pastTtl();
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.RequestTypeMismatch.selector);
        kpkAdapter.cancelRedemption(fund, subscriptionId);
    }

    modifier givenOwnPendingRedemptionPastItsTTL() {
        _pastTtl();
        _;
    }

    function test_GivenFundRemovedFromTheVaultAllowlist() external givenOwnPendingRedemptionPastItsTTL {
        vm.prank(users.owner);
        yieldVaultRegistry.setAllowed(users.vault, address(fund), false);

        vm.prank(users.vault);
        uint256 sharesReturned = kpkAdapter.cancelRedemption(fund, requestId);

        // it should still cancel and return the shares
        assertEq(uint8(_request(requestId).requestStatus), uint8(IKpkShares.RequestStatus.CANCELLED), "status");
        assertEq(sharesReturned, SHARES, "sharesReturned");
        assertEq(fund.balanceOf(users.vault), VAULT_SHARES, "vault shares");
    }

    function test_GivenInvestorHoldsEarlierReturnedEscrowOfTheShares() external givenOwnPendingRedemptionPastItsTTL {
        uint256 earlierShares = SHARES / 4;
        _reject(_redeem(users.vault, earlierShares));
        address investor = kpkAdapter.investorOf(users.vault);

        vm.prank(users.vault);
        uint256 sharesReturned = kpkAdapter.cancelRedemption(fund, requestId);

        // it should send only the shares of this request
        assertEq(sharesReturned, SHARES, "sharesReturned");
        assertEq(fund.balanceOf(users.vault), VAULT_SHARES - earlierShares, "vault shares");
        assertEq(fund.balanceOf(investor), earlierShares, "earlier escrow left for reclaim");
    }

    function test_GivenFundStillAllowlisted() external givenOwnPendingRedemptionPastItsTTL {
        address investor = kpkAdapter.investorOf(users.vault);

        // it should emit AdapterAction
        vm.expectEmit(true, true, true, true, address(kpkAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(fund),
            address(fund),
            YoAdapterBase.AdapterDirection.Withdraw,
            SHARES
        );
        vm.prank(users.vault);
        uint256 sharesReturned = kpkAdapter.cancelRedemption(fund, requestId);

        // it should cancel the request
        assertEq(uint8(_request(requestId).requestStatus), uint8(IKpkShares.RequestStatus.CANCELLED), "status");

        // it should send the returned shares to the vault
        assertEq(fund.balanceOf(users.vault), VAULT_SHARES, "vault shares");
        assertZeroBalance(address(fund), address(fund));

        // it should leave zero shares in the investor
        assertZeroBalance(address(fund), investor);

        // it should return the shares sent
        assertEq(sharesReturned, SHARES, "sharesReturned");
    }
}
