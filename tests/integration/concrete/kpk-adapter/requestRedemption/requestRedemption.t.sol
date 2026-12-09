// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20Errors } from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IKpkShares } from "src/interfaces/external/IKpkShares.sol";
import { IYoKpkAdapter } from "src/interfaces/IYoKpkAdapter.sol";

import { MockKpkShares } from "../../../../mocks/MockKpkShares.sol";
import { KpkAdapter_Integration_Test } from "../KpkAdapter.t.sol";

contract RequestRedemptionKpkAdapterIntegrationConcreteTest is KpkAdapter_Integration_Test {
    /// @dev 1% redemption fee.
    uint256 internal constant FEE_BPS = 100;

    function test_WhenSharesInZero() external {
        // it should revert with InvalidAmount
        vm.prank(users.vault);
        vm.expectRevert(IYoKpkAdapter.InvalidAmount.selector);
        kpkAdapter.requestRedemption(fund, asset, 0, 1);
    }

    modifier whenSharesInNonZero() {
        _;
    }

    function test_WhenFundNotAllowlistedForTheVault() external whenSharesInNonZero {
        // it should revert with FundNotAllowed
        uint256 minAssetsOut = _redemptionFloor(SHARES);
        vm.prank(users.eve);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.FundNotAllowed.selector, fund));
        kpkAdapter.requestRedemption(fund, asset, SHARES, minAssetsOut);
    }

    modifier whenFundAllowlistedForTheVault() {
        _;
    }

    function test_WhenAssetNotApprovedForRedemptions() external whenSharesInNonZero whenFundAllowlistedForTheVault {
        // it should revert with UnredeemableAsset
        fund.setAsset(address(usdt), true, false);
        fund.setLastSettledPrice(address(usdt), PRICE);
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.UnredeemableAsset.selector);
        kpkAdapter.requestRedemption(fund, IERC20(address(usdt)), SHARES, 1);
    }

    function test_GivenFundNeverSettledTheAsset() external whenSharesInNonZero whenFundAllowlistedForTheVault {
        // it should revert with NoStoredPrice
        fund.setAsset(address(usdt), true, true);
        vm.prank(users.vault);
        vm.expectRevert(MockKpkShares.NoStoredPrice.selector);
        kpkAdapter.requestRedemption(fund, IERC20(address(usdt)), SHARES, 1);
    }

    function test_WhenMinAssetsOutBelowTheFloor() external whenSharesInNonZero whenFundAllowlistedForTheVault {
        // it should revert with SlippageTooLow
        uint256 floor = _redemptionFloor(SHARES);
        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.SlippageTooLow.selector, floor - 1, floor));
        kpkAdapter.requestRedemption(fund, asset, SHARES, floor - 1);
    }

    modifier givenFundChargesARedemptionFee() {
        fund.setRedemptionFeeRate(FEE_BPS);
        _;
    }

    function test_WhenMinAssetsOutBelowTheFloorNetOfTheFee()
        external
        whenSharesInNonZero
        whenFundAllowlistedForTheVault
        givenFundChargesARedemptionFee
    {
        // it should revert with SlippageTooLow
        uint256 floor = _redemptionFloor(SHARES);
        uint256 grossFloor = _floor(fund.sharesToAssets(SHARES, PRICE, address(usdc)));
        assertLt(floor, grossFloor, "fee not netted");

        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.SlippageTooLow.selector, floor - 1, floor));
        kpkAdapter.requestRedemption(fund, asset, SHARES, floor - 1);
    }

    function test_WhenMinAssetsOutAtTheFloorNetOfTheFee()
        external
        whenSharesInNonZero
        whenFundAllowlistedForTheVault
        givenFundChargesARedemptionFee
    {
        // it should request
        uint256 requestId = _redeem(users.vault, SHARES);
        assertEq(_request(requestId).assetAmount, _redemptionFloor(SHARES), "minAssetsOut");
        assertEq(uint8(_request(requestId).requestStatus), uint8(IKpkShares.RequestStatus.PENDING), "status");
    }

    modifier whenMinAssetsOutAtTheFloor() {
        _;
    }

    function test_GivenVaultHasNotApprovedTheAdapterOnTheFundShares()
        external
        whenSharesInNonZero
        whenFundAllowlistedForTheVault
        whenMinAssetsOutAtTheFloor
    {
        // it should revert with ERC20InsufficientAllowance
        uint256 minAssetsOut = _redemptionFloor(SHARES);
        vm.startPrank(users.vault);
        fund.approve(address(kpkAdapter), 0);
        vm.expectPartialRevert(IERC20Errors.ERC20InsufficientAllowance.selector);
        kpkAdapter.requestRedemption(fund, asset, SHARES, minAssetsOut);
        vm.stopPrank();
    }

    function test_GivenVaultApprovedTheAdapterOnTheFundShares()
        external
        whenSharesInNonZero
        whenFundAllowlistedForTheVault
        whenMinAssetsOutAtTheFloor
    {
        address investor = kpkAdapter.investorOf(users.vault);
        uint256 minAssetsOut = _redemptionFloor(SHARES);

        // it should emit AdapterAction
        vm.expectEmit(true, true, true, true, address(kpkAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(fund),
            address(fund),
            YoAdapterBase.AdapterDirection.Deposit,
            SHARES
        );
        vm.prank(users.vault);
        uint256 requestId = kpkAdapter.requestRedemption(fund, asset, SHARES, minAssetsOut);

        // it should escrow sharesIn in the fund
        assertEq(fund.balanceOf(users.vault), VAULT_SHARES - SHARES, "vault shares");
        assertEq(fund.balanceOf(address(fund)), SHARES, "fund escrow");

        // it should record the investor as investor and the vault as receiver
        IKpkShares.UserRequest memory request = _request(requestId);
        assertEq(uint8(request.requestType), uint8(IKpkShares.RequestType.REDEMPTION), "type");
        assertEq(uint8(request.requestStatus), uint8(IKpkShares.RequestStatus.PENDING), "status");
        assertEq(request.investor, investor, "investor");
        assertEq(request.receiver, users.vault, "receiver");

        // it should record sharesIn and minAssetsOut
        assertEq(request.asset, address(usdc), "asset");
        assertEq(request.sharesAmount, SHARES, "sharesAmount");
        assertEq(request.assetAmount, minAssetsOut, "assetAmount");

        // it should leave zero shares in the adapter and the investor
        assertZeroBalance(address(fund), address(kpkAdapter));
        assertZeroBalance(address(fund), investor);

        // it should append the request id to the vault list for the fund
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), 1, "id count");
        assertEq(kpkAdapter.requestIdsOf(users.vault, fund, 0, 1)[0], requestId, "listed id");

        // it should return the request id
        assertEq(requestId, fund.requestId(), "requestId");
    }
}
