// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { ERC721 } from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { Pausable } from "@openzeppelin/contracts/utils/Pausable.sol";

import { IEtherFiWithdrawRequestNFT } from "src/interfaces/external/IEtherFiWithdrawRequestNFT.sol";

import { MockEtherFiLiquidityPool } from "./MockEtherFiLiquidityPool.sol";

/// @notice ether.fi `WithdrawRequestNFT` stand-in. The pool mints a request; `finalizeRequests` (in place
///         of `EtherFiAdmin`) freezes the pool rate for the newly finalized ids; `claimWithdraw` is
///         permissionless and pays the NFT owner `min(amountOfEEth, shareOfEEth * frozenRate / 1e18)`
///         from this contract's ETH balance (fund it in the test set-up).
/// @dev    Mirrors mainnet: a claim burns the NFT, deletes the request record and burns the request's
///         eETH shares (so it reverts while eETH is paused); `invalidateRequest` (in place of the
///         guardian) works only on ids that are not finalized; an invalid request cannot be transferred.
contract MockEtherFiWithdrawRequestNFT is ERC721, Pausable {
    error IncorrectCaller();
    error RequestNotValid();
    error RequestNotFinalized();
    error CannotUndoFinalization();
    error CannotFinalizeFutureRequests();
    error CannotInvalidateFinalizedRequest();
    /// @dev Mainnet lets only the upgrade timelock move an invalid request.
    error InvalidRequestNotTransferable();
    error EthTransferFailed();

    MockEtherFiLiquidityPool public immutable liquidityPool;

    uint256 public nextRequestId = 1;
    uint256 public lastFinalizedRequestId;
    mapping(uint256 requestId => uint256 rate) public frozenRateFor;
    mapping(uint256 requestId => IEtherFiWithdrawRequestNFT.WithdrawRequest request) private _requests;

    constructor() ERC721("Withdraw Request NFT", "WithdrawRequestNFT") {
        liquidityPool = MockEtherFiLiquidityPool(msg.sender);
    }

    receive() external payable { }

    function requestWithdraw(
        uint96 amountOfEEth,
        uint96 shareOfEEth,
        address recipient
    )
        external
        whenNotPaused
        returns (uint256 requestId)
    {
        if (msg.sender != address(liquidityPool)) {
            revert IncorrectCaller();
        }
        requestId = nextRequestId++;
        _requests[requestId] = IEtherFiWithdrawRequestNFT.WithdrawRequest(amountOfEEth, shareOfEEth, true, 0);
        _safeMint(recipient, requestId);
    }

    function claimWithdraw(uint256 tokenId) external {
        address recipient = ownerOf(tokenId);
        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = _requests[tokenId];
        if (!request.isValid) {
            revert RequestNotValid();
        }
        uint256 amount = getClaimableAmount(tokenId);

        _burn(tokenId);
        delete _requests[tokenId];

        liquidityPool.withdraw(amount, request.shareOfEEth);
        (bool ok,) = recipient.call{ value: amount }("");
        if (!ok) {
            revert EthTransferFailed();
        }
    }

    function getClaimableAmount(uint256 tokenId) public view returns (uint256) {
        if (tokenId > lastFinalizedRequestId) {
            revert RequestNotFinalized();
        }
        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = _requests[tokenId];
        return Math.min(request.amountOfEEth, Math.mulDiv(request.shareOfEEth, frozenRateFor[tokenId], 1e18));
    }

    function getRequest(uint256 requestId) external view returns (IEtherFiWithdrawRequestNFT.WithdrawRequest memory) {
        return _requests[requestId];
    }

    /*//////////////////////////////////////////////////////////////////////////
                                    TEST HELPERS
    //////////////////////////////////////////////////////////////////////////*/

    /// @notice Finalize the ids up to `requestId` at the current pool rate (`EtherFiAdmin`).
    function finalizeRequests(uint256 requestId) external {
        if (requestId < lastFinalizedRequestId) {
            revert CannotUndoFinalization();
        }
        if (requestId >= nextRequestId) {
            revert CannotFinalizeFutureRequests();
        }
        uint256 rate = liquidityPool.amountPerShareCeil();
        for (uint256 id = lastFinalizedRequestId + 1; id <= requestId; ++id) {
            frozenRateFor[id] = rate;
        }
        lastFinalizedRequestId = requestId;
    }

    /// @notice Invalidate a request that is not finalized (ether.fi guardian).
    function invalidateRequest(uint256 requestId) external {
        if (requestId <= lastFinalizedRequestId) {
            revert CannotInvalidateFinalizedRequest();
        }
        _requireOwned(requestId);
        if (!_requests[requestId].isValid) {
            revert RequestNotValid();
        }
        _requests[requestId].isValid = false;
    }

    /// @notice Pause or unpause `requestWithdraw`.
    function setPaused(bool paused_) external {
        if (paused_) {
            _pause();
        } else {
            _unpause();
        }
    }

    function _update(address to, uint256 tokenId, address auth) internal override returns (address from) {
        from = super._update(to, tokenId, auth);
        if (!_requests[tokenId].isValid) {
            revert InvalidRequestNotTransferable();
        }
    }
}
