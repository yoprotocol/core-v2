// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20Errors } from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { ReentrancyGuardTransient } from "@openzeppelin/contracts/utils/ReentrancyGuardTransient.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IKpkShares } from "src/interfaces/external/IKpkShares.sol";
import { IYoKpkAdapter } from "src/interfaces/IYoKpkAdapter.sol";

import { MockKpkShares } from "../../../../mocks/MockKpkShares.sol";
import { MockReentrantERC20 } from "../../../../mocks/MockReentrantERC20.sol";
import { KpkAdapter_Integration_Test } from "../KpkAdapter.t.sol";

contract RequestSubscriptionKpkAdapterIntegrationConcreteTest is KpkAdapter_Integration_Test {
    function test_WhenAssetsInZero() external {
        // it should revert with InvalidAmount
        vm.prank(users.vault);
        vm.expectRevert(IYoKpkAdapter.InvalidAmount.selector);
        kpkAdapter.requestSubscription(fund, asset, 0, 1);
    }

    modifier whenAssetsInNonZero() {
        _;
    }

    function test_WhenFundNotAllowlistedForTheVault() external whenAssetsInNonZero {
        // it should revert with FundNotAllowed
        uint256 minSharesOut = _subscriptionFloor(ASSETS);
        vm.prank(users.eve);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.FundNotAllowed.selector, fund));
        kpkAdapter.requestSubscription(fund, asset, ASSETS, minSharesOut);
    }

    modifier whenFundAllowlistedForTheVault() {
        _;
    }

    function test_WhenAssetNotApprovedForSubscriptions() external whenAssetsInNonZero whenFundAllowlistedForTheVault {
        // it should revert with NotAnApprovedAsset
        fund.setLastSettledPrice(address(usdt), PRICE);
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.NotAnApprovedAsset.selector);
        kpkAdapter.requestSubscription(fund, IERC20(address(usdt)), ASSETS, 1);
    }

    function test_GivenFundNeverSettledTheAsset() external whenAssetsInNonZero whenFundAllowlistedForTheVault {
        // it should revert with NoStoredPrice
        fund.setAsset(address(usdt), true, true);
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.NoStoredPrice.selector);
        kpkAdapter.requestSubscription(fund, IERC20(address(usdt)), ASSETS, 1);
    }

    function test_WhenMinSharesOutBelowTheFloor() external whenAssetsInNonZero whenFundAllowlistedForTheVault {
        // it should revert with SlippageTooLow
        uint256 floor = _subscriptionFloor(ASSETS);
        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.SlippageTooLow.selector, floor - 1, floor));
        kpkAdapter.requestSubscription(fund, asset, ASSETS, floor - 1);
    }

    modifier whenMinSharesOutAtTheFloor() {
        _;
    }

    function test_GivenVaultHasNotApprovedTheAdapterOnTheAsset()
        external
        whenAssetsInNonZero
        whenFundAllowlistedForTheVault
        whenMinSharesOutAtTheFloor
    {
        // it should revert with ERC20InsufficientAllowance
        uint256 minSharesOut = _subscriptionFloor(ASSETS);
        vm.startPrank(users.vault);
        usdc.approve(address(kpkAdapter), 0);
        vm.expectPartialRevert(IERC20Errors.ERC20InsufficientAllowance.selector);
        kpkAdapter.requestSubscription(fund, asset, ASSETS, minSharesOut);
        vm.stopPrank();
    }

    function test_WhenReenteredThroughTokenTransferHook()
        external
        whenAssetsInNonZero
        whenFundAllowlistedForTheVault
        whenMinSharesOutAtTheFloor
    {
        // it should revert with ReentrancyGuardReentrantCall
        MockReentrantERC20 rent = new MockReentrantERC20();
        fund.setAsset(address(rent), true, true);
        fund.setLastSettledPrice(address(rent), PRICE);
        rent.mint(users.vault, 1e18);
        vm.prank(users.vault);
        rent.approve(address(kpkAdapter), type(uint256).max);
        uint256 minSharesOut = _floor(fund.previewSubscription(1e18, 0, address(rent)));

        rent.arm(address(kpkAdapter), abi.encodeCall(IYoKpkAdapter.reclaim, (IERC20(address(rent)))));

        vm.prank(users.vault);
        vm.expectRevert(ReentrancyGuardTransient.ReentrancyGuardReentrantCall.selector);
        kpkAdapter.requestSubscription(fund, IERC20(address(rent)), 1e18, minSharesOut);
    }

    function test_GivenInvestorAlreadyDeployed()
        external
        whenAssetsInNonZero
        whenFundAllowlistedForTheVault
        whenMinSharesOutAtTheFloor
    {
        uint256 firstId = _subscribe(users.vault, ASSETS);
        address investor = kpkAdapter.investorOf(users.vault);
        uint256 secondId = _subscribe(users.vault, ASSETS);

        // it should reuse the investor
        assertEq(_request(firstId).investor, investor, "first investor");
        assertEq(_request(secondId).investor, investor, "second investor");
        assertEq(usdc.balanceOf(address(fund)), FUND_USDC + 2 * ASSETS, "fund escrow");
    }

    function test_GivenVaultApprovedTheAdapterOnTheAsset()
        external
        whenAssetsInNonZero
        whenFundAllowlistedForTheVault
        whenMinSharesOutAtTheFloor
    {
        address investor = kpkAdapter.investorOf(users.vault);
        assertEq(investor.code.length, 0, "investor predeployed");
        uint256 minSharesOut = _subscriptionFloor(ASSETS);
        uint256 vaultBefore = usdc.balanceOf(users.vault);

        // it should emit AdapterAction
        vm.expectEmit(true, true, true, true, address(kpkAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(fund),
            address(usdc),
            YoAdapterBase.AdapterDirection.Deposit,
            ASSETS
        );
        vm.prank(users.vault);
        uint256 requestId = kpkAdapter.requestSubscription(fund, asset, ASSETS, minSharesOut);

        // it should deploy the vault investor at investorOf
        assertGt(investor.code.length, 0, "investor not deployed");

        // it should escrow assetsIn in the fund
        assertEq(usdc.balanceOf(users.vault), vaultBefore - ASSETS, "vault USDC");
        assertEq(usdc.balanceOf(address(fund)), FUND_USDC + ASSETS, "fund escrow");

        // it should record the investor as investor and the vault as receiver
        IKpkShares.UserRequest memory request = _request(requestId);
        assertEq(uint8(request.requestType), uint8(IKpkShares.RequestType.SUBSCRIPTION), "type");
        assertEq(uint8(request.requestStatus), uint8(IKpkShares.RequestStatus.PENDING), "status");
        assertEq(request.investor, investor, "investor");
        assertEq(request.receiver, users.vault, "receiver");

        // it should record assetsIn and minSharesOut
        assertEq(request.asset, address(usdc), "asset");
        assertEq(request.assetAmount, ASSETS, "assetAmount");
        assertEq(request.sharesAmount, minSharesOut, "sharesAmount");

        // it should leave zero balance and zero allowance in the adapter and the investor
        assertZeroBalance(address(usdc), address(kpkAdapter));
        assertZeroBalance(address(usdc), investor);
        assertZeroAllowance(address(usdc), investor, address(fund));

        // it should append the request id to the vault list for the fund
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), 1, "id count");
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 0, 1)[0], requestId, "listed id");

        // it should return the request id
        assertEq(requestId, fund.requestId(), "requestId");
    }
}
