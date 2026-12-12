// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { EnumerableMap } from "@openzeppelin/contracts/utils/structs/EnumerableMap.sol";

import { IEtherFiLiquidityPool } from "../../interfaces/external/IEtherFiLiquidityPool.sol";
import { IEtherFiWithdrawRequestNFT } from "../../interfaces/external/IEtherFiWithdrawRequestNFT.sol";
import { IWeETH } from "../../interfaces/external/IWeETH.sol";
import { IWETH9 } from "../../interfaces/external/IWETH9.sol";
import { IYoEtherFiAdapter } from "../../interfaces/IYoEtherFiAdapter.sol";
import { IYoRegistry } from "../../interfaces/IYoRegistry.sol";
import { YoAdapterBase } from "../base/YoAdapterBase.sol";

/// @title  YoEtherFiAdapter
/// @notice Immutable ether.fi adapter: deposit WETH → weETH (sync), request withdraw → NFT (async), claim
///         finalized NFT → WETH (sync). See `IYoEtherFiAdapter` for the approval contract.
/// @dev    INVARIANTS:
///           - `msg.sender` is the vault when invoked via `YoVault.manage(...)`.
///           - All ether.fi calls use the vault as `recipient` (or transitively, via adapter custody
///             followed by a forward to the vault).
///           - Each call leaks zero new ETH / WETH / weETH / allowances. eETH is a rebasing share token, so
///             `wrap` and each withdraw request can strand about 1 wei of eETH; that dust and all
///             pre-existing dust is recoverable by registered YO vaults via `rescue` / `rescueETH`
///             (see {YoAdapterBase}).
///           - `receive` accepts ETH only from WETH (on `withdraw`) and the WithdrawRequestNFT (on
///             `claimWithdraw`); all other senders revert. Prevents stray-ETH custody.
///           - `_requests[vault]` is the only state. It holds the id and the request time of every request
///             that `vault` made through this adapter and did not claim through it. Only `requestWithdraw`
///             adds an id; only `claimWithdraw` and `pruneRequestIds` remove one.
///           - The ether.fi addresses are read from weETH at construction, so the four contracts always
///             agree with each other.
contract YoEtherFiAdapter is YoAdapterBase, IYoEtherFiAdapter {
    using EnumerableMap for EnumerableMap.UintToUintMap;
    using SafeERC20 for IERC20;

    /// @inheritdoc IYoEtherFiAdapter
    uint256 public constant MAX_REQUESTS_PER_CALL = 20;

    IWeETH public immutable weETH;
    IERC20 public immutable eETH;
    IEtherFiLiquidityPool public immutable liquidityPool;
    IEtherFiWithdrawRequestNFT public immutable withdrawRequestNFT;
    IWETH9 public immutable weth;
    address public immutable referral;

    /// @dev Request id => block timestamp of the request, for each vault.
    mapping(address vault => EnumerableMap.UintToUintMap requests) private _requests;

    constructor(IWeETH _weETH, IWETH9 _weth, address _referral, IYoRegistry _yoRegistry) YoAdapterBase(_yoRegistry) {
        weETH = _weETH;
        eETH = IERC20(_weETH.eETH());
        liquidityPool = IEtherFiLiquidityPool(_weETH.liquidityPool());
        withdrawRequestNFT = IEtherFiWithdrawRequestNFT(liquidityPool.withdrawRequestNFT());
        weth = _weth;
        referral = _referral;
    }

    /// @dev Accept ETH only from WETH and the WithdrawRequestNFT. Anything else is a bug or attack.
    receive() external payable {
        if (msg.sender != address(weth) && msg.sender != address(withdrawRequestNFT)) {
            revert UnexpectedETH(msg.sender);
        }
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      DEPOSIT
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoEtherFiAdapter
    function deposit(uint256 wethAmount) external nonReentrant returns (uint256 weETHReceived) {
        if (wethAmount == 0) {
            revert InvalidAmount();
        }
        address vault = msg.sender;

        uint256 eETHBefore = eETH.balanceOf(address(this));
        uint256 weETHBefore = weETH.balanceOf(address(this));

        IERC20(address(weth)).safeTransferFrom(vault, address(this), wethAmount);
        weth.withdraw(wethAmount);

        // The pool mints eETH shares to msg.sender (the adapter). Return value is shares, not eETH tokens.
        liquidityPool.deposit{ value: wethAmount }(referral);

        // Wrap only the eETH that this call minted. Pre-existing eETH dust stays put.
        uint256 eETHMinted = eETH.balanceOf(address(this)) - eETHBefore;
        eETH.forceApprove(address(weETH), eETHMinted);
        weETH.wrap(eETHMinted);
        eETH.forceApprove(address(weETH), 0);

        weETHReceived = weETH.balanceOf(address(this)) - weETHBefore;
        if (weETHReceived == 0) {
            revert NoTransfer();
        }
        IERC20(address(weETH)).safeTransfer(vault, weETHReceived);

        emit Deposited(vault, wethAmount, weETHReceived);
        _emitAction(address(weETH), address(weth), AdapterDirection.Deposit, wethAmount);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                  REQUEST WITHDRAW
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoEtherFiAdapter
    function requestWithdraw(uint256 weETHAmount) external nonReentrant returns (uint256[] memory requestIds) {
        if (weETHAmount == 0) {
            revert InvalidAmount();
        }
        address vault = msg.sender;

        uint256 eETHBefore = eETH.balanceOf(address(this));

        IERC20(address(weETH)).safeTransferFrom(vault, address(this), weETHAmount);
        weETH.unwrap(weETHAmount);

        // Request only the eETH that this call unwrapped (handles the rebasing rounding of eETH).
        uint256 remaining = eETH.balanceOf(address(this)) - eETHBefore;
        if (remaining == 0) {
            revert NoTransfer();
        }

        // Smallest number of requests that are each at most the pool maximum, in equal chunks. With a
        // remainder-last split, the last request could be below the pool minimum.
        uint256 count = Math.ceilDiv(remaining, liquidityPool.maxWithdrawAmount());
        if (count > MAX_REQUESTS_PER_CALL) {
            revert TooManyRequests(count, MAX_REQUESTS_PER_CALL);
        }
        uint256 chunk = Math.ceilDiv(remaining, count);

        eETH.forceApprove(address(liquidityPool), remaining);
        requestIds = new uint256[](count);
        for (uint256 i = 0; i < count; ++i) {
            uint256 eETHAmount = Math.min(chunk, remaining);
            remaining -= eETHAmount;

            uint256 requestId = liquidityPool.requestWithdraw(vault, eETHAmount);
            requestIds[i] = requestId;
            _requests[vault].set(requestId, block.timestamp);

            emit WithdrawRequested(vault, requestId, eETHAmount, withdrawRequestNFT.getRequest(requestId).shareOfEEth);
        }
        eETH.forceApprove(address(liquidityPool), 0);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                   CLAIM WITHDRAW
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoEtherFiAdapter
    function claimWithdraw(uint256 requestId) external nonReentrant returns (uint256 wethReceived) {
        address vault = msg.sender;

        uint256 ethBalBefore = address(this).balance;

        // Pull NFT from the vault. Vault must have set approval-for-all on the adapter at onboarding.
        withdrawRequestNFT.transferFrom(vault, address(this), requestId);

        // Adapter is now the NFT owner; claimWithdraw sends ETH to the owner (adapter).
        withdrawRequestNFT.claimWithdraw(requestId);
        wethReceived = address(this).balance - ethBalBefore;
        if (wethReceived == 0) {
            revert NoTransfer();
        }

        weth.deposit{ value: wethReceived }();
        IERC20(address(weth)).safeTransfer(vault, wethReceived);

        _requests[vault].remove(requestId);
        emit WithdrawClaimed(vault, requestId, wethReceived);
        _emitAction(address(withdrawRequestNFT), address(weth), AdapterDirection.Withdraw, wethReceived);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                    REQUEST IDS
    //////////////////////////////////////////////////////////////////////////*/

    /// @inheritdoc IYoEtherFiAdapter
    function pruneRequestIds(
        address vault,
        uint256[] calldata requestIds
    )
        external
        nonReentrant
        returns (uint256 removed)
    {
        EnumerableMap.UintToUintMap storage requests = _requests[vault];
        for (uint256 i = 0; i < requestIds.length; ++i) {
            uint256 requestId = requestIds[i];
            // A claim deletes the request record and burns the NFT, so `ownerOf` is read only for a
            // request that exists.
            bool dead = withdrawRequestNFT.getRequest(requestId).shareOfEEth == 0
                || withdrawRequestNFT.ownerOf(requestId) != vault;
            if (dead && requests.remove(requestId)) {
                ++removed;
                emit RequestIdPruned(vault, requestId);
            }
        }
    }

    /// @inheritdoc IYoEtherFiAdapter
    function requestIdCountOf(address vault) external view returns (uint256) {
        return _requests[vault].length();
    }

    /// @inheritdoc IYoEtherFiAdapter
    function requestIdsOf(
        address vault,
        uint256 offset,
        uint256 limit
    )
        external
        view
        returns (uint256[] memory ids, uint256[] memory requestedAt)
    {
        EnumerableMap.UintToUintMap storage all = _requests[vault];
        uint256 length = all.length();
        if (offset >= length) {
            return (ids, requestedAt);
        }
        uint256 count = Math.min(limit, length - offset);
        ids = new uint256[](count);
        requestedAt = new uint256[](count);
        for (uint256 i = 0; i < count; ++i) {
            (ids[i], requestedAt[i]) = all.at(offset + i);
        }
    }
}
