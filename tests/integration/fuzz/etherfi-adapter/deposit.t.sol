// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { EtherFiAdapter_Integration_Test } from "../../concrete/etherfi-adapter/EtherFiAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract Deposit_EtherFiAdapter_Integration_Fuzz_Test is EtherFiAdapter_Integration_Test {
    /// @dev Any deposit at any rate sends the vault the weETH of the minted eETH, worth the deposit less a few
    ///      wei, and leaves the adapter with no ETH, WETH, weETH or allowance and at most 2 wei of eETH.
    function testFuzz_Deposit(uint256 amount, uint256 rate) external {
        amount = bound(amount, 1 gwei, 100_000 ether);
        rate = bound(rate, 0.9e18, 2e18);
        _setRate(rate);
        _dealWETH(users.vault, amount);
        uint256 shares = mockEtherFiPool.sharesForAmount(amount);

        vm.prank(users.vault);
        uint256 weETHReceived = etherFiAdapter.deposit(amount);

        uint256 expected = mockEtherFiPool.sharesForAmount(mockEtherFiPool.amountForShare(shares));
        assertEq(weETHReceived, expected, "weETHReceived");
        assertEq(mockWeETH.balanceOf(users.vault), expected, "vault weETH");
        assertEq(mockWETH.balanceOf(users.vault), 0, "vault WETH");
        uint256 value = mockEtherFiPool.amountForShare(expected);
        assertLe(value, amount, "value at most the deposit");
        assertApproxEqAbs(value, amount, 8, "value of the deposit");

        assertEq(address(etherFiAdapter).balance, 0, "adapter ETH");
        assertEq(mockWETH.balanceOf(address(etherFiAdapter)), 0, "adapter WETH");
        assertEq(mockWeETH.balanceOf(address(etherFiAdapter)), 0, "adapter weETH");
        assertEq(mockEETH.allowance(address(etherFiAdapter), address(mockWeETH)), 0, "eETH allowance");
        assertLe(mockEETH.balanceOf(address(etherFiAdapter)), 2, "adapter eETH dust");
    }
}
