// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

/// @notice Subset of ether.fi's `WithdrawRequestNFT` interface used by `YoEtherFiAdapter`.
/// @dev    Source of truth: https://github.com/etherfi-protocol/smart-contracts
///         (`src/withdrawals/WithdrawRequestNFT.sol`). Mainnet proxy:
///         0x7d5706f6ef3F89B3951E23e557CDFBC3239D4E2c. Combines the claim method with the minimal ERC-721
///         surface (`ownerOf`, `transferFrom`, `setApprovalForAll`).
interface IEtherFiWithdrawRequestNFT {
    /// @notice A withdraw request. A claim deletes the record, so all fields of a claimed request are zero.
    struct WithdrawRequest {
        uint96 amountOfEEth;
        uint96 shareOfEEth;
        bool isValid;
        uint32 feeGwei;
    }

    /// @notice Burn a finalized, valid withdraw request and send its ETH to the NFT owner.
    /// @dev    Permissionless: any caller can settle a request, and the ETH always goes to the owner. Pays
    ///         `min(amountOfEEth, shareOfEEth * frozenRate / 1e18)`, where `frozenRate` is the pool rate at
    ///         the finalization of the request. Reverts with `RequestNotFinalized` or `RequestNotValid`,
    ///         while eETH is paused, and when the caller or the owner is blacklisted.
    function claimWithdraw(uint256 tokenId) external;

    /// @notice The stored request for `requestId`. Does not revert for an unknown or claimed id.
    function getRequest(uint256 requestId) external view returns (WithdrawRequest memory);

    // ERC-721 subset.
    function ownerOf(uint256 tokenId) external view returns (address);
    function transferFrom(address from, address to, uint256 tokenId) external;
    function setApprovalForAll(address operator, bool approved) external;
    function isApprovedForAll(address owner, address operator) external view returns (bool);
}
