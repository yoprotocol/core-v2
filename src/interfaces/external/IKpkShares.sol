// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Minimal surface of a KPK fund's `kpkShares` contract (an 18-decimal ERC-20 share token that
///         is also the request-based subscription / redemption entrypoint).
/// @dev    Source: kpkShares implementation behind the kUSD (USD Alpha) proxy
///         `0x6D1a4C0878aD24793b1655ae1f78Cfa4522Ba765` on Ethereum mainnet.
///         Semantics the YO adapter relies on:
///           - `investor` of a request is always `msg.sender`; `receiver` is caller-chosen.
///           - Approval mints shares (subscription) or pays assets (redemption) to `receiver`.
///           - Rejection, expiry and cancellation return the escrowed assets / shares to `investor`.
///           - `cancelSubscription` / `cancelRedemption` require `msg.sender` to be the request's
///             `investor` or `receiver`, a `PENDING` status, and the request TTL to have elapsed.
///           - `previewSubscription` / `previewRedemption` with `sharesPrice == 0` use the last price
///             the operator settled for that asset, and revert `NoStoredPrice` if there is none.
interface IKpkShares is IERC20 {
    enum RequestType {
        SUBSCRIPTION,
        REDEMPTION
    }

    enum RequestStatus {
        PENDING,
        PROCESSED,
        REJECTED,
        CANCELLED
    }

    struct UserRequest {
        RequestType requestType;
        RequestStatus requestStatus;
        address asset;
        uint256 assetAmount;
        uint256 sharesAmount;
        address investor;
        address receiver;
        uint64 timestamp;
        uint64 expiryAt;
    }

    /// @notice Escrow `assetsIn` of `subscriptionAsset` from `msg.sender` and record a pending
    ///         subscription that mints at least `minSharesOut` shares to `receiver` on approval.
    function requestSubscription(
        uint256 assetsIn,
        uint256 minSharesOut,
        address subscriptionAsset,
        address receiver
    )
        external
        returns (uint256 requestId);

    /// @notice Escrow `sharesIn` shares from `msg.sender` and record a pending redemption that pays at
    ///         least `minAssetsOut` of `redemptionAsset` (net of the redemption fee) to `receiver`.
    function requestRedemption(
        uint256 sharesIn,
        uint256 minAssetsOut,
        address redemptionAsset,
        address receiver
    )
        external
        returns (uint256 requestId);

    /// @notice Cancel a pending subscription past its TTL; returns the escrowed assets to the investor.
    function cancelSubscription(uint256 id) external;

    /// @notice Cancel a pending redemption past its TTL; returns the escrowed shares to the investor.
    function cancelRedemption(uint256 id) external;

    /// @notice Shares minted for `assets` at `sharesPrice` (8-decimal); `0` uses the last settled price.
    function previewSubscription(
        uint256 assets,
        uint256 sharesPrice,
        address subscriptionAsset
    )
        external
        view
        returns (uint256 shares);

    /// @notice Assets paid for `shares`, net of the redemption fee, at `sharesPrice` (8-decimal); `0`
    ///         uses the last settled price.
    function previewRedemption(
        uint256 shares,
        uint256 sharesPrice,
        address redemptionAsset
    )
        external
        view
        returns (uint256 assets);

    /// @notice The stored request `id`.
    function getRequest(uint256 id) external view returns (UserRequest memory);
}
