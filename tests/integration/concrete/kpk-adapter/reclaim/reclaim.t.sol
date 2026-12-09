// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IYoKpkAdapter } from "src/interfaces/IYoKpkAdapter.sol";

import { KpkAdapter_Integration_Test } from "../KpkAdapter.t.sol";

contract Reclaim_KpkAdapter_Integration_Concrete_Test is KpkAdapter_Integration_Test {
    function test_GivenInvestorHoldsNoneOfTheToken() external {
        // it should revert with NothingToReclaim
        _subscribe(users.vault, ASSETS);
        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.NothingToReclaim.selector, asset));
        kpkAdapter.reclaim(asset);
    }

    modifier givenInvestorHoldsTheToken() {
        _;
    }

    function test_GivenKPKRejectedASubscription() external givenInvestorHoldsTheToken {
        _reject(_subscribe(users.vault, ASSETS));
        address investor = kpkAdapter.investorOf(users.vault);
        assertEq(usdc.balanceOf(investor), ASSETS, "escrow not returned to investor");
        uint256 vaultBefore = usdc.balanceOf(users.vault);

        // it should emit AdapterAction
        vm.expectEmit(true, true, true, true, address(kpkAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            investor,
            address(usdc),
            YoAdapterBase.AdapterDirection.Withdraw,
            ASSETS
        );
        vm.prank(users.vault);
        uint256 amount = kpkAdapter.reclaim(asset);

        // it should send the returned assets to the vault
        assertEq(usdc.balanceOf(users.vault), vaultBefore + ASSETS, "vault USDC");

        // it should leave zero assets in the investor
        assertZeroBalance(address(usdc), investor);

        // it should return the amount sent
        assertEq(amount, ASSETS, "amount");
    }

    function test_GivenKPKExpiredARedemption() external givenInvestorHoldsTheToken {
        uint256 requestId = _redeem(users.vault, SHARES);
        // An approval after `expiryAt` auto-rejects the request.
        vm.warp(_request(requestId).expiryAt + 1);
        _approve(requestId);

        vm.prank(users.vault);
        uint256 amount = kpkAdapter.reclaim(IERC20(address(fund)));

        // it should send the returned shares to the vault
        assertEq(amount, SHARES, "amount");
        assertEq(fund.balanceOf(users.vault), VAULT_SHARES, "vault shares");
        assertZeroBalance(address(fund), kpkAdapter.investorOf(users.vault));
    }

    function test_GivenTokenSentToTheInvestorAddressBeforeDeployment() external givenInvestorHoldsTheToken {
        address investor = kpkAdapter.investorOf(users.vault);
        usdc.mint(investor, ASSETS);
        uint256 vaultBefore = usdc.balanceOf(users.vault);

        vm.prank(users.vault);
        uint256 amount = kpkAdapter.reclaim(asset);

        // it should deploy the investor and send the token to the vault
        assertGt(investor.code.length, 0, "investor not deployed");
        assertEq(amount, ASSETS, "amount");
        assertEq(usdc.balanceOf(users.vault), vaultBefore + ASSETS, "vault USDC");
    }

    function test_GivenTwoVaultsHoldReturnedEscrow() external givenInvestorHoldsTheToken {
        _setUpVault(users.alice);
        uint256 aliceAssets = ASSETS / 4;
        _reject(_subscribe(users.vault, ASSETS));
        _reject(_subscribe(users.alice, aliceAssets));
        uint256 vaultBefore = usdc.balanceOf(users.vault);
        uint256 aliceBefore = usdc.balanceOf(users.alice);

        vm.prank(users.alice);
        uint256 aliceAmount = kpkAdapter.reclaim(asset);
        vm.prank(users.vault);
        uint256 vaultAmount = kpkAdapter.reclaim(asset);

        // it should send each vault only its own escrow
        assertEq(aliceAmount, aliceAssets, "alice amount");
        assertEq(vaultAmount, ASSETS, "vault amount");
        assertEq(usdc.balanceOf(users.alice), aliceBefore + aliceAssets, "alice USDC");
        assertEq(usdc.balanceOf(users.vault), vaultBefore + ASSETS, "vault USDC");
    }
}
