// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { YoKpkInvestor } from "src/adapters/kpk/YoKpkInvestor.sol";

import { KpkAdapter_Integration_Test } from "../KpkAdapter.t.sol";

contract InvestorOf_KpkAdapter_Integration_Concrete_Test is KpkAdapter_Integration_Test {
    function test_ShouldBeDistinctPerVault() external view {
        // it should be distinct per vault
        assertNotEq(kpkAdapter.investorOf(users.vault), kpkAdapter.investorOf(users.alice), "investors collide");
    }

    function test_ShouldMatchTheAddressTheFirstCallDeploys() external {
        // it should match the address the first call deploys
        address predicted = kpkAdapter.investorOf(users.vault);
        uint256 requestId = _subscribe(users.vault, ASSETS);
        assertEq(_request(requestId).investor, predicted, "investor");
        assertEq(YoKpkInvestor(predicted).adapter(), address(kpkAdapter), "adapter");
    }

    function test_WhenCallerOfTheInvestorNotTheAdapter() external {
        // it should revert with CallerNotAdapter
        _reject(_subscribe(users.vault, ASSETS));
        YoKpkInvestor investor = YoKpkInvestor(kpkAdapter.investorOf(users.vault));

        vm.startPrank(users.eve);
        vm.expectRevert(YoKpkInvestor.CallerNotAdapter.selector);
        investor.transferOut(asset, users.eve, ASSETS);
        vm.expectRevert(YoKpkInvestor.CallerNotAdapter.selector);
        investor.requestSubscription(fund, asset, ASSETS, 1, users.eve);
        vm.expectRevert(YoKpkInvestor.CallerNotAdapter.selector);
        investor.requestRedemption(fund, asset, 1, 1, users.eve);
        vm.expectRevert(YoKpkInvestor.CallerNotAdapter.selector);
        investor.cancelSubscription(fund, 1);
        vm.expectRevert(YoKpkInvestor.CallerNotAdapter.selector);
        investor.cancelRedemption(fund, 1);
        vm.stopPrank();

        // A registered vault cannot reach another vault's escrow through `rescue` either: the
        // adapter holds none of it.
        vm.prank(users.vault);
        assertEq(kpkAdapter.rescue(asset), 0, "adapter held escrow");
        assertEq(usdc.balanceOf(address(investor)), ASSETS, "investor escrow");
    }
}
