// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { EtherFiAdapter_Integration_Test } from "../../concrete/etherfi-adapter/EtherFiAdapter.t.sol";

/// @notice Pre-existing ETH, WETH, weETH and eETH dust at the adapter must not block deposit, requestWithdraw
///         or claimWithdraw, and a call must not consume it beyond 1-2 wei of eETH share rounding.
// solhint-disable-next-line contract-name-capwords
contract DustDoS_EtherFiAdapter_Integration_Fuzz_Test is EtherFiAdapter_Integration_Test {
    struct Dust {
        uint256 eth;
        uint256 weth;
        uint256 weETH;
        uint256 eETH;
    }

    function testFuzz_PreExistingDust_DoesNotBlockDeposit(Dust calldata seed, uint256 amount) external {
        amount = bound(amount, 1 gwei, 1000 ether);
        _dealWETH(users.vault, amount);
        (Dust memory dust, uint256 eETHBefore) = _plant(seed);

        vm.prank(users.vault);
        uint256 weETHReceived = etherFiAdapter.deposit(amount);

        assertGt(weETHReceived, 0, "weETHReceived");
        assertEq(mockWeETH.balanceOf(users.vault), weETHReceived, "vault weETH");
        _assertDustKept(dust, eETHBefore);
        assertLe(mockEETH.balanceOf(address(etherFiAdapter)), eETHBefore + 2, "new eETH dust");
    }

    function testFuzz_PreExistingDust_DoesNotBlockRequestWithdraw(Dust calldata seed, uint256 eETHValue) external {
        eETHValue = bound(eETHValue, MIN_WITHDRAW + 10, 3 * MAX_WITHDRAW);
        uint256 weETHAmount = mockEtherFiPool.sharesForAmount(eETHValue);
        _dealWeETH(users.vault, weETHAmount);
        (Dust memory dust, uint256 eETHBefore) = _plant(seed);
        // The adapter requests only the eETH that this unwrap adds to its balance.
        uint256 sharesBefore = mockEETH.shares(address(etherFiAdapter));
        uint256 sharesIn = mockEtherFiPool.sharesForAmount(mockEtherFiPool.amountForShare(weETHAmount));
        uint256 expected = mockEtherFiPool.amountForShare(sharesBefore + sharesIn) - eETHBefore;

        vm.prank(users.vault);
        uint256[] memory ids = etherFiAdapter.requestWithdraw(weETHAmount);

        uint256 sum;
        for (uint256 i = 0; i < ids.length; ++i) {
            sum += mockEtherFiNFT.getRequest(ids[i]).amountOfEEth;
        }
        assertEq(sum, expected, "requested eETH");
        assertEq(mockWeETH.balanceOf(users.vault), 0, "vault weETH");
        _assertDustKept(dust, eETHBefore);
    }

    function testFuzz_PreExistingDust_DoesNotBlockClaimWithdraw(Dust calldata seed, uint256 eETHAmount) external {
        eETHAmount = bound(eETHAmount, MIN_WITHDRAW + 10, MAX_WITHDRAW);
        uint256 requestId = _requestOne(eETHAmount);
        uint256 payout = _payout(requestId, _rateCeil());
        mockEtherFiNFT.finalizeRequests(requestId);
        (Dust memory dust, uint256 eETHBefore) = _plant(seed);
        uint256 sharesBefore = mockEETH.shares(address(etherFiAdapter));
        uint256 wethBefore = mockWETH.balanceOf(users.vault);

        vm.prank(users.vault);
        uint256 wethReceived = etherFiAdapter.claimWithdraw(requestId);

        assertEq(wethReceived, payout, "wethReceived");
        assertEq(mockWETH.balanceOf(users.vault), wethBefore + payout, "vault WETH");
        _assertDustKept(dust, eETHBefore);
        // The claim can move the pool rate by a rounding step, so compare shares, not the eETH balance.
        assertEq(mockEETH.shares(address(etherFiAdapter)), sharesBefore, "eETH shares untouched");
    }

    /// @dev Plant the dust at the adapter. ETH arrives without `receive` (a selfdestruct or a coinbase
    ///      payment would do this on mainnet). Returns the bounded dust and the adapter's eETH balance.
    function _plant(Dust calldata seed) private returns (Dust memory dust, uint256 eETHBalance) {
        dust.eth = bound(seed.eth, 1, 1 ether);
        dust.weth = bound(seed.weth, 1, 1 ether);
        dust.weETH = bound(seed.weETH, 1, 1 ether);
        dust.eETH = bound(seed.eETH, 1, 1 ether);
        _dealWETH(address(etherFiAdapter), dust.weth);
        _dealWeETH(address(etherFiAdapter), dust.weETH);
        _dealEETH(address(etherFiAdapter), dust.eETH);
        vm.deal(address(etherFiAdapter), dust.eth);
        eETHBalance = mockEETH.balanceOf(address(etherFiAdapter));
    }

    function _assertDustKept(Dust memory dust, uint256 eETHBefore) private view {
        assertEq(address(etherFiAdapter).balance, dust.eth, "ETH dust");
        assertEq(mockWETH.balanceOf(address(etherFiAdapter)), dust.weth, "WETH dust");
        assertEq(mockWeETH.balanceOf(address(etherFiAdapter)), dust.weETH, "weETH dust");
        assertGe(mockEETH.balanceOf(address(etherFiAdapter)) + 2, eETHBefore, "eETH dust");
    }
}
