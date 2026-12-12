// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC721Errors } from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import { YoEtherFiAdapter } from "src/adapters/etherfi/YoEtherFiAdapter.sol";
import { IEtherFiLiquidityPool } from "src/interfaces/external/IEtherFiLiquidityPool.sol";
import { IEtherFiWithdrawRequestNFT } from "src/interfaces/external/IEtherFiWithdrawRequestNFT.sol";
import { IWeETH } from "src/interfaces/external/IWeETH.sol";
import { IWETH9 } from "src/interfaces/external/IWETH9.sol";

import { MockEETH } from "../../../../mocks/MockEETH.sol";
import { MockEtherFiLiquidityPool } from "../../../../mocks/MockEtherFiLiquidityPool.sol";
import { MockEtherFiWithdrawRequestNFT } from "../../../../mocks/MockEtherFiWithdrawRequestNFT.sol";
import { MockWeETH } from "../../../../mocks/MockWeETH.sol";
import { MockWETH9 } from "../../../../mocks/MockWETH9.sol";
import { Fork_Test } from "../../../fork/Fork_Test.t.sol";

/// @notice Deterministic end-to-end test (no fork) of a third-party claim through the real `YoVault`: the
///         vault deposits and requests through `manage`, a third party claims the finalized request on the
///         NFT, so the vault receives raw ETH and the adapter claim reverts. The operator then wraps the ETH
///         with a `manage` call to `WETH.deposit` with value, and anyone prunes the dead id. Reuses
///         {Fork_Test._deployStack} to get a real `YoVault` + authority stack locally.
contract ClaimWithdrawViaManageEtherFiTest is Fork_Test {
    uint256 internal constant AMOUNT = 10 ether;

    MockWETH9 internal weth;
    MockEtherFiLiquidityPool internal pool;
    MockEETH internal eETH;
    MockWeETH internal weETH;
    MockEtherFiWithdrawRequestNFT internal nft;
    YoEtherFiAdapter internal adapter;

    function setUp() public {
        weth = new MockWETH9();
        _deployStack(IERC20(address(weth)), "Yo ETH Vault", "yoETH");

        pool = new MockEtherFiLiquidityPool();
        eETH = pool.eETH();
        nft = pool.withdrawRequestNFT();
        weETH = new MockWeETH(IEtherFiLiquidityPool(address(pool)), IERC20(address(eETH)));
        vm.deal(address(nft), 1000 ether);
        adapter = new YoEtherFiAdapter(IWeETH(address(weETH)), IWETH9(address(weth)), address(0), yoRegistry);

        // Onboarding: WETH and weETH approvals through the registry, NFT approval for all through `manage`.
        _vaultApprove(IERC20(address(weth)), address(adapter), type(uint256).max);
        _vaultApprove(IERC20(address(weETH)), address(adapter), type(uint256).max);
        _opManage(address(nft), abi.encodeCall(IEtherFiWithdrawRequestNFT.setApprovalForAll, (address(adapter), true)));

        vm.deal(address(this), AMOUNT);
        weth.deposit{ value: AMOUNT }();
        weth.transfer(address(yoVault), AMOUNT);
    }

    function test_ThirdPartyClaim_VaultWrapsTheRawETH() external {
        _opManage(address(adapter), abi.encodeCall(YoEtherFiAdapter.deposit, (AMOUNT)));
        uint256 weETHAmount = weETH.balanceOf(address(yoVault));
        bytes memory ret = _opManage(address(adapter), abi.encodeCall(YoEtherFiAdapter.requestWithdraw, (weETHAmount)));
        uint256 requestId = abi.decode(ret, (uint256[]))[0];
        assertEq(nft.ownerOf(requestId), address(yoVault), "vault owns the NFT");
        nft.finalizeRequests(requestId);
        uint256 payout = nft.getClaimableAmount(requestId);

        // A third party claims: the NFT pays the owner, the vault, in raw ETH.
        vm.prank(users.alice);
        nft.claimWithdraw(requestId);
        assertEq(address(yoVault).balance, payout, "vault ETH");

        // The claim through the adapter now fails at the NFT pull.
        authority.setAllowed(users.operator, address(adapter), YoEtherFiAdapter.claimWithdraw.selector, true);
        vm.prank(users.operator);
        vm.expectRevert(abi.encodeWithSelector(IERC721Errors.ERC721NonexistentToken.selector, requestId));
        yoVault.manage(address(adapter), abi.encodeCall(YoEtherFiAdapter.claimWithdraw, (requestId)), 0);

        // The operator wraps the raw ETH into WETH, the vault asset.
        uint256 wethBefore = weth.balanceOf(address(yoVault));
        authority.setAllowed(users.operator, address(weth), IWETH9.deposit.selector, true);
        vm.prank(users.operator);
        yoVault.manage(address(weth), abi.encodeCall(IWETH9.deposit, ()), payout);
        assertEq(weth.balanceOf(address(yoVault)), wethBefore + payout, "vault WETH");
        assertEq(address(yoVault).balance, 0, "vault ETH after the wrap");

        // Anyone prunes the dead id.
        uint256[] memory ids = new uint256[](1);
        ids[0] = requestId;
        assertEq(adapter.pruneRequestIds(address(yoVault), ids), 1, "pruned");
        assertEq(adapter.requestIdCountOf(address(yoVault)), 0, "count");
    }
}
