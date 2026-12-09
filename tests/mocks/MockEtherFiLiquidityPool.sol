// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { Pausable } from "@openzeppelin/contracts/utils/Pausable.sol";

import { MockEETH } from "./MockEETH.sol";
import { MockEtherFiWithdrawRequestNFT } from "./MockEtherFiWithdrawRequestNFT.sol";

/// @notice ether.fi `LiquidityPool` stand-in. Holds `totalPooledEther`; eETH holds the shares. Deploys
///         its eETH and its `WithdrawRequestNFT`, and seeds the pool at a rate of 10/9 ETH per share, so
///         the share math rounds as on mainnet.
/// @dev    Mirrors the mainnet rounding: `deposit` mints `msg.value * totalShares / totalPooledEther`
///         shares (before the deposit), `sharesForAmount` and `amountForShare` round down, and
///         `amountPerShareCeil` rounds up. `setTotalPooledEther` stands in for an oracle rebase.
contract MockEtherFiLiquidityPool is Pausable {
    error IncorrectCaller();
    error InvalidAmount();
    error InvalidShareAmount();
    error InvalidWithdrawalAmount();

    /// @dev Holder of the seed shares, so that the rate is not 1:1.
    address public constant SEED_HOLDER = address(0xdead);
    uint256 public constant SEED_SHARES = 900_000 ether;
    uint256 public constant SEED_ETHER = 1_000_000 ether;

    MockEETH public immutable eETH;
    MockEtherFiWithdrawRequestNFT public immutable withdrawRequestNFT;

    uint256 public totalPooledEther;
    uint256 public minWithdrawAmount = 0.001 ether;
    uint256 public maxWithdrawAmount = 1000 ether;

    constructor() {
        eETH = new MockEETH();
        withdrawRequestNFT = new MockEtherFiWithdrawRequestNFT();
        eETH.mintShares(SEED_HOLDER, SEED_SHARES);
        totalPooledEther = SEED_ETHER;
    }

    function deposit(
        address /* referral */
    )
        external
        payable
        whenNotPaused
        returns (uint256 share)
    {
        share = totalPooledEther == 0 ? msg.value : Math.mulDiv(msg.value, eETH.totalShares(), totalPooledEther);
        if (msg.value == 0 || share == 0) {
            revert InvalidAmount();
        }
        totalPooledEther += msg.value;
        eETH.mintShares(msg.sender, share);
    }

    function requestWithdraw(address recipient, uint256 amount) external whenNotPaused returns (uint256) {
        if (amount == 0 || amount < minWithdrawAmount || amount > maxWithdrawAmount) {
            revert InvalidWithdrawalAmount();
        }
        uint256 share = sharesForAmount(amount);
        if (share == 0) {
            revert InvalidShareAmount();
        }
        eETH.transferFrom(msg.sender, address(withdrawRequestNFT), amount);
        return withdrawRequestNFT.requestWithdraw(uint96(amount), uint96(share), recipient);
    }

    /// @notice Settle a claim of the NFT: burn the full shares of the request and remove the paid ETH.
    function withdraw(uint256 amount, uint256 share) external {
        if (msg.sender != address(withdrawRequestNFT)) {
            revert IncorrectCaller();
        }
        if (amount == 0 || share == 0) {
            revert InvalidAmount();
        }
        totalPooledEther -= amount;
        eETH.burnShares(msg.sender, share);
    }

    function sharesForAmount(uint256 amount) public view returns (uint256) {
        if (totalPooledEther == 0) {
            return 0;
        }
        return Math.mulDiv(amount, eETH.totalShares(), totalPooledEther);
    }

    function amountForShare(uint256 share) public view returns (uint256) {
        uint256 totalShares = eETH.totalShares();
        if (totalShares == 0) {
            return 0;
        }
        return Math.mulDiv(share, totalPooledEther, totalShares);
    }

    /// @notice ETH value of 1e18 shares, rounded up. The NFT freezes this rate at finalization.
    function amountPerShareCeil() external view returns (uint256) {
        uint256 totalShares = eETH.totalShares();
        if (totalShares == 0) {
            return 0;
        }
        return Math.mulDiv(1e18, totalPooledEther, totalShares, Math.Rounding.Ceil);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                    TEST HELPERS
    //////////////////////////////////////////////////////////////////////////*/

    /// @notice Set the pooled ether (a positive or negative rebase of every eETH balance).
    function setTotalPooledEther(uint256 amount) external {
        totalPooledEther = amount;
    }

    function setMinWithdrawAmount(uint256 amount) external {
        minWithdrawAmount = amount;
    }

    function setMaxWithdrawAmount(uint256 amount) external {
        maxWithdrawAmount = amount;
    }

    /// @notice Pause or unpause `deposit` and `requestWithdraw`.
    function setPaused(bool paused_) external {
        if (paused_) {
            _pause();
        } else {
            _unpause();
        }
    }
}
