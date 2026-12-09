// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20Errors } from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { Pausable } from "@openzeppelin/contracts/utils/Pausable.sol";

import { IEtherFiWithdrawRequestNFT } from "src/interfaces/external/IEtherFiWithdrawRequestNFT.sol";
import { IYoEtherFiAdapter } from "src/interfaces/IYoEtherFiAdapter.sol";

import { MockEtherFiLiquidityPool } from "../../../../mocks/MockEtherFiLiquidityPool.sol";
import { EtherFiAdapter_Integration_Test } from "../EtherFiAdapter.t.sol";

/// @dev The boundary tests set the pool rate to 1:1, so that a weETH amount unwraps to the same eETH amount
///      and the exact pool bounds are reachable. The other tests keep the default rate of 10/9.
// solhint-disable-next-line contract-name-capwords
contract RequestWithdraw_EtherFiAdapter_Integration_Concrete_Test is EtherFiAdapter_Integration_Test {
    uint256 internal constant AMOUNT = 10 ether;

    function test_WhenWeETHAmountZero() external {
        // it should revert with InvalidAmount
        vm.prank(users.vault);
        vm.expectRevert(IYoEtherFiAdapter.InvalidAmount.selector);
        etherFiAdapter.requestWithdraw(0);
    }

    function test_RevertGiven_TheVaultHasNotApprovedTheAdapterOnWeETH() external {
        _dealWeETH(users.vault, AMOUNT);
        vm.prank(users.vault);
        mockWeETH.approve(address(etherFiAdapter), 0);

        // it should revert
        vm.prank(users.vault);
        vm.expectPartialRevert(IERC20Errors.ERC20InsufficientAllowance.selector);
        etherFiAdapter.requestWithdraw(AMOUNT);
    }

    function test_RevertGiven_ThePoolIsPaused() external {
        _dealWeETH(users.vault, AMOUNT);
        mockEtherFiPool.setPaused(true);

        // it should revert
        vm.prank(users.vault);
        vm.expectRevert(Pausable.EnforcedPause.selector, address(mockEtherFiPool));
        etherFiAdapter.requestWithdraw(AMOUNT);
        assertEq(mockWeETH.balanceOf(users.vault), AMOUNT, "vault weETH");
    }

    function test_RevertGiven_TheNFTIsPaused() external {
        _dealWeETH(users.vault, AMOUNT);
        mockEtherFiNFT.setPaused(true);

        // it should revert
        vm.prank(users.vault);
        vm.expectRevert(Pausable.EnforcedPause.selector, address(mockEtherFiNFT));
        etherFiAdapter.requestWithdraw(AMOUNT);
        assertEq(mockWeETH.balanceOf(users.vault), AMOUNT, "vault weETH");
    }

    function test_WhenTheEETHValueIs1WeiBelowThePoolMinimum() external {
        _setRate(1e18);
        uint256 weETHAmount = MIN_WITHDRAW - 1;
        _dealWeETH(users.vault, weETHAmount);
        assertEq(_unwrapped(weETHAmount), MIN_WITHDRAW - 1, "eETH value");

        // it should revert with InvalidWithdrawalAmount
        vm.prank(users.vault);
        vm.expectRevert(MockEtherFiLiquidityPool.InvalidWithdrawalAmount.selector);
        etherFiAdapter.requestWithdraw(weETHAmount);

        // it should keep the weETH of the vault
        assertEq(mockWeETH.balanceOf(users.vault), weETHAmount, "vault weETH");
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 0, "listed");
    }

    function test_WhenTheEETHValueEqualsThePoolMinimum() external {
        _setRate(1e18);

        // it should make one request
        uint256[] memory ids = _request(MIN_WITHDRAW);
        assertEq(ids.length, 1, "requests");
        assertEq(mockEtherFiNFT.getRequest(ids[0]).amountOfEEth, MIN_WITHDRAW, "amount");
    }

    function test_WhenTheEETHValueIsWithinThePoolBounds() external {
        _dealWeETH(users.vault, AMOUNT);
        uint256 eETHAmount = _unwrapped(AMOUNT);
        uint256 eETHShares = mockEtherFiPool.sharesForAmount(eETHAmount);
        uint256 expectedId = mockEtherFiNFT.nextRequestId();

        // it should emit WithdrawRequested with the amount and the shares of the request
        vm.expectEmit(address(etherFiAdapter));
        emit IYoEtherFiAdapter.WithdrawRequested(users.vault, expectedId, eETHAmount, eETHShares);
        vm.prank(users.vault);
        uint256[] memory ids = etherFiAdapter.requestWithdraw(AMOUNT);

        // it should return the id
        assertEq(ids.length, 1, "requests");
        assertEq(ids[0], expectedId, "id");
        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = mockEtherFiNFT.getRequest(expectedId);
        assertEq(request.amountOfEEth, eETHAmount, "amountOfEEth");
        assertEq(request.shareOfEEth, eETHShares, "shareOfEEth");
        assertTrue(request.isValid, "isValid");

        // it should mint one NFT to the vault
        assertEq(mockEtherFiNFT.ownerOf(expectedId), users.vault, "NFT owner");
        assertEq(mockEtherFiNFT.balanceOf(users.vault), 1, "NFT balance");

        // it should record the id with the block timestamp
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 1, "count");
        (uint256[] memory listed, uint256[] memory requestedAt) = etherFiAdapter.requestIdsOf(users.vault, 0, 10);
        assertEq(listed[0], expectedId, "listed id");
        assertEq(requestedAt[0], block.timestamp, "requestedAt");

        // it should pull and unwrap the weETH
        assertEq(mockWeETH.balanceOf(users.vault), 0, "vault weETH");
        assertEq(mockWeETH.balanceOf(address(etherFiAdapter)), 0, "adapter weETH");
        assertLe(mockEETH.balanceOf(address(etherFiAdapter)), 2, "adapter eETH dust");

        // it should leave a zero eETH allowance to the pool
        assertEq(mockEETH.allowance(address(etherFiAdapter), address(mockEtherFiPool)), 0, "pool allowance");
    }

    function test_WhenTheEETHValueEqualsThePoolMaximum() external {
        _setRate(1e18);

        // it should make one request
        uint256[] memory ids = _request(MAX_WITHDRAW);
        assertEq(ids.length, 1, "requests");
        assertEq(mockEtherFiNFT.getRequest(ids[0]).amountOfEEth, MAX_WITHDRAW, "amount");
    }

    function test_WhenTheEETHValueIs1WeiAboveThePoolMaximum() external {
        _setRate(1e18);

        // it should make two requests that differ by at most 1 wei
        uint256[] memory ids = _request(MAX_WITHDRAW + 1);
        assertEq(ids.length, 2, "requests");
        assertEq(mockEtherFiNFT.getRequest(ids[0]).amountOfEEth, MAX_WITHDRAW / 2 + 1, "first");
        assertEq(mockEtherFiNFT.getRequest(ids[1]).amountOfEEth, MAX_WITHDRAW / 2, "second");
    }

    function test_WhenTheEETHValueIsAboveThePoolMaximum() external {
        uint256 weETHAmount = mockEtherFiPool.sharesForAmount(4500 ether);
        _dealWeETH(users.vault, weETHAmount);
        uint256 eETHAmount = _unwrapped(weETHAmount);
        uint256 count = Math.ceilDiv(eETHAmount, MAX_WITHDRAW);
        uint256 chunk = Math.ceilDiv(eETHAmount, count);
        uint256 lastChunk = eETHAmount - chunk * (count - 1);
        assertLt(lastChunk, chunk, "the last chunk is the remainder");

        // it should emit WithdrawRequested for each request with its amount and shares
        uint256 firstId = mockEtherFiNFT.nextRequestId();
        for (uint256 i = 0; i < count; ++i) {
            uint256 expectedAmount = i + 1 < count ? chunk : lastChunk;
            vm.expectEmit(address(etherFiAdapter));
            emit IYoEtherFiAdapter.WithdrawRequested(
                users.vault,
                firstId + i,
                expectedAmount,
                mockEtherFiPool.sharesForAmount(expectedAmount)
            );
        }
        vm.prank(users.vault);
        uint256[] memory ids = etherFiAdapter.requestWithdraw(weETHAmount);

        // it should make the smallest number of requests that are each at most the maximum
        assertEq(count, 5, "count");
        assertEq(ids.length, count, "requests");

        // it should make chunks of the eETH divided by the count, rounded up
        uint256 sum;
        for (uint256 i = 0; i < count; ++i) {
            uint256 amount = mockEtherFiNFT.getRequest(ids[i]).amountOfEEth;
            assertEq(ids[i], firstId + i, "id");
            assertEq(amount, i + 1 < count ? chunk : lastChunk, "chunk");
            assertEq(mockEtherFiNFT.getRequest(ids[i]).shareOfEEth, mockEtherFiPool.sharesForAmount(amount), "shares");
            assertLe(amount, MAX_WITHDRAW, "at most max");
            assertGe(amount, MIN_WITHDRAW, "at least min");
            assertEq(mockEtherFiNFT.ownerOf(ids[i]), users.vault, "NFT owner");
            sum += amount;
        }

        // it should request all the unwrapped eETH
        assertEq(sum, eETHAmount, "sum");
        assertEq(mockWeETH.balanceOf(users.vault), 0, "vault weETH");
        _assertListed(users.vault, ids);
    }

    function test_WhenTheSplitNeedsTheMaximumNumberOfRequests() external {
        _setRate(1e18);

        // it should make 20 requests
        uint256[] memory ids = _request(MAX_REQUESTS * MAX_WITHDRAW);
        assertEq(ids.length, MAX_REQUESTS, "requests");
        for (uint256 i = 0; i < ids.length; ++i) {
            assertEq(mockEtherFiNFT.getRequest(ids[i]).amountOfEEth, MAX_WITHDRAW, "amount");
        }
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), MAX_REQUESTS, "listed");
    }

    function test_WhenTheSplitNeedsMoreThanTheMaximumNumberOfRequests() external {
        _setRate(1e18);
        uint256 weETHAmount = MAX_REQUESTS * MAX_WITHDRAW + 1;
        _dealWeETH(users.vault, weETHAmount);

        // it should revert with TooManyRequests
        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IYoEtherFiAdapter.TooManyRequests.selector, 21, MAX_REQUESTS));
        etherFiAdapter.requestWithdraw(weETHAmount);
        assertEq(mockWeETH.balanceOf(users.vault), weETHAmount, "vault weETH");
    }

    function test_GivenThePoolMaximumChanged() external {
        _setRate(1e18);
        mockEtherFiPool.setMaxWithdrawAmount(100 ether);

        // it should split at the new maximum
        uint256[] memory ids = _request(250 ether);
        assertEq(ids.length, 3, "requests");
        uint256 chunk = Math.ceilDiv(250 ether, 3);
        assertEq(mockEtherFiNFT.getRequest(ids[0]).amountOfEEth, chunk, "first");
        assertEq(mockEtherFiNFT.getRequest(ids[1]).amountOfEEth, chunk, "second");
        assertEq(mockEtherFiNFT.getRequest(ids[2]).amountOfEEth, 250 ether - 2 * chunk, "third");
    }
}
