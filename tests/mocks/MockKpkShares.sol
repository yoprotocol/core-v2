// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { IERC20Metadata } from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { IKpkShares } from "src/interfaces/external/IKpkShares.sol";

/// @notice Mock of a KPK fund's `kpkShares` contract. Ports the request lifecycle and the share-price
///         math of the live implementation:
///           - `investor` is `msg.sender`; approvals mint / pay to `receiver`; rejection, expiry and
///             cancellation return escrow to `investor`.
///           - Cancellation requires investor-or-receiver, `PENDING`, and an elapsed TTL.
///           - A settlement whose result is below the request's minimum reverts the whole batch.
///           - `preview*` with `sharesPrice == 0` use the last settled price or revert `NoStoredPrice`.
///         Not modelled: access control (`processRequests` is open so tests drive it), management /
///         performance fees, the 30% price-deviation guard, and the Portfolio Safe (settled
///         subscription assets stay in this contract and fund redemption payouts).
contract MockKpkShares is ERC20, IKpkShares {
    using Math for uint256;
    using SafeERC20 for IERC20;

    struct AssetConfig {
        uint8 decimals;
        bool canDeposit;
        bool canRedeem;
    }

    uint64 public constant MAX_TTL = 7 days;
    uint64 public constant REQUEST_TTL = 3 days;
    uint256 internal constant BPS_DENOMINATOR = 10_000;

    uint256 public requestId;
    uint256 public redemptionFeeRate;
    address public feeReceiver;

    mapping(address asset => AssetConfig) public assetConfig;
    mapping(address asset => uint256) public lastSettledPrice;
    mapping(uint256 id => UserRequest) internal _requests;

    error RequestNotPastTtl();
    error RequestNotPending();
    error UnredeemableAsset();
    error InvalidArguments();
    error NotAuthorized();
    error NotAnApprovedAsset();
    error RequestTypeMismatch();
    error RequestPriceLowerThanOperatorPrice();
    error NoStoredPrice();

    constructor(address _feeReceiver) ERC20("Mock KPK Fund", "kMOCK") {
        feeReceiver = _feeReceiver;
    }

    /*//////////////////////////////////////////////////////////////////////////
                                    TEST SETTERS
    //////////////////////////////////////////////////////////////////////////*/

    /// @notice Approve `asset` for subscriptions and / or redemptions (the live `updateAsset`).
    function setAsset(address asset, bool canDeposit, bool canRedeem) external {
        assetConfig[asset] = AssetConfig(IERC20Metadata(asset).decimals(), canDeposit, canRedeem);
    }

    /// @notice Set the last settled share price (8 decimals) for `asset`.
    function setLastSettledPrice(address asset, uint256 price) external {
        lastSettledPrice[asset] = price;
    }

    /// @notice Set the redemption fee in bps of the redeemed shares.
    function setRedemptionFeeRate(uint256 rate) external {
        redemptionFeeRate = rate;
    }

    /// @notice Mint `shares` to `to` without backing.
    function mint(address to, uint256 shares) external {
        _mint(to, shares);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      REQUESTS
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IKpkShares
    function requestSubscription(
        uint256 assetsIn,
        uint256 minSharesOut,
        address subscriptionAsset,
        address receiver
    )
        external
        returns (uint256)
    {
        _requireValidRequestParams(assetsIn, minSharesOut, receiver);
        if (!assetConfig[subscriptionAsset].canDeposit) {
            revert NotAnApprovedAsset();
        }
        IERC20(subscriptionAsset).safeTransferFrom(msg.sender, address(this), assetsIn);
        return _record(RequestType.SUBSCRIPTION, subscriptionAsset, assetsIn, minSharesOut, receiver);
    }

    /// @inheritdoc IKpkShares
    function requestRedemption(
        uint256 sharesIn,
        uint256 minAssetsOut,
        address redemptionAsset,
        address receiver
    )
        external
        returns (uint256)
    {
        _requireValidRequestParams(sharesIn, minAssetsOut, receiver);
        if (!assetConfig[redemptionAsset].canRedeem) {
            revert NotAnApprovedAsset();
        }
        _transfer(msg.sender, address(this), sharesIn);
        return _record(RequestType.REDEMPTION, redemptionAsset, minAssetsOut, sharesIn, receiver);
    }

    /// @inheritdoc IKpkShares
    function cancelSubscription(uint256 id) external {
        UserRequest memory request = _requireCancellable(id, RequestType.SUBSCRIPTION);
        _requests[id].requestStatus = RequestStatus.CANCELLED;
        IERC20(request.asset).safeTransfer(request.investor, request.assetAmount);
    }

    /// @inheritdoc IKpkShares
    function cancelRedemption(uint256 id) external {
        UserRequest memory request = _requireCancellable(id, RequestType.REDEMPTION);
        _requests[id].requestStatus = RequestStatus.CANCELLED;
        _transfer(address(this), request.investor, request.sharesAmount);
    }

    /// @notice Operator settlement of `asset` requests at `sharesPrice`. Open in the mock so tests can
    ///         drive it.
    function processRequests(
        uint256[] calldata approveIds,
        uint256[] calldata rejectIds,
        address asset,
        uint256 sharesPrice
    )
        external
    {
        for (uint256 i; i < approveIds.length; ++i) {
            UserRequest memory request = _requests[approveIds[i]];
            if (request.requestStatus != RequestStatus.PENDING || request.asset != asset) {
                continue;
            }
            if (block.timestamp > request.expiryAt) {
                _reject(approveIds[i], request);
            } else if (request.requestType == RequestType.SUBSCRIPTION) {
                _approveSubscription(approveIds[i], request, sharesPrice);
            } else {
                _approveRedemption(approveIds[i], request, sharesPrice);
            }
        }
        for (uint256 i; i < rejectIds.length; ++i) {
            UserRequest memory request = _requests[rejectIds[i]];
            if (request.requestStatus != RequestStatus.PENDING || request.asset != asset) {
                continue;
            }
            _reject(rejectIds[i], request);
        }
        lastSettledPrice[asset] = sharesPrice;
    }

    /*//////////////////////////////////////////////////////////////////////////
                                       VIEWS
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IKpkShares
    function previewSubscription(
        uint256 assets,
        uint256 sharesPrice,
        address subscriptionAsset
    )
        external
        view
        returns (uint256)
    {
        return assetsToShares(assets, _priceOrLast(sharesPrice, subscriptionAsset), subscriptionAsset);
    }

    /// @inheritdoc IKpkShares
    function previewRedemption(
        uint256 shares,
        uint256 sharesPrice,
        address redemptionAsset
    )
        external
        view
        returns (uint256)
    {
        uint256 netShares = shares - (shares * redemptionFeeRate) / BPS_DENOMINATOR;
        return sharesToAssets(netShares, _priceOrLast(sharesPrice, redemptionAsset), redemptionAsset);
    }

    /// @inheritdoc IKpkShares
    function getRequest(uint256 id) external view returns (UserRequest memory) {
        return _requests[id];
    }

    /// @notice Shares for `assets` of `asset` at `sharesPrice` (8 decimals), rounded down.
    function assetsToShares(uint256 assets, uint256 sharesPrice, address asset) public view returns (uint256) {
        if (sharesPrice == 0 || assets == 0) {
            return 0;
        }
        AssetConfig memory config = assetConfig[asset];
        if (!config.canDeposit) {
            revert NotAnApprovedAsset();
        }
        uint256 value = assets.mulDiv(10 ** decimals() * 1e18, sharesPrice);
        return value.mulDiv(1e8, 10 ** config.decimals * 1e18);
    }

    /// @notice `asset` for `shares` at `sharesPrice` (8 decimals), rounded down.
    function sharesToAssets(uint256 shares, uint256 sharesPrice, address asset) public view returns (uint256) {
        if (sharesPrice == 0 || shares == 0) {
            return 0;
        }
        AssetConfig memory config = assetConfig[asset];
        if (!config.canRedeem) {
            revert UnredeemableAsset();
        }
        uint256 value = shares.mulDiv(sharesPrice * 1e18, 1e8);
        return value.mulDiv(10 ** config.decimals, 10 ** decimals() * 1e18);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      INTERNAL
    //////////////////////////////////////////////////////////////////////////*/

    function _record(
        RequestType requestType,
        address asset,
        uint256 assetAmount,
        uint256 sharesAmount,
        address receiver
    )
        private
        returns (uint256 id)
    {
        id = ++requestId;
        _requests[id] = UserRequest({
            requestType: requestType,
            requestStatus: RequestStatus.PENDING,
            asset: asset,
            assetAmount: assetAmount,
            sharesAmount: sharesAmount,
            investor: msg.sender,
            receiver: receiver,
            timestamp: uint64(block.timestamp),
            expiryAt: uint64(block.timestamp) + MAX_TTL
        });
    }

    function _approveSubscription(uint256 id, UserRequest memory request, uint256 sharesPrice) private {
        uint256 sharesOut = assetsToShares(request.assetAmount, sharesPrice, request.asset);
        if (sharesOut < request.sharesAmount) {
            revert RequestPriceLowerThanOperatorPrice();
        }
        _requests[id].requestStatus = RequestStatus.PROCESSED;
        _mint(request.receiver, sharesOut);
    }

    function _approveRedemption(uint256 id, UserRequest memory request, uint256 sharesPrice) private {
        uint256 fee = (request.sharesAmount * redemptionFeeRate) / BPS_DENOMINATOR;
        uint256 assetsOut = sharesToAssets(request.sharesAmount - fee, sharesPrice, request.asset);
        if (assetsOut < request.assetAmount) {
            revert RequestPriceLowerThanOperatorPrice();
        }
        _requests[id].requestStatus = RequestStatus.PROCESSED;
        if (fee != 0) {
            _transfer(address(this), feeReceiver, fee);
        }
        _burn(address(this), request.sharesAmount - fee);
        IERC20(request.asset).safeTransfer(request.receiver, assetsOut);
    }

    function _reject(uint256 id, UserRequest memory request) private {
        _requests[id].requestStatus = RequestStatus.REJECTED;
        if (request.requestType == RequestType.SUBSCRIPTION) {
            IERC20(request.asset).safeTransfer(request.investor, request.assetAmount);
        } else {
            _transfer(address(this), request.investor, request.sharesAmount);
        }
    }

    function _requireCancellable(uint256 id, RequestType requestType)
        private
        view
        returns (UserRequest memory request)
    {
        request = _requests[id];
        if (request.investor == address(0) || request.requestStatus != RequestStatus.PENDING) {
            revert RequestNotPending();
        }
        if (request.requestType != requestType) {
            revert RequestTypeMismatch();
        }
        if (block.timestamp < request.timestamp + REQUEST_TTL) {
            revert RequestNotPastTtl();
        }
        if (request.investor != msg.sender && request.receiver != msg.sender) {
            revert NotAuthorized();
        }
    }

    function _priceOrLast(uint256 sharesPrice, address asset) private view returns (uint256) {
        if (sharesPrice != 0) {
            return sharesPrice;
        }
        uint256 last = lastSettledPrice[asset];
        if (last == 0) {
            revert NoStoredPrice();
        }
        return last;
    }

    function _requireValidRequestParams(uint256 amountIn, uint256 amountOut, address receiver) private pure {
        if (amountIn == 0 || amountOut == 0 || receiver == address(0)) {
            revert InvalidArguments();
        }
    }
}
