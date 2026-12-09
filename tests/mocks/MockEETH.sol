// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { Pausable } from "@openzeppelin/contracts/utils/Pausable.sol";

import { IEtherFiLiquidityPool } from "src/interfaces/external/IEtherFiLiquidityPool.sol";

/// @notice ether.fi eETH stand-in: a rebasing share token. `balanceOf` is the value of the holder's shares
///         at the pool rate (rounded down). A transfer of `amount` moves `sharesForAmount(amount)` shares
///         (rounded down), so a transfer can strand 1-2 wei, as on mainnet. `transferFrom` always decreases
///         the allowance by `amount`, also for an infinite allowance.
/// @dev    Deployed by {MockEtherFiLiquidityPool}, which alone mints and burns shares.
contract MockEETH is IERC20, Pausable {
    error IncorrectCaller();
    error TransferAmountExceedsAllowance();
    error TransferAmountExceedsBalance();
    error BurnAmountExceedsBalance();

    IEtherFiLiquidityPool public immutable liquidityPool;

    mapping(address account => uint256 share) public shares;
    uint256 public totalShares;
    mapping(address owner => mapping(address spender => uint256 amount)) public allowance;

    constructor() {
        liquidityPool = IEtherFiLiquidityPool(msg.sender);
    }

    modifier onlyPool() {
        if (msg.sender != address(liquidityPool)) {
            revert IncorrectCaller();
        }
        _;
    }

    function totalSupply() external view returns (uint256) {
        return liquidityPool.amountForShare(totalShares);
    }

    function balanceOf(address account) external view returns (uint256) {
        return liquidityPool.amountForShare(shares[account]);
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        emit Approval(msg.sender, spender, amount);
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _transfer(msg.sender, to, amount);
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 current = allowance[from][msg.sender];
        if (current < amount) {
            revert TransferAmountExceedsAllowance();
        }
        allowance[from][msg.sender] = current - amount;
        _transfer(from, to, amount);
        return true;
    }

    function mintShares(address account, uint256 share) external onlyPool whenNotPaused {
        shares[account] += share;
        totalShares += share;
    }

    function burnShares(address account, uint256 share) external onlyPool whenNotPaused {
        if (shares[account] < share) {
            revert BurnAmountExceedsBalance();
        }
        shares[account] -= share;
        totalShares -= share;
    }

    /// @notice Test helper: pause or unpause transfers, mints and burns (ether.fi pauser).
    function setPaused(bool paused_) external {
        if (paused_) {
            _pause();
        } else {
            _unpause();
        }
    }

    function _transfer(address from, address to, uint256 amount) internal whenNotPaused {
        uint256 share = liquidityPool.sharesForAmount(amount);
        if (share > shares[from]) {
            revert TransferAmountExceedsBalance();
        }
        shares[from] -= share;
        shares[to] += share;
        emit Transfer(from, to, amount);
    }
}
