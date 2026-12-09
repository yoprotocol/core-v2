// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { KpkAdapter_Integration_Test } from "../../concrete/kpk-adapter/KpkAdapter.t.sol";

contract RequestIdsOfKpkAdapterIntegrationFuzzTest is KpkAdapter_Integration_Test {
    /// @dev A page equals the same slice of the ids that the request calls returned, for any bounds.
    function testFuzz_RequestIdsOf_PageEqualsSlice(uint8 count, uint256 offset, uint256 limit) external {
        count = uint8(bound(count, 0, 12));
        uint256[] memory made = new uint256[](count);
        for (uint256 i = 0; i < count; ++i) {
            made[i] = i % 2 == 0 ? _subscribe(users.vault, ASSETS / 100) : _redeem(users.vault, SHARES / 100);
        }

        uint256[] memory page = kpkAdapter.requestIdsOf(users.vault, fund, offset, limit);

        uint256 remaining = offset < count ? count - offset : 0;
        uint256 expected = limit < remaining ? limit : remaining;
        assertEq(kpkAdapter.requestIdCountOf(users.vault, fund), count, "count");
        assertEq(page.length, expected, "length");
        for (uint256 i = 0; i < expected; ++i) {
            assertEq(page[i], made[offset + i], "id");
        }
    }
}
