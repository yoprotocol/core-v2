// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { ERC20 } from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { SafeERC20 } from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import { IEtherFiLiquidityPool } from "src/interfaces/external/IEtherFiLiquidityPool.sol";

/// @notice ether.fi weETH stand-in: 1 weETH is 1 eETH share. `wrap` mints `sharesForAmount(eETHAmount)`
///         weETH and pulls `eETHAmount` eETH; `unwrap` burns weETH and sends `amountForShare(weETHAmount)`
///         eETH, as on mainnet.
contract MockWeETH is ERC20 {
    using SafeERC20 for IERC20;

    error ZeroAmount();

    IEtherFiLiquidityPool public immutable liquidityPool;
    IERC20 public immutable eETH;

    constructor(IEtherFiLiquidityPool _liquidityPool, IERC20 _eETH) ERC20("Wrapped eETH", "weETH") {
        liquidityPool = _liquidityPool;
        eETH = _eETH;
    }

    function wrap(uint256 eETHAmount) external returns (uint256 weETHAmount) {
        if (eETHAmount == 0) {
            revert ZeroAmount();
        }
        weETHAmount = liquidityPool.sharesForAmount(eETHAmount);
        eETH.safeTransferFrom(msg.sender, address(this), eETHAmount);
        _mint(msg.sender, weETHAmount);
    }

    function unwrap(uint256 weETHAmount) external returns (uint256 eETHAmount) {
        if (weETHAmount == 0) {
            revert ZeroAmount();
        }
        eETHAmount = liquidityPool.amountForShare(weETHAmount);
        _burn(msg.sender, weETHAmount);
        eETH.safeTransfer(msg.sender, eETHAmount);
    }

    function getRate() external view returns (uint256) {
        return liquidityPool.amountForShare(1 ether);
    }
}
