// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { IEtherFiWithdrawRequestNFT } from "src/interfaces/external/IEtherFiWithdrawRequestNFT.sol";

import { EtherFiAdapter_Integration_Test } from "../../concrete/etherfi-adapter/EtherFiAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract ClaimWithdraw_EtherFiAdapter_Integration_Fuzz_Test is EtherFiAdapter_Integration_Test {
    /// @dev After any rebase between the request and the finalization, the claim pays
    ///      `min(amountOfEEth, shareOfEEth * frozenRate / 1e18)` as WETH: the requested eETH after a positive
    ///      rebase, and less after a negative rebase.
    function testFuzz_ClaimWithdraw_PaysFrozenValue(uint256 eETHAmount, int256 rebaseBps) external {
        eETHAmount = bound(eETHAmount, MIN_WITHDRAW + 10, MAX_WITHDRAW);
        rebaseBps = bound(rebaseBps, -5000, 5000);
        uint256 requestId = _requestOne(eETHAmount);
        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = mockEtherFiNFT.getRequest(requestId);

        uint256 pooled = mockEtherFiPool.totalPooledEther();
        mockEtherFiPool.setTotalPooledEther(uint256(int256(pooled) * (10_000 + rebaseBps) / 10_000));
        uint256 rate = _rateCeil();
        mockEtherFiNFT.finalizeRequests(requestId);
        uint256 expected = Math.min(request.amountOfEEth, Math.mulDiv(request.shareOfEEth, rate, 1e18));
        uint256 wethBefore = mockWETH.balanceOf(users.vault);

        vm.prank(users.vault);
        uint256 wethReceived = etherFiAdapter.claimWithdraw(requestId);

        assertEq(wethReceived, expected, "payout");
        assertEq(mockWETH.balanceOf(users.vault), wethBefore + expected, "vault WETH");
        if (rebaseBps > 0) {
            assertEq(wethReceived, request.amountOfEEth, "positive rebase pays the request");
        } else if (rebaseBps < 0) {
            assertLt(wethReceived, request.amountOfEEth, "negative rebase pays less");
        }
        assertEq(address(etherFiAdapter).balance, 0, "adapter ETH");
        assertEq(mockWETH.balanceOf(address(etherFiAdapter)), 0, "adapter WETH");
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 0, "listed");
    }
}
