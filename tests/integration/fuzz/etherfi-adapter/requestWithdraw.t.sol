// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { MockEtherFiLiquidityPool } from "../../../mocks/MockEtherFiLiquidityPool.sol";
import { EtherFiAdapter_Integration_Test } from "../../concrete/etherfi-adapter/EtherFiAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract RequestWithdraw_EtherFiAdapter_Integration_Fuzz_Test is EtherFiAdapter_Integration_Test {
    /// @dev For any eETH value from the pool minimum to 20 times the maximum, at any rate, the requests sum to
    ///      the unwrapped eETH, each is within the pool bounds, and the vault's weETH is fully consumed.
    function testFuzz_RequestWithdraw_SplitsWithinBounds(uint256 eETHValue, uint256 rate) external {
        rate = bound(rate, 0.9e18, 2e18);
        _setRate(rate);
        eETHValue = bound(eETHValue, MIN_WITHDRAW, MAX_REQUESTS * MAX_WITHDRAW);
        uint256 weETHAmount = mockEtherFiPool.sharesForAmount(eETHValue);
        _dealWeETH(users.vault, weETHAmount);
        uint256 eETHAmount = _unwrapped(weETHAmount);

        // The share rounding can take the value of a request at the minimum below the minimum.
        if (eETHAmount < MIN_WITHDRAW) {
            vm.prank(users.vault);
            vm.expectRevert(MockEtherFiLiquidityPool.InvalidWithdrawalAmount.selector);
            etherFiAdapter.requestWithdraw(weETHAmount);
            return;
        }

        vm.prank(users.vault);
        uint256[] memory ids = etherFiAdapter.requestWithdraw(weETHAmount);

        assertEq(ids.length, Math.ceilDiv(eETHAmount, MAX_WITHDRAW), "count");
        assertLe(ids.length, MAX_REQUESTS, "at most MAX_REQUESTS_PER_CALL");
        uint256 sum;
        for (uint256 i = 0; i < ids.length; ++i) {
            uint256 amount = mockEtherFiNFT.getRequest(ids[i]).amountOfEEth;
            assertGe(amount, MIN_WITHDRAW, "at least min");
            assertLe(amount, MAX_WITHDRAW, "at most max");
            assertEq(mockEtherFiNFT.ownerOf(ids[i]), users.vault, "NFT owner");
            sum += amount;
        }
        assertEq(sum, eETHAmount, "sum");
        assertEq(mockWeETH.balanceOf(users.vault), 0, "vault weETH");
        assertEq(mockWeETH.balanceOf(address(etherFiAdapter)), 0, "adapter weETH");
        assertEq(mockEETH.allowance(address(etherFiAdapter), address(mockEtherFiPool)), 0, "pool allowance");
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), ids.length, "listed");
        // Each request moves the shares of its amount rounded down, so a split can strand about 1 share per
        // request: more than the 1-2 wei of a single request.
        assertLe(mockEETH.balanceOf(address(etherFiAdapter)), 2 * ids.length, "eETH dust per request");
    }
}
