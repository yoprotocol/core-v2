// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Create2 } from "@openzeppelin/contracts/utils/Create2.sol";

import { IKpkShares } from "../../interfaces/external/IKpkShares.sol";
import { IYoERC4626VaultRegistry } from "../../interfaces/IYoERC4626VaultRegistry.sol";
import { IYoKpkAdapter } from "../../interfaces/IYoKpkAdapter.sol";
import { IYoRegistry } from "../../interfaces/IYoRegistry.sol";
import { YoAdapterBase } from "../base/YoAdapterBase.sol";
import { YoKpkInvestor } from "./YoKpkInvestor.sol";

/// @title  YoKpkAdapter
/// @notice Immutable adapter for KPK funds: request subscriptions and redemptions, cancel them, and
///         reclaim returned escrow on behalf of a vault. See `IYoKpkAdapter` for the approval and
///         flow contract.
/// @dev    INVARIANTS:
///           - `msg.sender` is the vault when invoked via `YoVault.manage(...)`.
///           - Every request goes through the vault's own {YoKpkInvestor} (CREATE2, salt = vault) and
///             names the vault as `receiver`; every returned balance goes to the vault.
///           - Only requests check the fund allowlist. Cancel and reclaim are exits: they move only the
///             vault's own escrow back to the vault, so they stay open after a fund is disallowed.
///           - The adapter itself never holds funds: inputs move from the vault straight to its
///             investor. Pre-existing dust is recoverable by registered YO vaults via `rescue` /
///             `rescueETH` (see {YoAdapterBase}).
///           - `_requestIds[vault][fund]` holds the id of every request that `vault` made in `fund`
///             through this adapter, in creation order. Only the two request entrypoints append to it,
///             with the id that the fund returned to the vault's own investor, unchecked. Nobody but the
///             vault can add an id.
///           - `AdapterAction` direction is relative to the vault for each token leg, the fund's
///             share token included: a redemption request is a `Deposit` of fund shares into KPK
///             escrow. KPK settlements pay the vault directly and emit no adapter event.
contract YoKpkAdapter is YoAdapterBase, IYoKpkAdapter {
    using SafeERC20 for IERC20;

    /// @notice Per-vault allowlist of KPK funds, shared with the ERC-4626 and IPOR adapters.
    IYoERC4626VaultRegistry public immutable registry;

    /// @inheritdoc IYoKpkAdapter
    uint256 public immutable maxSlippageBps;

    /// @dev Cached `keccak256` of the {YoKpkInvestor} init code, for CREATE2 address prediction.
    bytes32 private immutable _investorInitCodeHash;

    /// @dev Per (vault, fund): the ids of every request the vault made, in creation order. Append-only.
    mapping(address vault => mapping(IKpkShares fund => uint256[] ids)) private _requestIds;

    constructor(
        IYoERC4626VaultRegistry _registry,
        uint256 _maxSlippageBps,
        IYoRegistry _yoRegistry
    )
        YoAdapterBase(_yoRegistry)
    {
        registry = _registry;
        maxSlippageBps = _maxSlippageBps;
        _investorInitCodeHash = keccak256(type(YoKpkInvestor).creationCode);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                    SUBSCRIPTION
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoKpkAdapter
    function requestSubscription(
        IKpkShares fund,
        IERC20 asset,
        uint256 assetsIn,
        uint256 minSharesOut
    )
        external
        nonReentrant
        returns (uint256 requestId)
    {
        if (assetsIn == 0) {
            revert InvalidAmount();
        }
        address vault = _authorize(fund);
        _checkFloor(minSharesOut, fund.previewSubscription(assetsIn, 0, address(asset)));

        YoKpkInvestor investor = _deployInvestor(vault);
        asset.safeTransferFrom(vault, address(investor), assetsIn);
        requestId = investor.requestSubscription(fund, asset, assetsIn, minSharesOut, vault);
        _requestIds[vault][fund].push(requestId);

        _emitAction(address(fund), address(asset), AdapterDirection.Deposit, assetsIn);
    }

    /// @inheritdoc IYoKpkAdapter
    function cancelSubscription(
        IKpkShares fund,
        uint256 requestId
    )
        external
        nonReentrant
        returns (uint256 assetsReturned)
    {
        address vault = msg.sender;
        IERC20 asset = IERC20(fund.getRequest(requestId).asset);

        YoKpkInvestor investor = _deployInvestor(vault);
        uint256 balanceBefore = asset.balanceOf(address(investor));
        investor.cancelSubscription(fund, requestId);
        assetsReturned = asset.balanceOf(address(investor)) - balanceBefore;
        investor.transferOut(asset, vault, assetsReturned);

        _emitAction(address(fund), address(asset), AdapterDirection.Withdraw, assetsReturned);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                     REDEMPTION
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoKpkAdapter
    function requestRedemption(
        IKpkShares fund,
        IERC20 asset,
        uint256 sharesIn,
        uint256 minAssetsOut
    )
        external
        nonReentrant
        returns (uint256 requestId)
    {
        if (sharesIn == 0) {
            revert InvalidAmount();
        }
        address vault = _authorize(fund);
        _checkFloor(minAssetsOut, fund.previewRedemption(sharesIn, 0, address(asset)));

        YoKpkInvestor investor = _deployInvestor(vault);
        IERC20(address(fund)).safeTransferFrom(vault, address(investor), sharesIn);
        requestId = investor.requestRedemption(fund, asset, sharesIn, minAssetsOut, vault);
        _requestIds[vault][fund].push(requestId);

        _emitAction(address(fund), address(fund), AdapterDirection.Deposit, sharesIn);
    }

    /// @inheritdoc IYoKpkAdapter
    function cancelRedemption(
        IKpkShares fund,
        uint256 requestId
    )
        external
        nonReentrant
        returns (uint256 sharesReturned)
    {
        address vault = msg.sender;
        IERC20 shares = IERC20(address(fund));

        YoKpkInvestor investor = _deployInvestor(vault);
        uint256 balanceBefore = shares.balanceOf(address(investor));
        investor.cancelRedemption(fund, requestId);
        sharesReturned = shares.balanceOf(address(investor)) - balanceBefore;
        investor.transferOut(shares, vault, sharesReturned);

        _emitAction(address(fund), address(fund), AdapterDirection.Withdraw, sharesReturned);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      RECLAIM
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoKpkAdapter
    function reclaim(IERC20 token) external nonReentrant returns (uint256 amount) {
        address vault = msg.sender;
        YoKpkInvestor investor = _deployInvestor(vault);
        amount = token.balanceOf(address(investor));
        if (amount == 0) {
            revert NothingToReclaim(token);
        }
        investor.transferOut(token, vault, amount);

        _emitAction(address(investor), address(token), AdapterDirection.Withdraw, amount);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                       VIEWS
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoKpkAdapter
    function requestIdCountOf(address vault, IKpkShares fund) external view returns (uint256) {
        return _requestIds[vault][fund].length;
    }

    /// @inheritdoc IYoKpkAdapter
    function requestIdsOf(
        address vault,
        IKpkShares fund,
        uint256 offset,
        uint256 limit
    )
        external
        view
        returns (uint256[] memory ids)
    {
        uint256[] storage all = _requestIds[vault][fund];
        uint256 length = all.length;
        if (offset >= length) {
            return ids;
        }
        uint256 remaining = length - offset;
        uint256 count = limit < remaining ? limit : remaining;
        ids = new uint256[](count);
        for (uint256 i = 0; i < count; ++i) {
            ids[i] = all[offset + i];
        }
    }

    /// @inheritdoc IYoKpkAdapter
    function investorOf(address vault) public view returns (address) {
        return Create2.computeAddress(_salt(vault), _investorInitCodeHash, address(this));
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      INTERNAL
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev Resolve `msg.sender` as the vault and check that `fund` is allowlisted for it.
    function _authorize(IKpkShares fund) private view returns (address vault) {
        vault = msg.sender;
        if (!registry.isAllowed(vault, address(fund))) {
            revert FundNotAllowed(fund);
        }
    }

    /// @dev Revert unless `minOut >= expected * (1 - maxSlippageBps)`. `expected` is the fund's preview
    ///      at its last settled price, so the vault operator cannot accept an arbitrarily low price.
    function _checkFloor(uint256 minOut, uint256 expected) private view {
        uint256 floor = _applyBps(expected, BPS_DENOMINATOR - maxSlippageBps);
        if (minOut < floor) {
            revert SlippageTooLow(minOut, floor);
        }
    }

    /// @dev The vault's investor, deployed on first use; idempotent.
    function _deployInvestor(address vault) private returns (YoKpkInvestor) {
        address predicted = investorOf(vault);
        if (predicted.code.length == 0) {
            Create2.deploy(0, _salt(vault), type(YoKpkInvestor).creationCode);
        }
        return YoKpkInvestor(predicted);
    }

    /// @dev Deterministic CREATE2 salt for a vault's investor.
    function _salt(address vault) private pure returns (bytes32) {
        return keccak256(abi.encode(vault));
    }
}
