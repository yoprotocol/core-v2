// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IYoEtherFiAdapter } from "src/interfaces/IYoEtherFiAdapter.sol";

import { EtherFiAdapter_Integration_Test } from "../EtherFiAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract PruneRequestIds_EtherFiAdapter_Integration_Concrete_Test is EtherFiAdapter_Integration_Test {
    uint256 internal constant AMOUNT = 10 ether;

    function test_GivenARequestClaimedByAThirdParty() external {
        uint256 requestId = _requestOne(AMOUNT);
        _claimByThirdParty(requestId);

        // it should emit RequestIdPruned
        vm.expectEmit(address(etherFiAdapter));
        emit IYoEtherFiAdapter.RequestIdPruned(users.vault, requestId);
        // it should remove the id for any caller
        vm.prank(users.eve);
        assertEq(etherFiAdapter.pruneRequestIds(users.vault, _ids(requestId)), 1, "removed");
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 0, "count");
    }

    function test_GivenTheVaultTransferredTheNFTAway() external {
        uint256 requestId = _requestOne(AMOUNT);
        vm.prank(users.vault);
        mockEtherFiNFT.transferFrom(users.vault, users.alice, requestId);

        // it should emit RequestIdPruned
        vm.expectEmit(address(etherFiAdapter));
        emit IYoEtherFiAdapter.RequestIdPruned(users.vault, requestId);
        // it should remove the id
        vm.prank(users.eve);
        assertEq(etherFiAdapter.pruneRequestIds(users.vault, _ids(requestId)), 1, "removed");
        assertFalse(_isListed(users.vault, requestId), "listed");
    }

    function test_GivenALiveRequest() external {
        uint256 requestId = _requestOne(AMOUNT);

        // it should keep the id
        vm.recordLogs();
        vm.prank(users.eve);
        assertEq(etherFiAdapter.pruneRequestIds(users.vault, _ids(requestId)), 0, "removed");
        // it should emit no event
        assertEq(vm.getRecordedLogs().length, 0, "logs");
        assertTrue(_isListed(users.vault, requestId), "listed");
    }

    function test_GivenAnIdThatIsNotInTheList() external {
        uint256 live = _requestOne(AMOUNT);
        // Alice owns a request that she made on the pool; id 999 does not exist.
        vm.deal(address(this), 2 ether);
        mockEtherFiPool.deposit{ value: 2 ether }(address(0));
        mockEETH.approve(address(mockEtherFiPool), 1 ether);
        uint256 foreign = mockEtherFiPool.requestWithdraw(users.alice, 1 ether);

        // it should skip the id
        vm.prank(users.eve);
        assertEq(etherFiAdapter.pruneRequestIds(users.vault, _ids(foreign, 999)), 0, "removed");
        _assertListed(users.vault, _ids(live));
    }

    function test_GivenAMixOfIds() external {
        uint256 claimed = _requestOne(AMOUNT);
        uint256 transferred = _requestOne(AMOUNT);
        uint256 live = _requestOne(AMOUNT);
        _claimByThirdParty(claimed);
        vm.prank(users.vault);
        mockEtherFiNFT.transferFrom(users.vault, users.alice, transferred);

        uint256[] memory ids = new uint256[](5);
        ids[0] = claimed;
        ids[1] = live;
        ids[2] = transferred;
        ids[3] = claimed;
        ids[4] = 999;

        // it should emit RequestIdPruned one time for each id removed
        vm.expectEmit(address(etherFiAdapter));
        emit IYoEtherFiAdapter.RequestIdPruned(users.vault, claimed);
        vm.expectEmit(address(etherFiAdapter));
        emit IYoEtherFiAdapter.RequestIdPruned(users.vault, transferred);
        // it should return the number of ids removed
        vm.prank(users.eve);
        assertEq(etherFiAdapter.pruneRequestIds(users.vault, ids), 2, "removed");
        _assertListed(users.vault, _ids(live));
    }

    /// @dev Finalize `requestId` and let a third party claim it, which pays the vault raw ETH.
    function _claimByThirdParty(uint256 requestId) private {
        mockEtherFiNFT.finalizeRequests(requestId);
        vm.prank(users.eve);
        mockEtherFiNFT.claimWithdraw(requestId);
    }
}
