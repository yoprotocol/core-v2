// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @notice Subset of ether.fi's `WeETH` interface used by `YoEtherFiAdapter`.
/// @dev    Source of truth: https://github.com/etherfi-protocol/smart-contracts (`src/core/WeETH.sol`).
///         Mainnet proxy: 0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee. weETH is non-rebasing: 1 weETH is 1
///         eETH share.
interface IWeETH is IERC20 {
    /// @notice Pull `eETHAmount` of eETH from `msg.sender` and mint `sharesForAmount(eETHAmount)` weETH.
    function wrap(uint256 eETHAmount) external returns (uint256 weETHAmount);

    /// @notice Burn `weETHAmount` of weETH from `msg.sender` and send `amountForShare(weETHAmount)` eETH.
    function unwrap(uint256 weETHAmount) external returns (uint256 eETHAmount);

    /// @notice The eETH token that this wrapper holds.
    function eETH() external view returns (address);

    /// @notice The ether.fi `LiquidityPool` that this wrapper reads the rate from.
    function liquidityPool() external view returns (address);

    /// @notice eETH value of 1e18 weETH.
    function getRate() external view returns (uint256);
}
