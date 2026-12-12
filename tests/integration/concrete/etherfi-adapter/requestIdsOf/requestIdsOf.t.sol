// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { EtherFiAdapter_Integration_Test } from "../EtherFiAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract RequestIdsOf_EtherFiAdapter_Integration_Concrete_Test is EtherFiAdapter_Integration_Test {
    uint256 internal constant AMOUNT = 10 ether;

    function test_GivenTheVaultMadeNoRequest() external view {
        // it should return a zero count and empty arrays
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 0, "count");
        (uint256[] memory ids, uint256[] memory requestedAt) = etherFiAdapter.requestIdsOf(users.vault, 0, 10);
        assertEq(ids.length, 0, "ids");
        assertEq(requestedAt.length, 0, "requestedAt");
        (ids, requestedAt) = etherFiAdapter.requestIdsOf(users.eve, 5, type(uint256).max);
        assertEq(ids.length + requestedAt.length, 0, "any vault");
    }

    function test_GivenTwoVaultsMadeRequests() external {
        // Alice is a second vault with the same approvals.
        vm.startPrank(users.alice);
        mockWeETH.approve(address(etherFiAdapter), type(uint256).max);
        mockEtherFiNFT.setApprovalForAll(address(etherFiAdapter), true);
        vm.stopPrank();

        uint256 firstAt = block.timestamp;
        uint256 first = _requestOne(AMOUNT);
        uint256 aliceWeETH = mockEtherFiPool.sharesForAmount(AMOUNT);
        _dealWeETH(users.alice, aliceWeETH);
        vm.prank(users.alice);
        uint256 aliceId = etherFiAdapter.requestWithdraw(aliceWeETH)[0];
        vm.warp(block.timestamp + 1 days);
        uint256 second = _requestOne(AMOUNT);

        // it should list every id of the vault with its request time
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 2, "vault count");
        (uint256[] memory ids, uint256[] memory requestedAt) = etherFiAdapter.requestIdsOf(users.vault, 0, 10);
        assertEq(ids.length, 2, "vault ids");
        assertEq(ids[0], first, "first");
        assertEq(ids[1], second, "second");
        assertEq(requestedAt[0], firstAt, "first requestedAt");
        assertEq(requestedAt[1], firstAt + 1 days, "second requestedAt");

        // it should keep one list per vault
        (ids, requestedAt) = etherFiAdapter.requestIdsOf(users.alice, 0, 10);
        assertEq(ids.length, 1, "alice ids");
        assertEq(ids[0], aliceId, "alice id");
        assertEq(requestedAt[0], firstAt, "alice requestedAt");
    }

    function test_GivenARequestClaimedThroughTheAdapter() external {
        (uint256[] memory made, uint256[] memory madeAt) = _makeFive();
        mockEtherFiNFT.finalizeRequests(made[1]);
        vm.prank(users.vault);
        etherFiAdapter.claimWithdraw(made[1]);

        // it should drop the id and keep the other ids
        assertFalse(_isListed(users.vault, made[1]), "claimed id");
        uint256[] memory kept = new uint256[](4);
        (kept[0], kept[1], kept[2], kept[3]) = (made[0], made[2], made[3], made[4]);
        _assertListed(users.vault, kept);
        (uint256[] memory ids, uint256[] memory requestedAt) =
            etherFiAdapter.requestIdsOf(users.vault, 0, type(uint256).max);
        for (uint256 i = 0; i < ids.length; ++i) {
            assertEq(requestedAt[i], madeAt[ids[i] - made[0]], "requestedAt");
        }
    }

    function test_WhenOffsetAtOrPastTheCount() external {
        _makeFive();

        // it should return empty arrays
        _assertEmpty(5, 10);
        _assertEmpty(6, 1);
        _assertEmpty(type(uint256).max, type(uint256).max);
    }

    function test_WhenLimitZero() external {
        _makeFive();

        // it should return empty arrays
        _assertEmpty(0, 0);
        _assertEmpty(4, 0);
    }

    function test_WhenLimitPastTheEnd() external {
        (uint256[] memory made, uint256[] memory madeAt) = _makeFive();

        // it should return the ids up to the end
        (uint256[] memory ids, uint256[] memory requestedAt) = etherFiAdapter.requestIdsOf(users.vault, 3, 10);
        assertEq(ids.length, 2, "tail length");
        assertEq(ids[0], made[3], "tail first");
        assertEq(ids[1], made[4], "tail second");
        assertEq(requestedAt[1], madeAt[4], "tail requestedAt");
        (ids, requestedAt) = etherFiAdapter.requestIdsOf(users.vault, 0, type(uint256).max);
        assertEq(ids.length, 5, "all length");
        for (uint256 i = 0; i < 5; ++i) {
            assertEq(ids[i], made[i], "all id");
            assertEq(requestedAt[i], madeAt[i], "all requestedAt");
        }
    }

    function test_WhenPageInsideTheList() external {
        (uint256[] memory made, uint256[] memory madeAt) = _makeFive();

        // it should return limit ids from offset
        (uint256[] memory ids, uint256[] memory requestedAt) = etherFiAdapter.requestIdsOf(users.vault, 1, 2);
        assertEq(ids.length, 2, "length");
        assertEq(ids[0], made[1], "first");
        assertEq(ids[1], made[2], "second");
        assertEq(requestedAt[0], madeAt[1], "first requestedAt");
        assertEq(requestedAt[1], madeAt[2], "second requestedAt");
        (ids, requestedAt) = etherFiAdapter.requestIdsOf(users.vault, 4, 1);
        assertEq(ids.length, 1, "last length");
        assertEq(ids[0], made[4], "last");
        assertEq(requestedAt[0], madeAt[4], "last requestedAt");
    }

    /// @dev Five requests of the vault, one hour apart. Their ids are consecutive.
    function _makeFive() private returns (uint256[] memory made, uint256[] memory madeAt) {
        made = new uint256[](5);
        madeAt = new uint256[](5);
        for (uint256 i = 0; i < 5; ++i) {
            vm.warp(block.timestamp + 1 hours);
            madeAt[i] = block.timestamp;
            made[i] = _requestOne(AMOUNT);
        }
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 5, "count");
    }

    function _assertEmpty(uint256 offset, uint256 limit) private view {
        (uint256[] memory ids, uint256[] memory requestedAt) = etherFiAdapter.requestIdsOf(users.vault, offset, limit);
        assertEq(ids.length, 0, "ids");
        assertEq(requestedAt.length, 0, "requestedAt");
    }
}
