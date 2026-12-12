// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @notice Subset of ether.fi's `LiquidityPool` interface used by `YoEtherFiAdapter`. Inlined here so the
///         contract tree doesn't pull a full ether.fi dependency.
/// @dev    Source of truth: https://github.com/etherfi-protocol/smart-contracts (`src/core/LiquidityPool.sol`).
///         Mainnet proxy: 0x308861A430be4cce5502d0A12724771Fc6DaF216.
interface IEtherFiLiquidityPool {
    /// @notice Deposit ETH for eETH. Mints eETH shares to `msg.sender`.
    /// @dev    Reverts while the pool is paused and when `msg.sender` is blacklisted.
    /// @return shares Amount of eETH shares minted (NOT eETH tokens).
    function deposit(address referral) external payable returns (uint256 shares);

    /// @notice Pull `amount` of eETH from `msg.sender` and mint a `WithdrawRequestNFT` to `recipient`.
    /// @dev    Reverts with `InvalidWithdrawalAmount` unless `minWithdrawAmount <= amount <=
    ///         maxWithdrawAmount`. Reverts while the pool or the NFT is paused, and when `msg.sender` or
    ///         `recipient` is blacklisted. `recipient` must be an ERC-721 receiver (`_safeMint`).
    /// @return requestId Id of the minted `WithdrawRequestNFT`.
    function requestWithdraw(address recipient, uint256 amount) external returns (uint256 requestId);

    /// @notice The `WithdrawRequestNFT` that this pool mints requests on.
    function withdrawRequestNFT() external view returns (address);

    /// @notice eETH amount for `share` eETH shares, rounded down.
    function amountForShare(uint256 share) external view returns (uint256);

    /// @notice eETH shares for `amount` of eETH, rounded down.
    function sharesForAmount(uint256 amount) external view returns (uint256);

    function minWithdrawAmount() external view returns (uint256);

    function maxWithdrawAmount() external view returns (uint256);
}
