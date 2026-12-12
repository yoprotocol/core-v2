// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @notice Immutable adapter that brokers ether.fi weETH deposit / withdraw request / claim on behalf of a
///         vault.
/// @dev    Functions are intended to be invoked exclusively via `YoVault.manage(...)` so that
///         `msg.sender == vault` inside the adapter and the hardcoded `recipient` / `owner` arguments
///         resolve to the vault.
///
///         APPROVALS REQUIRED (set per-vault by the multisig at onboarding time):
///           - **Deposit**:      vault approves adapter on WETH (via `approveToken`).
///           - **Withdraw req**: vault approves adapter on weETH (via `approveToken`).
///           - **Claim**:        vault approves adapter for the WithdrawRequestNFT ERC-721 via
///             `setApprovalForAll(adapter, true)`. The multisig does this once at setup; there is no
///             `approveToken` analogue for ERC-721 in this codebase.
///
///         ASYNC FLOW: withdraw is two-step. `requestWithdraw` mints one or more NFTs to the vault; a request
///         settles after ether.fi finalizes it (with an oracle report, typically 1-3 days on mainnet). The
///         vault then calls `claimWithdraw(requestId)` to redeem ETH (returned to the vault as WETH).
///
///         REQUEST IDS: the WithdrawRequestNFT is not enumerable, so the adapter records the id and the
///         block timestamp of every request that a vault makes (`requestIdCountOf` / `requestIdsOf`).
///         `requestWithdraw` adds ids and `claimWithdraw` removes the claimed id. The order of the list is not
///         stable. The list can hold a dead id: a request that a third party claimed (its `getRequest(id)` is
///         all zero), or an NFT that the vault no longer owns. A reader must skip those ids;
///         `pruneRequestIds` removes them.
///
///         SECURITY ASSUMPTIONS:
///           - ether.fi can blacklist the vault or the adapter. A blacklisted address blocks deposits,
///             requests, claims and NFT transfers.
///           - `WithdrawRequestNFT.claimWithdraw` is permissionless and pays the NFT owner. A third party
///             can thus claim a finalized request while the vault holds the NFT: the vault receives raw
///             ETH, the NFT is burned, and `claimWithdraw` on this adapter reverts for that request. The
///             vault recovers with a `manage` call to `WETH.deposit` with the ETH as value.
///           - An ether.fi guardian can invalidate a request that is not finalized. The NFT of an invalid
///             request is not transferable, so `claimWithdraw` reverts at the NFT pull.
interface IYoEtherFiAdapter {
    error InvalidAmount();
    error NoTransfer();
    error TooManyRequests(uint256 count, uint256 max);
    error UnexpectedETH(address sender);

    /// @notice Emitted on every successful `deposit`.
    /// @param  vault       The calling vault.
    /// @param  wethAmount  WETH pulled from the vault.
    /// @param  weETHAmount weETH paid to the vault.
    event Deposited(address indexed vault, uint256 wethAmount, uint256 weETHAmount);

    /// @notice Emitted for each withdraw request that `requestWithdraw` makes.
    /// @param  vault      The calling vault, which owns the minted `WithdrawRequestNFT`.
    /// @param  requestId  Id of the minted `WithdrawRequestNFT`.
    /// @param  eETHAmount eETH that the request is for (`amountOfEEth` of the request). The claim pays at
    ///                    most this amount of ETH.
    /// @param  eETHShares eETH shares of the request (`shareOfEEth`). The claim pays at most the value of
    ///                    these shares at the rate that the finalization freezes.
    event WithdrawRequested(address indexed vault, uint256 indexed requestId, uint256 eETHAmount, uint256 eETHShares);

    /// @notice Emitted on every successful `claimWithdraw`.
    /// @param  vault      The calling vault.
    /// @param  requestId  Id of the claimed (burned) `WithdrawRequestNFT`.
    /// @param  wethAmount WETH paid to the vault.
    event WithdrawClaimed(address indexed vault, uint256 indexed requestId, uint256 wethAmount);

    /// @notice Emitted for each dead id that `pruneRequestIds` removes from the request id list of `vault`.
    /// @param  vault     The vault whose list held the id.
    /// @param  requestId The removed request id.
    event RequestIdPruned(address indexed vault, uint256 indexed requestId);

    /// @notice Maximum number of withdraw requests that one `requestWithdraw` call makes.
    function MAX_REQUESTS_PER_CALL() external view returns (uint256);

    /// @notice Deposit `wethAmount` of WETH for weETH on behalf of the calling vault.
    /// @dev    Adapter unwraps WETH → ETH → `LiquidityPool.deposit` → `weETH.wrap` and forwards the minted
    ///         weETH to the vault. Emits `Deposited` and `AdapterAction(Deposit)`.
    function deposit(uint256 wethAmount) external returns (uint256 weETHReceived);

    /// @notice Queue a withdrawal of `weETHAmount` of weETH. The NFT receipts are minted directly to the
    ///         calling vault.
    /// @dev    Adapter unwraps weETH → eETH once and splits the eETH into the smallest number of equal
    ///         requests that are each at most `LiquidityPool.maxWithdrawAmount()` (read at call time). There
    ///         is no remainder: the requests sum to the unwrapped eETH, and the last request is at most
    ///         `count - 1` wei smaller than the others. The call reverts, and the vault keeps its weETH,
    ///         when a request is below `LiquidityPool.minWithdrawAmount()`
    ///         (`InvalidWithdrawalAmount` from the pool) or when the split needs more than
    ///         `MAX_REQUESTS_PER_CALL` requests (`TooManyRequests`). Emits `WithdrawRequested` for each
    ///         request.
    function requestWithdraw(uint256 weETHAmount) external returns (uint256[] memory requestIds);

    /// @notice Claim a finalized withdraw request. Adapter pulls the NFT from the calling vault, redeems it
    ///         for ETH, wraps to WETH, and forwards the WETH to the vault.
    /// @dev    Caller (the vault) MUST have called `WithdrawRequestNFT.setApprovalForAll(adapter, true)` at
    ///         onboarding time. The payout can be lower than the eETH requested (a negative rebase before
    ///         finalization). Emits `WithdrawClaimed` and `AdapterAction(Withdraw)`.
    function claimWithdraw(uint256 requestId) external returns (uint256 wethReceived);

    /// @notice Remove dead ids from the request id list of `vault`. Permissionless.
    /// @dev    An id is dead when its request record is deleted (the request was claimed) or when `vault`
    ///         does not own its NFT. Ids that are live or not in the list are skipped. Emits
    ///         `RequestIdPruned` for each id removed.
    /// @return removed Number of ids removed.
    function pruneRequestIds(address vault, uint256[] calldata requestIds) external returns (uint256 removed);

    /// @notice Number of request ids recorded for `vault`.
    function requestIdCountOf(address vault) external view returns (uint256);

    /// @notice A page of the request ids recorded for `vault`, each with its request time.
    /// @dev    Never reverts on its bounds: an `offset` at or past the count returns empty arrays, and a
    ///         `limit` past the end returns the ids up to the end. Read the count and all pages at one block.
    /// @param  vault       The vault whose requests to list.
    /// @param  offset      Index of the first id to return.
    /// @param  limit       Maximum number of ids to return.
    /// @return ids         The request ids from `offset`, at most `limit`.
    /// @return requestedAt Block timestamp of the `requestWithdraw` call that made `ids[i]`.
    function requestIdsOf(
        address vault,
        uint256 offset,
        uint256 limit
    )
        external
        view
        returns (uint256[] memory ids, uint256[] memory requestedAt);
}
