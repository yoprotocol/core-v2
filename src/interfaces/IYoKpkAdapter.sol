// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { IKpkShares } from "./external/IKpkShares.sol";

/// @notice Immutable adapter that brokers KPK fund (`kpkShares`) subscriptions and redemptions on
///         behalf of a vault. KPK funds are request-based: every entry and exit is a request that the
///         KPK operator settles later in a batch, at a share price that the operator sets.
/// @dev    Functions are intended to be invoked exclusively via `YoVault.manage(...)` so that
///         `msg.sender == vault` inside the adapter.
///
///         PER-VAULT INVESTOR: KPK records `msg.sender` as a request's `investor` and returns escrow
///         to the investor on rejection, expiry and cancellation. Each vault therefore requests
///         through its own {YoKpkInvestor} (CREATE2, salt = vault), so returned escrow never
///         commingles across vaults. The vault is always the request's `receiver`: an approved
///         subscription mints shares, and an approved redemption pays assets, directly to the vault.
///
///         RETURNED ESCROW: KPK pushes rejected and expired escrow to the investor without a call to
///         the adapter. The vault calls `reclaim(token)` to pull it back. `cancelSubscription` /
///         `cancelRedemption` forward the returned escrow in the same call.
///
///         SLIPPAGE FLOOR: `minSharesOut` / `minAssetsOut` must be at least the fund's preview at
///         the last settled price, minus `maxSlippageBps`. A fund asset that KPK never settled has no
///         stored price, so requests in it revert with `NoStoredPrice` until its first settlement.
///         The floor must also cover the share-price drift between two KPK settlements.
///
///         ALLOWLIST: shared with `YoERC4626Adapter` / `YoIPORAdapter` (`YoERC4626VaultRegistry`).
///         Only the two request entrypoints check it; cancel and reclaim stay open so that a vault can
///         exit a fund that governance disallowed while requests were pending.
///         An allowlisted KPK fund is also reachable through those adapters, but every call there
///         reverts: `kpkShares` has no `asset` / `withdraw` / `redeem` / `redeemFromRequest`.
///
///         APPROVALS REQUIRED (set per vault by the multisig at onboarding time):
///           - **Subscription**: vault approves the adapter on each subscription asset.
///           - **Redemption**: vault approves the adapter on the fund's share token.
///           - **Cancel / reclaim**: none.
///
///         ACCOUNTING: until settlement, a pending request's escrow sits in the fund contract, and
///         returned escrow sits in the vault's investor until `reclaim`. Both are vault assets that
///         the vault's off-chain price must include.
///
///         REQUEST IDS: the adapter records the id of every request that a vault makes, per fund
///         (`requestIdCountOf` / `requestIdsOf`). Read the vault's requests from this list and then
///         `fund.getRequest(id)`; do not scan the fund's global id range, which any address can grow.
///         The list is complete for the requests made through this adapter instance: only the vault can
///         make its investor request, and each request call appends its id in the same transaction. A
///         redeployed adapter has other investors and empty lists. It is append-only, so it also holds
///         requests that are no longer pending: filter by `requestStatus`. A request that another
///         investor makes with the vault as `receiver` is not in the list; its settlement mints shares
///         or pays assets to the vault directly.
///         The adapter stores the id that the fund returns and does not check it. A reader must take
///         `fund` from its own configuration, read the count and all pages at one block, and for each id
///         require `getRequest(id).investor == investorOf(vault)` and `receiver == vault`, and refuse a
///         duplicate id.
interface IYoKpkAdapter {
    error FundNotAllowed(IKpkShares fund);
    error InvalidAmount();
    error SlippageTooLow(uint256 minOut, uint256 floor);
    error NothingToReclaim(IERC20 token);

    /// @notice Request a subscription of `assetsIn` of `asset` into `fund` for the calling vault.
    /// @dev    Pulls `asset` from the vault into the vault's investor, which escrows it in `fund`.
    ///         Reverts if `minSharesOut` is below the slippage floor.
    /// @param  fund         The allowlisted KPK fund.
    /// @param  asset        A fund asset approved for subscriptions.
    /// @param  assetsIn     Amount of `asset` to subscribe.
    /// @param  minSharesOut Minimum fund shares to mint at settlement.
    /// @return requestId    The KPK request id.
    function requestSubscription(
        IKpkShares fund,
        IERC20 asset,
        uint256 assetsIn,
        uint256 minSharesOut
    )
        external
        returns (uint256 requestId);

    /// @notice Request a redemption of `sharesIn` fund shares into `asset` for the calling vault.
    /// @dev    Pulls the shares from the vault into the vault's investor, which escrows them in `fund`.
    ///         Reverts if `minAssetsOut` is below the slippage floor (net of the redemption fee).
    /// @param  fund         The allowlisted KPK fund.
    /// @param  asset        A fund asset approved for redemptions.
    /// @param  sharesIn     Fund shares to redeem.
    /// @param  minAssetsOut Minimum `asset` to receive at settlement, net of the redemption fee.
    /// @return requestId    The KPK request id.
    function requestRedemption(
        IKpkShares fund,
        IERC20 asset,
        uint256 sharesIn,
        uint256 minAssetsOut
    )
        external
        returns (uint256 requestId);

    /// @notice Cancel the calling vault's pending subscription `requestId` and return its assets.
    /// @dev    KPK reverts unless the request is the vault's, is pending, and is past its TTL. Not gated by
    ///         the fund allowlist.
    /// @return assetsReturned The assets that KPK returned for this request, sent to the vault.
    function cancelSubscription(IKpkShares fund, uint256 requestId) external returns (uint256 assetsReturned);

    /// @notice Cancel the calling vault's pending redemption `requestId` and return its shares.
    /// @dev    KPK reverts unless the request is the vault's, is pending, and is past its TTL. Not gated by
    ///         the fund allowlist.
    /// @return sharesReturned The fund shares that KPK returned for this request, sent to the vault.
    function cancelRedemption(IKpkShares fund, uint256 requestId) external returns (uint256 sharesReturned);

    /// @notice Send the calling vault's investor balance of `token` to the vault. Recovers escrow that
    ///         KPK returned on rejection or expiry.
    /// @dev    Reverts with `NothingToReclaim` if the balance is zero. The `AdapterAction` `target` is the
    ///         vault's investor: the escrow can come from any fund, and the investor does not know which.
    /// @return amount The amount of `token` sent to the vault.
    function reclaim(IERC20 token) external returns (uint256 amount);

    /// @notice The number of requests that `vault` has made in `fund` through this adapter.
    function requestIdCountOf(address vault, IKpkShares fund) external view returns (uint256);

    /// @notice A page of the ids of the requests that `vault` has made in `fund`, in creation order.
    /// @dev    Never reverts on its bounds: an `offset` at or past the count returns an empty array, and
    ///         a `limit` past the end returns the ids up to the end.
    /// @param  vault  The vault that made the requests.
    /// @param  fund   The KPK fund; request ids are per fund.
    /// @param  offset Index of the first id to return.
    /// @param  limit  Maximum number of ids to return.
    /// @return ids    The request ids from `offset`, at most `limit`.
    function requestIdsOf(
        address vault,
        IKpkShares fund,
        uint256 offset,
        uint256 limit
    )
        external
        view
        returns (uint256[] memory ids);

    /// @notice Max slippage (bps) below the last-settled-price preview that a request may accept.
    function maxSlippageBps() external view returns (uint256);

    /// @notice The deterministic investor address for `vault` (deployed on the vault's first call).
    function investorOf(address vault) external view returns (address);
}
