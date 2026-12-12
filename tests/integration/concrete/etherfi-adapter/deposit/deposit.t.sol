// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20Errors } from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { Pausable } from "@openzeppelin/contracts/utils/Pausable.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { IYoEtherFiAdapter } from "src/interfaces/IYoEtherFiAdapter.sol";

import { EtherFiAdapter_Integration_Test } from "../EtherFiAdapter.t.sol";

// solhint-disable-next-line contract-name-capwords
contract Deposit_EtherFiAdapter_Integration_Concrete_Test is EtherFiAdapter_Integration_Test {
    uint256 internal constant AMOUNT = 10 ether;

    function setUp() public override {
        super.setUp();
        _dealWETH(users.vault, 100 ether);
    }

    function test_WhenWethAmountZero() external {
        // it should revert with InvalidAmount
        vm.prank(users.vault);
        vm.expectRevert(IYoEtherFiAdapter.InvalidAmount.selector);
        etherFiAdapter.deposit(0);
    }

    function test_RevertGiven_TheVaultHasNotApprovedTheAdapterOnWETH() external {
        vm.prank(users.vault);
        mockWETH.approve(address(etherFiAdapter), 0);

        // it should revert
        vm.prank(users.vault);
        vm.expectPartialRevert(IERC20Errors.ERC20InsufficientAllowance.selector);
        etherFiAdapter.deposit(AMOUNT);
    }

    function test_RevertGiven_ThePoolIsPaused() external {
        mockEtherFiPool.setPaused(true);

        // it should revert
        vm.prank(users.vault);
        vm.expectRevert(Pausable.EnforcedPause.selector, address(mockEtherFiPool));
        etherFiAdapter.deposit(AMOUNT);
    }

    function test_GivenThePoolIsNotPaused() external {
        uint256 wethBefore = mockWETH.balanceOf(users.vault);
        // The pool mints `AMOUNT * totalShares / totalPooledEther` shares; the adapter wraps their eETH value,
        // and weETH mints `sharesForAmount` of that eETH (each rounded down).
        uint256 shares = mockEtherFiPool.sharesForAmount(AMOUNT);

        uint256 expected = mockEtherFiPool.sharesForAmount(mockEtherFiPool.amountForShare(shares));

        // it should emit Deposited
        vm.expectEmit(address(etherFiAdapter));
        emit IYoEtherFiAdapter.Deposited(users.vault, AMOUNT, expected);
        // it should emit AdapterAction
        vm.expectEmit(address(etherFiAdapter));
        emit YoAdapterBase.AdapterAction(
            users.vault,
            address(mockWeETH),
            address(mockWETH),
            YoAdapterBase.AdapterDirection.Deposit,
            AMOUNT
        );
        vm.prank(users.vault);
        uint256 weETHReceived = etherFiAdapter.deposit(AMOUNT);

        // it should send the weETH value of the deposit at the pool rate to the vault
        assertEq(mockWeETH.balanceOf(users.vault), expected, "vault weETH");
        assertApproxEqAbs(mockEtherFiPool.amountForShare(expected), AMOUNT, 3, "weETH value");
        // it should return the weETH received
        assertEq(weETHReceived, expected, "weETHReceived");
        // it should pull WETH from the vault
        assertEq(mockWETH.balanceOf(users.vault), wethBefore - AMOUNT, "vault WETH");

        // it should leave zero ETH, WETH, weETH and allowances in the adapter
        assertEq(address(etherFiAdapter).balance, 0, "adapter ETH");
        assertEq(mockWETH.balanceOf(address(etherFiAdapter)), 0, "adapter WETH");
        assertEq(mockWeETH.balanceOf(address(etherFiAdapter)), 0, "adapter weETH");
        assertEq(mockEETH.allowance(address(etherFiAdapter), address(mockWeETH)), 0, "eETH allowance");
        // it should leave at most 2 wei of eETH dust in the adapter
        assertLe(mockEETH.balanceOf(address(etherFiAdapter)), 2, "adapter eETH dust");
        // it should add no request id
        assertEq(etherFiAdapter.requestIdCountOf(users.vault), 0, "request ids");
    }

    function test_WhenARegisteredVaultCallsRescue() external {
        _dealEETH(address(etherFiAdapter), 1 ether);
        uint256 dust = mockEETH.balanceOf(address(etherFiAdapter));
        uint256 vaultBefore = mockEETH.balanceOf(users.vault);

        // it should send the eETH dust to the vault
        vm.expectEmit(address(etherFiAdapter));
        emit YoAdapterBase.Rescued(address(mockEETH), users.vault, dust);
        vm.prank(users.vault);
        uint256 rescued = etherFiAdapter.rescue(IERC20(address(mockEETH)));

        assertEq(rescued, dust, "rescued");
        // A transfer of eETH moves the shares of the amount, rounded down, so 1-2 wei can stay.
        assertApproxEqAbs(mockEETH.balanceOf(users.vault), vaultBefore + dust, 2, "vault eETH");
        assertLe(mockEETH.balanceOf(address(etherFiAdapter)), 2, "adapter eETH");
    }

    function test_WhenACallerThatIsNotARegisteredVaultCallsRescue() external {
        _dealEETH(address(etherFiAdapter), 1 ether);

        // it should revert with CallerNotYoVault
        vm.prank(users.eve);
        vm.expectRevert(abi.encodeWithSelector(YoAdapterBase.CallerNotYoVault.selector, users.eve));
        etherFiAdapter.rescue(IERC20(address(mockEETH)));
    }
}
