// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC721Errors } from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import { Pausable } from "@openzeppelin/contracts/utils/Pausable.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IEtherFiWithdrawRequestNFT } from "src/interfaces/external/IEtherFiWithdrawRequestNFT.sol";
import { IYoEtherFiAdapter } from "src/interfaces/IYoEtherFiAdapter.sol";

import { MockEtherFiWithdrawRequestNFT } from "../../../../mocks/MockEtherFiWithdrawRequestNFT.sol";
import { EtherFiAdapter_Integration_Test } from "../EtherFiAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract ClaimWithdraw_EtherFiAdapter_Integration_Concrete_Test is EtherFiAdapter_Integration_Test {
    uint256 internal constant AMOUNT = 10 ether;

    function test_GivenTheVaultDoesNotOwnTheRequest() external {
        // Alice holds a request that she made on the pool, and approved the adapter as a vault would.
        vm.deal(address(this), 2 ether);
        mockEtherFiPool.deposit{ value: 2 ether }(address(0));
        mockEETH.approve(address(mockEtherFiPool), 1 ether);
        uint256 requestId = mockEtherFiPool.requestWithdraw(users.alice, 1 ether);
        mockEtherFiNFT.finalizeRequests(requestId);
        vm.prank(users.alice);
        mockEtherFiNFT.setApprovalForAll(address(etherFiAdapter), true);

        // it should revert with ERC721IncorrectOwner
        vm.prank(users.vault);
        vm.expectRevert(
            abi.encodeWithSelector(IERC721Errors.ERC721IncorrectOwner.selector, users.vault, requestId, users.alice)
        );
        etherFiAdapter.claimWithdraw(requestId);
    }

    function test_GivenTheVaultRevokedTheApprovalForAll() external {
        uint256 requestId = _requestOne(AMOUNT);
        mockEtherFiNFT.finalizeRequests(requestId);
        vm.prank(users.vault);
        mockEtherFiNFT.setApprovalForAll(address(etherFiAdapter), false);

        // it should revert with ERC721InsufficientApproval
        vm.prank(users.vault);
        vm.expectRevert(
            abi.encodeWithSelector(
                IERC721Errors.ERC721InsufficientApproval.selector, address(etherFiAdapter), requestId
            )
        );
        etherFiAdapter.claimWithdraw(requestId);
    }

    function test_GivenTheRequestIsNotFinalized() external {
        uint256 requestId = _requestOne(AMOUNT);

        // it should revert with RequestNotFinalized
        vm.prank(users.vault);
        vm.expectRevert(MockEtherFiWithdrawRequestNFT.RequestNotFinalized.selector);
        etherFiAdapter.claimWithdraw(requestId);
    }

    function test_GivenTheRequestIsInvalidated() external {
        uint256 requestId = _requestOne(AMOUNT);
        mockEtherFiNFT.invalidateRequest(requestId);
        mockEtherFiNFT.finalizeRequests(requestId);

        // it should revert at the NFT pull
        vm.prank(users.vault);
        vm.expectRevert(MockEtherFiWithdrawRequestNFT.InvalidRequestNotTransferable.selector);
        etherFiAdapter.claimWithdraw(requestId);

        // it should keep the NFT and the id
        assertEq(mockEtherFiNFT.ownerOf(requestId), users.vault, "NFT owner");
        assertTrue(_isListed(users.vault, requestId), "listed");
    }

    function test_RevertGiven_EETHIsPaused() external {
        uint256 requestId = _requestOne(AMOUNT);
        mockEtherFiNFT.finalizeRequests(requestId);
        mockEETH.setPaused(true);

        // it should revert
        vm.prank(users.vault);
        vm.expectRevert(Pausable.EnforcedPause.selector, address(mockEETH));
        etherFiAdapter.claimWithdraw(requestId);
    }

    function test_GivenAThirdPartyClaimedTheRequest() external {
        uint256 requestId = _requestOne(AMOUNT);
        uint256 payout = _payout(requestId, _rateCeil());
        mockEtherFiNFT.finalizeRequests(requestId);
        uint256 vaultEthBefore = users.vault.balance;

        // it should pay raw ETH to the vault
        vm.prank(users.eve);
        mockEtherFiNFT.claimWithdraw(requestId);
        assertEq(users.vault.balance, vaultEthBefore + payout, "vault ETH");
        assertEq(mockEtherFiNFT.getRequest(requestId).shareOfEEth, 0, "request deleted");

        // it should revert on a claim through the adapter
        vm.prank(users.vault);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, requestId));
        etherFiAdapter.claimWithdraw(requestId);

        // it should keep the id until a prune removes it
        assertTrue(_isListed(users.vault, requestId), "listed after the third-party claim");
        vm.prank(users.eve);
        assertEq(etherFiAdapter.pruneRequestIds(users.vault, _ids(requestId)), 1, "removed");
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 0, "count");
    }

    function test_GivenANegativeRebaseBeforeTheFinalization() external {
        uint256 requestId = _requestOne(AMOUNT);
        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = mockEtherFiNFT.getRequest(requestId);
        // A 5% negative rebase between the request and the finalization.
        mockEtherFiPool.setTotalPooledEther((mockEtherFiPool.totalPooledEther() * 95) / 100);
        uint256 rate = _rateCeil();
        mockEtherFiNFT.finalizeRequests(requestId);
        uint256 wethBefore = mockWETH.balanceOf(users.vault);

        vm.prank(users.vault);
        uint256 wethReceived = etherFiAdapter.claimWithdraw(requestId);

        // it should pay the frozen rate value of the shares, below the requested eETH
        uint256 frozenValue = (uint256(request.shareOfEEth) * rate) / 1e18;
        assertLt(frozenValue, request.amountOfEEth, "frozen value below the request");
        assertEq(wethReceived, frozenValue, "wethReceived");
        assertEq(mockWETH.balanceOf(users.vault), wethBefore + frozenValue, "vault WETH");
    }

    function test_GivenTheRequestIsFinalized() external {
        uint256 requestId = _requestOne(AMOUNT);
        uint256 payout = _payout(requestId, _rateCeil());
        mockEtherFiNFT.finalizeRequests(requestId);
        uint256 wethBefore = mockWETH.balanceOf(users.vault);

        // it should emit WithdrawClaimed and AdapterAction
        vm.expectEmit(address(etherFiAdapter));
        emit IYoEtherFiAdapter.WithdrawClaimed(users.vault, requestId, payout);
        vm.expectEmit(address(etherFiAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(mockEtherFiNFT),
            address(mockWETH),
            YoAdapterBase.AdapterDirection.Withdraw,
            payout
        );
        vm.prank(users.vault);
        uint256 wethReceived = etherFiAdapter.claimWithdraw(requestId);

        // it should send the payout as WETH to the vault
        assertEq(wethReceived, payout, "wethReceived");
        assertEq(mockWETH.balanceOf(users.vault), wethBefore + payout, "vault WETH");

        // it should burn the NFT
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, requestId));
        mockEtherFiNFT.ownerOf(requestId);
        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = mockEtherFiNFT.getRequest(requestId);
        assertEq(request.amountOfEEth, 0, "request deleted");

        // it should remove the id from the list
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 0, "count");

        // it should leave zero ETH and zero WETH in the adapter
        assertEq(address(etherFiAdapter).balance, 0, "adapter ETH");
        assertEq(mockWETH.balanceOf(address(etherFiAdapter)), 0, "adapter WETH");
    }

    function test_WhenETHComesFromAnotherSender() external {
        vm.deal(users.eve, 1 ether);

        // it should revert with UnexpectedETH
        vm.prank(users.eve);
        vm.expectRevert(abi.encodeWithSelector(IYoEtherFiAdapter.UnexpectedETH.selector, users.eve));
        (bool reverted,) = address(etherFiAdapter).call{ value: 1 ether }("");
        assertTrue(reverted, "expectRevert: call did not revert");
    }
}
