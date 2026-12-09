// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { YoKpkAdapter } from "src/adapters/kpk/YoKpkAdapter.sol";
import { IKpkShares } from "src/interfaces/external/IKpkShares.sol";

import { MockKpkShares } from "../../../mocks/MockKpkShares.sol";
import { Integration_Test } from "../../Integration.t.sol";

/// @notice Shared set-up for `YoKpkAdapter` tests: a mock KPK fund that accepts USDC (settled once at
///         `PRICE`) and one adapter on the shared `YoERC4626VaultRegistry`, which allowlists the fund for
///         `users.vault`. The vault holds USDC and fund shares and approves the adapter on both, as
///         `vault.approveToken` would. The fund holds USDC to pay redemptions.
abstract contract KpkAdapter_Integration_Test is Integration_Test {
    /// @dev Last settled share price: 1 share = 1.02 USDC (8 decimals).
    uint256 internal constant PRICE = 1.02e8;
    uint256 internal constant ASSETS = 10_000e6;
    uint256 internal constant SHARES = 5000e18;
    uint256 internal constant VAULT_SHARES = 100_000e18;
    uint256 internal constant FUND_USDC = 1_000_000e6;

    MockKpkShares internal fund;
    YoKpkAdapter internal kpkAdapter;
    IERC20 internal asset;
    address internal feeReceiver;

    function setUp() public virtual override {
        Integration_Test.setUp();

        feeReceiver = makeAddr("KpkFeeReceiver");
        fund = new MockKpkShares(feeReceiver);
        fund.setAsset(address(usdc), true, true);
        fund.setLastSettledPrice(address(usdc), PRICE);
        kpkAdapter = new YoKpkAdapter(yieldVaultRegistry, defaults.MAX_SLIPPAGE_BPS(), yoRegistry);
        asset = IERC20(address(usdc));
        vm.label(address(fund), "MockKpkShares");
        vm.label(address(kpkAdapter), "YoKpkAdapter");

        _allowFund(users.vault);
        fund.mint(users.vault, VAULT_SHARES);
        usdc.mint(address(fund), FUND_USDC);
        _approveAdapter(users.vault);
    }

    /// @dev Set up `vault` as a second allowlisted vault with USDC, fund shares and adapter approvals.
    function _setUpVault(address vault) internal {
        _allowFund(vault);
        usdc.mint(vault, ASSETS * 10);
        fund.mint(vault, VAULT_SHARES);
        _approveAdapter(vault);
    }

    function _allowFund(address vault) internal {
        vm.prank(users.owner);
        yieldVaultRegistry.setAllowed(vault, address(fund), true);
    }

    function _approveAdapter(address vault) internal {
        vm.startPrank(vault);
        usdc.approve(address(kpkAdapter), type(uint256).max);
        fund.approve(address(kpkAdapter), type(uint256).max);
        vm.stopPrank();
    }

    /// @dev `expected * (1 - maxSlippageBps)`, the adapter's lowest accepted minimum.
    function _floor(uint256 expected) internal view returns (uint256) {
        return (expected * (defaults.BPS_DENOMINATOR() - defaults.MAX_SLIPPAGE_BPS())) / defaults.BPS_DENOMINATOR();
    }

    function _subscriptionFloor(uint256 assetsIn) internal view returns (uint256) {
        return _floor(fund.previewSubscription(assetsIn, 0, address(usdc)));
    }

    function _redemptionFloor(uint256 sharesIn) internal view returns (uint256) {
        return _floor(fund.previewRedemption(sharesIn, 0, address(usdc)));
    }

    /// @dev Request a USDC subscription of `assetsIn` for `vault` at the slippage floor.
    function _subscribe(address vault, uint256 assetsIn) internal returns (uint256 requestId) {
        uint256 minSharesOut = _subscriptionFloor(assetsIn);
        vm.prank(vault);
        requestId = kpkAdapter.requestSubscription(fund, asset, assetsIn, minSharesOut);
    }

    /// @dev Request a USDC redemption of `sharesIn` for `vault` at the slippage floor.
    function _redeem(address vault, uint256 sharesIn) internal returns (uint256 requestId) {
        uint256 minAssetsOut = _redemptionFloor(sharesIn);
        vm.prank(vault);
        requestId = kpkAdapter.requestRedemption(fund, asset, sharesIn, minAssetsOut);
    }

    /// @dev KPK operator rejects `requestId` (returns the escrow to the investor).
    function _reject(uint256 requestId) internal {
        fund.processRequests(new uint256[](0), _ids(requestId), address(usdc), PRICE);
    }

    /// @dev KPK operator approves `requestId` at `PRICE`.
    function _approve(uint256 requestId) internal {
        fund.processRequests(_ids(requestId), new uint256[](0), address(usdc), PRICE);
    }

    /// @dev Warp to the end of the request TTL, when the request becomes cancellable.
    function _pastTtl() internal {
        vm.warp(block.timestamp + fund.REQUEST_TTL());
    }

    function _ids(uint256 requestId) internal pure returns (uint256[] memory ids) {
        ids = new uint256[](1);
        ids[0] = requestId;
    }

    function _request(uint256 requestId) internal view returns (IKpkShares.UserRequest memory) {
        return fund.getRequest(requestId);
    }
}
