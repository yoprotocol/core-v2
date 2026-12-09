// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { IKpkShares } from "src/interfaces/external/IKpkShares.sol";
import { IYoKpkAdapter } from "src/interfaces/IYoKpkAdapter.sol";

import { MockKpkShares } from "../../../../mocks/MockKpkShares.sol";
import { KpkAdapter_Integration_Test } from "../KpkAdapter.t.sol";

contract RequestIdsOfKpkAdapterIntegrationConcreteTest is KpkAdapter_Integration_Test {
    function test_GivenVaultMadeNoRequest() external view {
        // it should return a zero count and an empty page
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), 0, "count");
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 0, 10).length, 0, "page");
        assertEq(kpkAdapter.requestIdsOf(users.eve, IKpkShares(users.eve), 5, type(uint256).max).length, 0, "any");
    }

    function test_GivenVaultMadeSubscriptionAndRedemptionRequests() external {
        // A request of another vault takes fund id 2, so the vault's ids are not contiguous.
        _setUpVault(users.alice);
        uint256 first = _subscribe(users.vault, ASSETS);
        _subscribe(users.alice, ASSETS);
        uint256 second = _redeem(users.vault, SHARES);
        uint256 third = _subscribe(users.vault, ASSETS);

        // it should list every id in creation order
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), 3, "count");
        uint256[] memory ids = kpkAdapter.requestIdsOf(users.vault, fund, 0, 3);
        assertEq(ids.length, 3, "length");
        assertEq(ids[0], first, "first");
        assertEq(ids[1], second, "second");
        assertEq(ids[2], third, "third");
        assertEq(first, 1, "first id");
        assertEq(second, 3, "second id");
        assertEq(third, 4, "third id");
        for (uint256 i = 0; i < ids.length; ++i) {
            assertEq(_request(ids[i]).investor, kpkAdapter.investorOf(users.vault), "investor");
        }
    }

    function test_GivenTwoVaultsAndTwoFunds() external {
        MockKpkShares otherFund = new MockKpkShares(feeReceiver);
        otherFund.setAsset(address(usdc), true, true);
        otherFund.setLastSettledPrice(address(usdc), PRICE);
        vm.prank(users.owner);
        yieldVaultRegistry.setAllowed(users.vault, address(otherFund), true);
        _setUpVault(users.alice);

        uint256 vaultId = _subscribe(users.vault, ASSETS);
        uint256 aliceFirst = _subscribe(users.alice, ASSETS);
        uint256 aliceSecond = _redeem(users.alice, SHARES);
        uint256 minSharesOut = _floor(otherFund.previewSubscription(ASSETS, 0, address(usdc)));
        vm.prank(users.vault);
        uint256 otherId = kpkAdapter.requestSubscription(otherFund, asset, ASSETS, minSharesOut);

        // it should keep one list per vault and fund
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), 1, "vault count");
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 0, 10)[0], vaultId, "vault id");
        assertEq(kpkAdapter.requestIdCountOf(users.vault, otherFund), 1, "vault other count");
        assertEq(kpkAdapter.requestIdsOf(users.vault, otherFund, 0, 10)[0], otherId, "vault other id");
        uint256[] memory aliceIds = kpkAdapter.requestIdsOf(users.alice, fund, 0, 10);
        assertEq(aliceIds.length, 2, "alice count");
        assertEq(aliceIds[0], aliceFirst, "alice first");
        assertEq(aliceIds[1], aliceSecond, "alice second");
        assertEq(kpkAdapter.requestIdCountOf(users.alice, otherFund), 0, "alice other count");
    }

    function test_GivenARequestSettledOrCancelled() external {
        uint256 approved = _subscribe(users.vault, ASSETS);
        uint256 rejected = _subscribe(users.vault, ASSETS);
        uint256 cancelled = _subscribe(users.vault, ASSETS);
        _approve(approved);
        _reject(rejected);
        _pastTtl();
        vm.prank(users.vault);
        kpkAdapter.cancelSubscription(fund, cancelled);

        // it should keep the id
        uint256[] memory ids = kpkAdapter.requestIdsOf(users.vault, fund, 0, 10);
        assertEq(ids.length, 3, "length");
        assertEq(ids[0], approved, "approved");
        assertEq(ids[1], rejected, "rejected");
        assertEq(ids[2], cancelled, "cancelled");
    }

    function test_GivenAnotherInvestorRequestsWithTheVaultAsReceiver() external {
        uint256 own = _subscribe(users.vault, ASSETS);
        usdc.mint(users.eve, ASSETS);
        vm.startPrank(users.eve);
        usdc.approve(address(fund), ASSETS);
        uint256 foreign = fund.requestSubscription(ASSETS, 1, address(usdc), users.vault);
        vm.stopPrank();

        // it should not list the id
        assertEq(_request(foreign).receiver, users.vault, "receiver");
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), 1, "count");
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 0, 10)[0], own, "own id");
    }

    function test_GivenARequestReverts() external {
        uint256 floor = _subscriptionFloor(ASSETS);
        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.SlippageTooLow.selector, floor - 1, floor));
        kpkAdapter.requestSubscription(fund, asset, ASSETS, floor - 1);

        // A redemption that the fund refuses.
        fund.setLastSettledPrice(address(usdt), PRICE);
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.UnredeemableAsset.selector);
        kpkAdapter.requestRedemption(fund, IERC20(address(usdt)), SHARES, 1);

        // it should not list an id
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), 0, "count");
        assertEq(fund.requestId(), 0, "fund requests");
    }

    function test_GivenTheFundDisallowedAfterARequest() external {
        uint256 requestId = _subscribe(users.vault, ASSETS);
        vm.prank(users.owner);
        yieldVaultRegistry.setAllowed(users.vault, address(fund), false);
        _pastTtl();

        // it should keep the id and let the vault cancel it
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 0, 1)[0], requestId, "listed id");
        vm.prank(users.vault);
        assertEq(kpkAdapter.cancelSubscription(fund, requestId), ASSETS, "returned");
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), 1, "count");
    }

    function test_WhenOffsetAtOrPastTheCount() external {
        _makeFive();

        // it should return an empty page
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 5, 10).length, 0, "at the count");
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 6, 1).length, 0, "past the count");
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, type(uint256).max, type(uint256).max).length, 0, "max");
    }

    function test_WhenLimitZero() external {
        _makeFive();

        // it should return an empty page
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 0, 0).length, 0, "from the start");
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 4, 0).length, 0, "from the last");
    }

    function test_WhenLimitPastTheEnd() external {
        uint256[] memory made = _makeFive();

        // it should return the ids up to the end
        uint256[] memory tail = kpkAdapter.requestIdsOf(users.vault, fund, 3, 10);
        assertEq(tail.length, 2, "tail length");
        assertEq(tail[0], made[3], "tail first");
        assertEq(tail[1], made[4], "tail second");
        uint256[] memory all = kpkAdapter.requestIdsOf(users.vault, fund, 0, type(uint256).max);
        assertEq(all.length, 5, "all length");
        for (uint256 i = 0; i < 5; ++i) {
            assertEq(all[i], made[i], "all id");
        }
    }

    function test_WhenPageInsideTheList() external {
        uint256[] memory made = _makeFive();

        // it should return limit ids from offset
        uint256[] memory page = kpkAdapter.requestIdsOf(users.vault, fund, 1, 2);
        assertEq(page.length, 2, "length");
        assertEq(page[0], made[1], "first");
        assertEq(page[1], made[2], "second");
        uint256[] memory last = kpkAdapter.requestIdsOf(users.vault, fund, 4, 1);
        assertEq(last.length, 1, "last length");
        assertEq(last[0], made[4], "last");
    }

    /// @dev Five requests of `users.vault`: subscriptions and redemptions in turn.
    function _makeFive() private returns (uint256[] memory made) {
        made = new uint256[](5);
        for (uint256 i = 0; i < 5; ++i) {
            made[i] = i % 2 == 0 ? _subscribe(users.vault, ASSETS / 10) : _redeem(users.vault, SHARES / 10);
        }
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), 5, "count");
    }
}
