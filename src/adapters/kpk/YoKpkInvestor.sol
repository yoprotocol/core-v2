// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import { IKpkShares } from "../../interfaces/external/IKpkShares.sol";

/// @title  YoKpkInvestor
/// @notice Per-vault KPK `investor` of record. {YoKpkAdapter} deploys one investor per vault
///         (CREATE2, salt = the vault address) on the vault's first call.
/// @dev    KPK returns rejected, expired and cancelled escrow to the request's `investor`
///         (`msg.sender` at request time). A dedicated investor per vault keeps that returned escrow
///         out of the shared adapter, where any registered vault could `rescue` it.
///
///         INVARIANTS:
///           - Only the deploying adapter can call it.
///           - Holds only one vault's assets: inputs in transit within a request call, and escrow
///             that KPK returned. It requests with the vault as `receiver`, so settlements bypass it.
///           - Leaves zero allowance to the fund after each request.
contract YoKpkInvestor {
    using SafeERC20 for IERC20;

    /// @notice The adapter that deployed this investor and is its sole authorized caller.
    address public immutable adapter;

    error CallerNotAdapter();

    constructor() {
        adapter = msg.sender;
    }

    modifier onlyAdapter() {
        if (msg.sender != adapter) {
            revert CallerNotAdapter();
        }
        _;
    }

    /// @notice Escrow `assetsIn` of `asset` (already held here) in a `fund` subscription for `receiver`.
    /// @return requestId The KPK request id.
    function requestSubscription(
        IKpkShares fund,
        IERC20 asset,
        uint256 assetsIn,
        uint256 minSharesOut,
        address receiver
    )
        external
        onlyAdapter
        returns (uint256 requestId)
    {
        asset.forceApprove(address(fund), assetsIn);
        requestId = fund.requestSubscription(assetsIn, minSharesOut, address(asset), receiver);
        asset.forceApprove(address(fund), 0);
    }

    /// @notice Escrow `sharesIn` fund shares (already held here) in a `fund` redemption for `receiver`.
    /// @return requestId The KPK request id.
    function requestRedemption(
        IKpkShares fund,
        IERC20 asset,
        uint256 sharesIn,
        uint256 minAssetsOut,
        address receiver
    )
        external
        onlyAdapter
        returns (uint256 requestId)
    {
        requestId = fund.requestRedemption(sharesIn, minAssetsOut, address(asset), receiver);
    }

    /// @notice Cancel subscription `requestId`; KPK returns its assets here.
    function cancelSubscription(IKpkShares fund, uint256 requestId) external onlyAdapter {
        fund.cancelSubscription(requestId);
    }

    /// @notice Cancel redemption `requestId`; KPK returns its shares here.
    function cancelRedemption(IKpkShares fund, uint256 requestId) external onlyAdapter {
        fund.cancelRedemption(requestId);
    }

    /// @notice Send `amount` of `token` held here to `to`.
    function transferOut(IERC20 token, address to, uint256 amount) external onlyAdapter {
        token.safeTransfer(to, amount);
    }
}
