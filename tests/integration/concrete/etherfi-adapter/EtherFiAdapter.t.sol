// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";

import { IEtherFiWithdrawRequestNFT } from "src/interfaces/external/IEtherFiWithdrawRequestNFT.sol";

import { Integration_Test } from "../../Integration.t.sol";

/// @notice Shared helpers for `YoEtherFiAdapter` tests. The pool starts at 10/9 ETH per eETH share (see
///         {MockEtherFiLiquidityPool}), so the share math rounds as on mainnet. `users.vault` approves the
///         adapter on WETH and weETH and for the WithdrawRequestNFT in {Integration_Test}.
// solhint-disable-next-line contract-name-capwords
abstract contract EtherFiAdapter_Integration_Test is Integration_Test {
    uint256 internal constant MIN_WITHDRAW = 0.001 ether;
    uint256 internal constant MAX_WITHDRAW = 1000 ether;
    uint256 internal constant MAX_REQUESTS = 20;

    /// @dev Give `to` exactly `amount` of WETH.
    function _dealWETH(address to, uint256 amount) internal {
        vm.deal(address(this), amount);
        mockWETH.deposit{ value: amount }();
        mockWETH.transfer(to, amount);
    }

    /// @dev Give `to` exactly `weETHAmount` of weETH, minted through the pool and weETH as a user would.
    ///      The test contract keeps the excess.
    function _dealWeETH(address to, uint256 weETHAmount) internal {
        uint256 ethIn = mockEtherFiPool.amountForShare(weETHAmount + 2) + 1 gwei;
        vm.deal(address(this), ethIn);
        mockEtherFiPool.deposit{ value: ethIn }(address(0));
        uint256 eETHBalance = mockEETH.balanceOf(address(this));
        mockEETH.approve(address(mockWeETH), eETHBalance);
        mockWeETH.wrap(eETHBalance);
        mockWeETH.transfer(to, weETHAmount);
    }

    /// @dev Give `to` eETH with a value of about `amount` (a few wei less).
    function _dealEETH(address to, uint256 amount) internal {
        vm.deal(address(this), amount + 1 gwei);
        mockEtherFiPool.deposit{ value: amount + 1 gwei }(address(0));
        mockEETH.transfer(to, amount);
    }

    /// @dev Set the pool rate to `rate` ETH per 1e18 eETH shares (a rebase).
    function _setRate(uint256 rate) internal {
        mockEtherFiPool.setTotalPooledEther(Math.mulDiv(mockEETH.totalShares(), rate, 1e18));
    }

    /// @dev eETH that an adapter with no eETH receives when it unwraps `weETHAmount`: weETH sends
    ///      `amountForShare(weETHAmount)`, which moves `sharesForAmount` of it, rounded down twice.
    function _unwrapped(uint256 weETHAmount) internal view returns (uint256) {
        return
            mockEtherFiPool.amountForShare(mockEtherFiPool.sharesForAmount(mockEtherFiPool.amountForShare(weETHAmount)));
    }

    /// @dev Give the vault `weETHAmount` of weETH and request a withdrawal of all of it.
    function _request(uint256 weETHAmount) internal returns (uint256[] memory ids) {
        _dealWeETH(users.vault, weETHAmount);
        vm.prank(users.vault);
        ids = etherFiAdapter.requestWithdraw(weETHAmount);
    }

    /// @dev A request of `eETHAmount` eETH (at most the pool maximum) for the vault.
    function _requestOne(uint256 eETHAmount) internal returns (uint256 requestId) {
        requestId = _request(mockEtherFiPool.sharesForAmount(eETHAmount))[0];
    }

    /// @dev ETH value of 1e18 shares, rounded up: the rate that `finalizeRequests` freezes now.
    function _rateCeil() internal view returns (uint256) {
        return Math.mulDiv(1e18, mockEtherFiPool.totalPooledEther(), mockEETH.totalShares(), Math.Rounding.Ceil);
    }

    /// @dev `min(amountOfEEth, shareOfEEth * rate / 1e18)`: the claim payout at the frozen `rate`.
    function _payout(uint256 requestId, uint256 rate) internal view returns (uint256) {
        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = mockEtherFiNFT.getRequest(requestId);
        return Math.min(request.amountOfEEth, Math.mulDiv(request.shareOfEEth, rate, 1e18));
    }

    /// @dev Assert that the request id list of `vault` holds exactly `expected`, in any order.
    function _assertListed(address vault, uint256[] memory expected) internal view {
        assertEq(etherFiAdapter.requestIdCountOf(vault), expected.length, "listed count");
        (uint256[] memory ids,) = etherFiAdapter.requestIdsOf(vault, 0, type(uint256).max);
        for (uint256 i = 0; i < expected.length; ++i) {
            bool found;
            for (uint256 j = 0; j < ids.length; ++j) {
                found = found || ids[j] == expected[i];
            }
            assertTrue(found, "listed id");
        }
    }

    function _isListed(address vault, uint256 requestId) internal view returns (bool listed) {
        (uint256[] memory ids,) = etherFiAdapter.requestIdsOf(vault, 0, type(uint256).max);
        for (uint256 i = 0; i < ids.length; ++i) {
            listed = listed || ids[i] == requestId;
        }
    }

    function _ids(uint256 a) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](1);
        ids[0] = a;
    }

    function _ids(uint256 a, uint256 b) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](2);
        ids[0] = a;
        ids[1] = b;
    }
}
