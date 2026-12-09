// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { YoKpkAdapter } from "src/adapters/kpk/YoKpkAdapter.sol";
import { IKpkShares } from "src/interfaces/external/IKpkShares.sol";
import { IYoKpkAdapter } from "src/interfaces/IYoKpkAdapter.sol";

import { Fork_Test } from "../Fork_Test.t.sol";

/// @dev KPK operator, price, and error surface, used by the test to settle requests. Not part of the adapter.
interface IKpkSharesOperator {
    error RequestNotPastTtl();

    function processRequests(
        uint256[] calldata approveRequests,
        uint256[] calldata rejectRequests,
        address asset,
        uint256 sharesPriceInAsset
    )
        external;

    function getLastSettledPrice(address asset) external view returns (uint256);

    function subscriptionRequestTtl() external view returns (uint64);
}

/// @notice End-to-end: real YoVault → YoKpkAdapter → live KPK USD Alpha fund (kUSD) on Ethereum
///         mainnet. The KPK Manager Safe (which holds the `OPERATOR` role) is impersonated to settle.
contract KpkForkTest is Fork_Test {
    uint256 internal constant MAINNET_BLOCK = 0; // latest

    IKpkShares internal constant KUSD = IKpkShares(0x6D1a4C0878aD24793b1655ae1f78Cfa4522Ba765);
    address internal constant KPK_MANAGER_SAFE = 0x7Bb5e307eDf80630f153BD28789b4365eFe4cce3;
    IERC20 internal constant USDC = IERC20(0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48);
    /// @dev Approve requires a zero allowance first and returns no bool.
    IERC20 internal constant USDT = IERC20(0xdAC17F958D2ee523a2206206994597C13D831ec7);

    uint256 internal constant BPS_DENOMINATOR = 10_000;
    uint256 internal constant MAX_SLIPPAGE_BPS = 100;
    uint256 internal constant VAULT_USDC = 100_000e6;
    uint256 internal constant ASSETS = 50_000e6;

    YoKpkAdapter internal adapter;
    uint256 internal price;

    function setUp() public {
        _maybeSkip(_forkIfAvailable("MAINNET_RPC_URL", MAINNET_BLOCK), "MAINNET_RPC_URL");

        _deployStack(USDC, "Yo KPK Vault", "yoKPK");
        adapter = new YoKpkAdapter(yieldVaultRegistry, MAX_SLIPPAGE_BPS, yoRegistry);
        price = IKpkSharesOperator(address(KUSD)).getLastSettledPrice(address(USDC));

        vm.label(address(adapter), "YoKpkAdapter");
        vm.label(address(KUSD), "kUSD");
        vm.label(KPK_MANAGER_SAFE, "KpkManagerSafe");
        vm.label(address(USDC), "USDC");
        vm.label(address(USDT), "USDT");

        vm.prank(users.owner);
        yieldVaultRegistry.setAllowed(address(yoVault), address(KUSD), true);
        deal(address(USDC), address(yoVault), VAULT_USDC);
        _vaultApprove(USDC, address(adapter), type(uint256).max);
        _vaultApprove(IERC20(address(KUSD)), address(adapter), type(uint256).max);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                     ROUND TRIP
    //////////////////////////////////////////////////////////////////////////*/

    function testFork_Kpk_SubscribeThenRedeem() external {
        // Subscribe at the slippage floor; KPK settles at its last price.
        uint256 expectedShares = _subscribeAndSettle(ASSETS);
        assertGt(expectedShares, 0, "no shares expected");
        assertEq(KUSD.balanceOf(address(yoVault)), expectedShares, "vault kUSD");
        assertEq(USDC.balanceOf(address(yoVault)), VAULT_USDC - ASSETS, "vault USDC");

        // Redeem every share; the subscription's USDC in the Portfolio Safe funds the payout.
        uint256 expectedAssets = KUSD.previewRedemption(expectedShares, price, address(USDC));
        uint256 redemptionId = _requestRedemption(expectedShares, _floor(expectedAssets));
        uint256[] memory ids = adapter.requestIdsOf(address(yoVault), KUSD, 0, type(uint256).max);
        assertEq(ids.length, 2, "listed ids");
        assertEq(ids[1], redemptionId, "listed redemption id");
        assertEq(KUSD.getRequest(ids[0]).investor, adapter.investorOf(address(yoVault)), "listed investor");
        assertEq(KUSD.balanceOf(address(yoVault)), 0, "vault kUSD not escrowed");
        _settle(redemptionId, false, USDC, price);

        assertEq(USDC.balanceOf(address(yoVault)), VAULT_USDC - ASSETS + expectedAssets, "vault USDC after");
        assertApproxEqRel(expectedAssets, ASSETS, 1e14, "round trip off by more than 0.01%");
        _assertNoCustody();
    }

    /// @dev USDT subscription at the floor, settled 0.5% above KPK's last USDT price (share-price drift
    ///      inside the 1% floor). Two requests prove the investor's USDT allowance resets to zero.
    function testFork_Kpk_SubscribeUsdtAfterPriceDrift() external {
        deal(address(USDT), address(yoVault), 2 * ASSETS);
        _vaultApprove(USDT, address(adapter), type(uint256).max);
        uint256 usdtPrice = IKpkSharesOperator(address(KUSD)).getLastSettledPrice(address(USDT));
        uint256 settlePrice = (usdtPrice * 10_050) / BPS_DENOMINATOR;
        uint256 minSharesOut = _floor(KUSD.previewSubscription(ASSETS, 0, address(USDT)));
        bytes memory call = abi.encodeCall(adapter.requestSubscription, (KUSD, USDT, ASSETS, minSharesOut));

        uint256 firstId = abi.decode(_opManage(address(adapter), call), (uint256));
        uint256 secondId = abi.decode(_opManage(address(adapter), call), (uint256));
        uint256[] memory ids = adapter.requestIdsOf(address(yoVault), KUSD, 0, type(uint256).max);
        assertEq(ids.length, 2, "listed ids");
        assertEq(ids[0], firstId, "listed first id");
        assertEq(ids[1], secondId, "listed second id");
        _settle(firstId, false, USDT, settlePrice);
        _settle(secondId, false, USDT, settlePrice);

        uint256 sharesEach = KUSD.previewSubscription(ASSETS, settlePrice, address(USDT));
        assertGe(sharesEach, minSharesOut, "drift exceeds floor");
        assertEq(KUSD.balanceOf(address(yoVault)), 2 * sharesEach, "vault kUSD");
        assertEq(USDT.balanceOf(address(yoVault)), 0, "vault USDT");
        assertEq(USDT.allowance(adapter.investorOf(address(yoVault)), address(KUSD)), 0, "investor USDT allowance");
        _assertNoCustody();
    }

    /*//////////////////////////////////////////////////////////////////////////
                                RETURNED ESCROW
    //////////////////////////////////////////////////////////////////////////*/

    function testFork_Kpk_RejectedSubscriptionIsReclaimed() external {
        uint256 requestId = _requestSubscription(ASSETS, _floor(_previewShares(ASSETS)));
        _settle(requestId, true, USDC, price);

        address investor = adapter.investorOf(address(yoVault));
        assertEq(USDC.balanceOf(investor), ASSETS, "escrow not returned to investor");

        uint256 amount = abi.decode(_opManage(address(adapter), abi.encodeCall(adapter.reclaim, (USDC))), (uint256));

        assertEq(amount, ASSETS, "reclaimed");
        assertEq(USDC.balanceOf(address(yoVault)), VAULT_USDC, "vault USDC restored");
        _assertNoCustody();
    }

    function testFork_Kpk_CancelSubscriptionAfterTtl() external {
        uint256 requestId = _requestSubscription(ASSETS, _floor(_previewShares(ASSETS)));
        bytes memory cancel = abi.encodeCall(adapter.cancelSubscription, (KUSD, requestId));

        // Before the TTL, KPK rejects the cancellation.
        authority.setAllowed(users.operator, address(adapter), bytes4(cancel), true);
        vm.prank(users.operator);
        vm.expectRevert(IKpkSharesOperator.RequestNotPastTtl.selector);
        yoVault.manage(address(adapter), cancel, 0);

        vm.warp(block.timestamp + IKpkSharesOperator(address(KUSD)).subscriptionRequestTtl());
        uint256 returned = abi.decode(_opManage(address(adapter), cancel), (uint256));

        assertEq(returned, ASSETS, "returned");
        assertEq(USDC.balanceOf(address(yoVault)), VAULT_USDC, "vault USDC restored");
        assertEq(uint8(KUSD.getRequest(requestId).requestStatus), uint8(IKpkShares.RequestStatus.CANCELLED), "status");
        _assertNoCustody();
    }

    /*//////////////////////////////////////////////////////////////////////////
                                   SLIPPAGE FLOOR
    //////////////////////////////////////////////////////////////////////////*/

    function testFork_Kpk_RevertWhen_MinSharesOutBelowFloor() external {
        uint256 floor = _floor(_previewShares(ASSETS));
        bytes memory call = abi.encodeCall(adapter.requestSubscription, (KUSD, USDC, ASSETS, floor - 1));
        authority.setAllowed(users.operator, address(adapter), bytes4(call), true);

        vm.prank(users.operator);
        vm.expectRevert(abi.encodeWithSelector(IYoKpkAdapter.SlippageTooLow.selector, floor - 1, floor));
        yoVault.manage(address(adapter), call, 0);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      HELPERS
    //////////////////////////////////////////////////////////////////////////*/

    function _subscribeAndSettle(uint256 assetsIn) internal returns (uint256 expectedShares) {
        expectedShares = _previewShares(assetsIn);
        uint256 requestId = _requestSubscription(assetsIn, _floor(expectedShares));
        _settle(requestId, false, USDC, price);
    }

    /// @dev Request a subscription and check that the adapter appended its id to the vault's list.
    function _requestSubscription(uint256 assetsIn, uint256 minSharesOut) internal returns (uint256 requestId) {
        uint256 countBefore = adapter.requestIdCountOf(address(yoVault), KUSD);
        bytes memory call = abi.encodeCall(adapter.requestSubscription, (KUSD, USDC, assetsIn, minSharesOut));
        requestId = abi.decode(_opManage(address(adapter), call), (uint256));
        assertEq(adapter.requestIdCountOf(address(yoVault), KUSD), countBefore + 1, "id count");
        assertEq(adapter.requestIdsOf(address(yoVault), KUSD, countBefore, 1)[0], requestId, "listed id");
    }

    /// @dev Request a redemption and check that the adapter appended its id to the vault's list.
    function _requestRedemption(uint256 sharesIn, uint256 minAssetsOut) internal returns (uint256 requestId) {
        uint256 countBefore = adapter.requestIdCountOf(address(yoVault), KUSD);
        bytes memory call = abi.encodeCall(adapter.requestRedemption, (KUSD, USDC, sharesIn, minAssetsOut));
        requestId = abi.decode(_opManage(address(adapter), call), (uint256));
        assertEq(adapter.requestIdCountOf(address(yoVault), KUSD), countBefore + 1, "id count");
        assertEq(adapter.requestIdsOf(address(yoVault), KUSD, countBefore, 1)[0], requestId, "listed id");
    }

    /// @dev Settle `requestId` (an `asset` request) as the KPK operator at `sharesPrice`.
    function _settle(uint256 requestId, bool reject, IERC20 asset, uint256 sharesPrice) internal {
        uint256[] memory ids = new uint256[](1);
        ids[0] = requestId;
        uint256[] memory none = new uint256[](0);
        vm.prank(KPK_MANAGER_SAFE);
        IKpkSharesOperator(address(KUSD))
            .processRequests(reject ? none : ids, reject ? ids : none, address(asset), sharesPrice);
    }

    function _previewShares(uint256 assetsIn) internal view returns (uint256) {
        return KUSD.previewSubscription(assetsIn, 0, address(USDC));
    }

    function _floor(uint256 expected) internal pure returns (uint256) {
        return (expected * (BPS_DENOMINATOR - MAX_SLIPPAGE_BPS)) / BPS_DENOMINATOR;
    }

    function _assertNoCustody() internal view {
        address investor = adapter.investorOf(address(yoVault));
        assertEq(USDC.balanceOf(address(adapter)), 0, "adapter holds USDC");
        assertEq(USDC.balanceOf(investor), 0, "investor holds USDC");
        assertEq(KUSD.balanceOf(address(adapter)), 0, "adapter holds kUSD");
        assertEq(KUSD.balanceOf(investor), 0, "investor holds kUSD");
        assertEq(USDC.allowance(investor, address(KUSD)), 0, "investor allowance");
    }
}
