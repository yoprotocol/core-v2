// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { Test } from "forge-std/src/Test.sol";

import { YoEtherFiAdapter } from "src/adapters/etherfi/YoEtherFiAdapter.sol";
import { IEtherFiLiquidityPool } from "src/interfaces/external/IEtherFiLiquidityPool.sol";
import { IEtherFiWithdrawRequestNFT } from "src/interfaces/external/IEtherFiWithdrawRequestNFT.sol";
import { IWeETH } from "src/interfaces/external/IWeETH.sol";
import { IWETH9 } from "src/interfaces/external/IWETH9.sol";
import { IYoApprovalRegistry } from "src/interfaces/IYoApprovalRegistry.sol";
import { IYoRegistry } from "src/interfaces/IYoRegistry.sol";
import { YoVault } from "src/YoVault.sol";

/// @dev The solmate `RolesAuthority` surface of the shared YO authority on Ethereum.
interface IRolesAuthorityLike {
    function doesUserHaveRole(address user, uint8 role) external view returns (bool);
    function doesRoleHaveCapability(uint8 role, address target, bytes4 functionSig) external view returns (bool);
    function canCall(address user, address target, bytes4 functionSig) external view returns (bool);
    function isCapabilityPublic(address target, bytes4 functionSig) external view returns (bool);
    function setRoleCapability(uint8 role, address target, bytes4 functionSig, bool enabled) external;
    function setPublicCapability(address target, bytes4 functionSig, bool enabled) external;
}

/// @dev Test-only part of the ether.fi `LiquidityPool`. Only EtherFiAdmin can call `rebase` and
///      `addEthAmountLockedForWithdrawal`; the tests prank it.
interface IEtherFiPoolAdmin {
    function rebase(int128 accruedRewards, uint128 protocolFees) external;
    function addEthAmountLockedForWithdrawal(uint128 amount) external;
    function totalValueInLp() external view returns (uint128);
    function getTotalPooledEther() external view returns (uint256);
    function amountPerShareCeil() external view returns (uint256);
    function blacklister() external view returns (address);
}

/// @dev Test-only part of the ether.fi `WithdrawRequestNFT`. Only EtherFiAdmin can call `finalizeRequests`.
interface IEtherFiNFTAdmin {
    function finalizeRequests(uint256 requestId) external;
    function nextRequestId() external view returns (uint32);
    function lastFinalizedRequestId() external view returns (uint32);
    function ethAmountLockedForWithdrawal() external view returns (uint128);
    function frozenRateFor(uint256 tokenId) external view returns (uint224);
    function getClaimableAmount(uint256 tokenId) external view returns (uint256);
    function blacklister() external view returns (address);
}

/// @dev The ether.fi `Blacklister` (verified implementation 0xbc870c47c6eb10009a0720e76f166f104c124ecf).
///      `nonBlacklisted` reverts with `BlacklistedUser(user)` while `blacklistedUntil[user] > block.timestamp`.
interface IEtherFiBlacklister {
    function nonBlacklisted(address user) external view;
    function blacklistedUntil(address user) external view returns (uint256);
}

/// @dev `blacklister()` of the weETH proxy.
interface IWeETHBlacklisted {
    function blacklister() external view returns (address);
}

/// @notice Shared base of the ether.fi fork simulations. It forks Ethereum mainnet at the latest block (public RPCs do
///         not serve older state), deploys a new {YoEtherFiAdapter} against the LIVE ether.fi contracts and the LIVE
///         `YoRegistry`, and applies the planned yoETH onboarding by pranking the real owner of the authority and the
///         registries (the governance Safe). The onboarding follows the legs of
///         `script/safe-batches/gen-yo-yoeth-etherfi-weeth.sh`. All operator calls go through `YoVault.manage` of the
///         LIVE yoETH vault as the LIVE role-12 operator.
///
///         Roles that each call needs on the shared `RolesAuthority`:
///           - `manage(address[],bytes[],uint256[])` on yoETH: role 12 has this capability already. Role 12 has
///             no capability on the single-call `manage(address,bytes,uint256)`, so the operator uses the batch
///             form.
///           - `approveToken` on yoETH: role 12 has this capability already. The amount must be at most the
///             `YoApprovalRegistry` cap.
///           - the inner target check of `manage`: role 12 needs `(adapter, deposit / requestWithdraw /
///             claimWithdraw)` and `(WETH, deposit())`. The onboarding grants these (`WETH.deposit()` only when
///             role 12 does not have it).
///           - `setApprovalForAll(adapter, true)` on the WithdrawRequestNFT is a vault-owned call: the Safe (the
///             vault owner) passes `requiresAuth` on `manage`, and the batch makes the inner target check public
///             for this one call and closes it again in the same batch (as the Lido onboarding did).
///           - `pruneRequestIds` is permissionless and needs no role.
abstract contract EtherFiForkBase is Test {
    /*//////////////////////////////////////////////////////////////////////////
                                LIVE YO DEPLOYMENTS
    //////////////////////////////////////////////////////////////////////////*/

    YoVault internal constant YO_ETH = YoVault(payable(0x3A43AEC53490CB9Fa922847385D82fe25d0E9De7));
    IRolesAuthorityLike internal constant AUTHORITY = IRolesAuthorityLike(0x9524e25079b1b04D904865704783A5aA0202d44D);
    IYoApprovalRegistry internal constant APPROVAL_REGISTRY =
        IYoApprovalRegistry(0xB4b3F5C964A360bBd7201f72a55D0c48B8aD7021);
    IYoRegistry internal constant YO_REGISTRY = IYoRegistry(0x56c3119DC3B1a75763C87D5B0A2C55E489502232);
    /// @dev Owner of yoETH, of the authority, and of the registries.
    address internal constant GOV_SAFE = 0x67b6F699F1c8040414032a3C2C88a54db144FCd2;
    /// @dev The operator Safe. Holds role 12 on the shared authority.
    address internal constant OPERATOR = 0x93e5260Ac975B475aF8BF818c14DEEE7fEfd5927;
    uint8 internal constant OPERATOR_ROLE = 12;

    /*//////////////////////////////////////////////////////////////////////////
                                      ETHER.FI
    //////////////////////////////////////////////////////////////////////////*/

    IWETH9 internal constant WETH = IWETH9(payable(0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2));
    IWeETH internal constant WEETH = IWeETH(0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee);
    IERC20 internal constant EETH = IERC20(0x35fA164735182de50811E8e2E824cFb9B6118ac2);
    IEtherFiLiquidityPool internal constant LIQUIDITY_POOL =
        IEtherFiLiquidityPool(0x308861A430be4cce5502d0A12724771Fc6DaF216);
    IEtherFiWithdrawRequestNFT internal constant WITHDRAW_NFT =
        IEtherFiWithdrawRequestNFT(0x7d5706f6ef3F89B3951E23e557CDFBC3239D4E2c);
    IEtherFiPoolAdmin internal constant POOL_ADMIN = IEtherFiPoolAdmin(0x308861A430be4cce5502d0A12724771Fc6DaF216);
    IEtherFiNFTAdmin internal constant NFT_ADMIN = IEtherFiNFTAdmin(0x7d5706f6ef3F89B3951E23e557CDFBC3239D4E2c);
    /// @dev `etherFiAdmin` of the NFT and `etherFiAdminContract` of the pool.
    address internal constant ETHERFI_ADMIN = 0x0EF8fa4760Db8f5Cd4d993f3e3416f30f942D705;

    /// @dev The caps of the planned batch: 506 WETH (the yoETH WETH cap of the Lido and Curve swap adapters) and
    ///      no limit on weETH.
    uint256 internal constant WETH_CAP = 506 ether;
    uint256 internal constant WEETH_CAP = type(uint256).max;

    bytes4 internal constant SET_APPROVAL_FOR_ALL = IEtherFiWithdrawRequestNFT.setApprovalForAll.selector;
    bytes4 internal constant MANAGE_BATCH = bytes4(keccak256("manage(address[],bytes[],uint256[])"));

    YoEtherFiAdapter internal adapter;

    /*//////////////////////////////////////////////////////////////////////////
                                       SET-UP
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev Fork the latest block and deploy the adapter against the live weETH, WETH and `YoRegistry`. The test
    ///      uses no referral (`address(0)`).
    function _setUpEtherFi() internal {
        string memory rpc = vm.envOr("MAINNET_RPC_URL", string(""));
        vm.skip(bytes(rpc).length == 0, "MAINNET_RPC_URL not set; skipping fork test");
        vm.createSelectFork(rpc);

        // A dedicated deployer: the default CREATE address of a test contract holds ETH on mainnet.
        vm.prank(makeAddr("EtherFiAdapterDeployer"));
        adapter = new YoEtherFiAdapter(WEETH, WETH, address(0), YO_REGISTRY);
        assertEq(address(adapter).balance, 0, "adapter starts with no ETH");
        _onboardAdapter();

        vm.label(address(YO_ETH), "yoETH");
        vm.label(address(adapter), "YoEtherFiAdapter");
        vm.label(address(WEETH), "weETH");
        vm.label(address(EETH), "eETH");
        vm.label(address(LIQUIDITY_POOL), "EtherFiLiquidityPool");
        vm.label(address(WITHDRAW_NFT), "WithdrawRequestNFT");
        vm.label(ETHERFI_ADMIN, "EtherFiAdmin");
        vm.label(OPERATOR, "OperatorSafe");
        vm.label(GOV_SAFE, "GovernanceSafe");
    }

    /// @dev The planned yoETH onboarding of the adapter, executed as the governance Safe.
    function _onboardAdapter() internal {
        assertTrue(YO_REGISTRY.isYoVault(address(YO_ETH)), "yoETH is a registered YO vault");
        assertTrue(AUTHORITY.doesUserHaveRole(OPERATOR, OPERATOR_ROLE), "operator holds role 12");
        assertTrue(AUTHORITY.canCall(OPERATOR, address(YO_ETH), MANAGE_BATCH), "role 12: batch manage");
        assertTrue(AUTHORITY.canCall(OPERATOR, address(YO_ETH), YoVault.approveToken.selector), "role 12: approve");

        // The adapter is new, so its caps and capabilities cannot exist yet; each leg below also only sets a value.
        vm.startPrank(GOV_SAFE);
        // Approval caps that `YoVault.approveToken` enforces.
        APPROVAL_REGISTRY.setApproval(address(YO_ETH), address(WETH), address(adapter), WETH_CAP);
        APPROVAL_REGISTRY.setApproval(address(YO_ETH), address(WEETH), address(adapter), WEETH_CAP);
        // Role 12: the adapter selectors and the recovery `WETH.deposit()` (third-party claim).
        AUTHORITY.setRoleCapability(OPERATOR_ROLE, address(adapter), YoEtherFiAdapter.deposit.selector, true);
        AUTHORITY.setRoleCapability(OPERATOR_ROLE, address(adapter), YoEtherFiAdapter.requestWithdraw.selector, true);
        AUTHORITY.setRoleCapability(OPERATOR_ROLE, address(adapter), YoEtherFiAdapter.claimWithdraw.selector, true);
        if (!AUTHORITY.doesRoleHaveCapability(OPERATOR_ROLE, address(WETH), IWETH9.deposit.selector)) {
            AUTHORITY.setRoleCapability(OPERATOR_ROLE, address(WETH), IWETH9.deposit.selector, true);
        }
        vm.stopPrank();

        _ownerSetApprovalForAll();
    }

    /// @dev The vault-owned `setApprovalForAll(adapter, true)`: the batch opens the capability, calls the batch
    ///      `manage` as the vault owner, and closes the capability. A capability that is already open stays open,
    ///      so the step does not close what someone opened on purpose.
    function _ownerSetApprovalForAll() internal {
        bool wasPublic = AUTHORITY.isCapabilityPublic(address(WITHDRAW_NFT), SET_APPROVAL_FOR_ALL);
        bool operatorCouldCall = AUTHORITY.canCall(OPERATOR, address(WITHDRAW_NFT), SET_APPROVAL_FOR_ALL);
        address[] memory targets = new address[](1);
        bytes[] memory calls = new bytes[](1);
        targets[0] = address(WITHDRAW_NFT);
        calls[0] = abi.encodeCall(IEtherFiWithdrawRequestNFT.setApprovalForAll, (address(adapter), true));

        vm.startPrank(GOV_SAFE);
        if (!wasPublic) {
            AUTHORITY.setPublicCapability(address(WITHDRAW_NFT), SET_APPROVAL_FOR_ALL, true);
        }
        YO_ETH.manage(targets, calls, new uint256[](1));
        if (!wasPublic) {
            AUTHORITY.setPublicCapability(address(WITHDRAW_NFT), SET_APPROVAL_FOR_ALL, false);
        }
        vm.stopPrank();

        assertTrue(WITHDRAW_NFT.isApprovedForAll(address(YO_ETH), address(adapter)), "NFT approval-for-all");
        assertEq(
            AUTHORITY.isCapabilityPublic(address(WITHDRAW_NFT), SET_APPROVAL_FOR_ALL), wasPublic, "capability as before"
        );
        assertEq(
            AUTHORITY.canCall(OPERATOR, address(WITHDRAW_NFT), SET_APPROVAL_FOR_ALL),
            operatorCouldCall,
            "operator access as before"
        );
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      HELPERS
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev The operator calls `manage` on yoETH with one call (batch form, as role 12 allows).
    function _manage(address target, bytes memory data, uint256 value) internal returns (bytes memory) {
        address[] memory targets = new address[](1);
        bytes[] memory calls = new bytes[](1);
        uint256[] memory values = new uint256[](1);
        (targets[0], calls[0], values[0]) = (target, data, value);
        vm.prank(OPERATOR);
        return YO_ETH.manage(targets, calls, values)[0];
    }

    /// @dev As {_manage}, and also returns the gas of the `manage` call.
    function _manageGas(address target, bytes memory data) internal returns (bytes memory ret, uint256 gasUsed) {
        uint256 gasBefore = gasleft();
        ret = _manage(target, data, 0);
        gasUsed = gasBefore - gasleft();
    }

    /// @dev The operator's `manage` call reverts with `revertData`.
    function _manageExpectRevert(address target, bytes memory data, bytes memory revertData) internal {
        address[] memory targets = new address[](1);
        bytes[] memory calls = new bytes[](1);
        (targets[0], calls[0]) = (target, data);
        vm.prank(OPERATOR);
        vm.expectRevert(revertData);
        YO_ETH.manage(targets, calls, new uint256[](1));
    }

    /// @dev The operator sets the vault's allowance for `spender` on `token`.
    function _approve(IERC20 token, address spender, uint256 amount) internal {
        vm.prank(OPERATOR);
        YO_ETH.approveToken(address(token), spender, amount);
    }

    /// @dev Top up the vault's idle WETH with real WETH (ETH wrapped by a funder).
    function _fundVaultWeth(uint256 amount) internal {
        address funder = makeAddr("WethFunder");
        vm.deal(funder, amount);
        vm.startPrank(funder);
        WETH.deposit{ value: amount }();
        IERC20(address(WETH)).transfer(address(YO_ETH), amount);
        vm.stopPrank();
    }

    /// @dev Direct mint through the adapter: the vault's WETH becomes weETH. At most `WETH_CAP` per call.
    function _depositThroughAdapter(uint256 wethAmount) internal returns (uint256 weETHReceived) {
        _approve(IERC20(address(WETH)), address(adapter), wethAmount);
        weETHReceived =
            abi.decode(_manage(address(adapter), abi.encodeCall(YoEtherFiAdapter.deposit, (wethAmount)), 0), (uint256));
    }

    /// @dev Queue `weETHAmount` of the vault's weETH through the adapter.
    function _requestThroughAdapter(uint256 weETHAmount) internal returns (uint256[] memory ids, uint256 gasUsed) {
        _approve(IERC20(address(WEETH)), address(adapter), weETHAmount);
        bytes memory ret;
        (ret, gasUsed) = _manageGas(address(adapter), abi.encodeCall(YoEtherFiAdapter.requestWithdraw, (weETHAmount)));
        ids = abi.decode(ret, (uint256[]));
    }

    /// @dev Simulate the ether.fi finalization of every request up to `lastId`, as EtherFiAdmin does after an
    ///      oracle report: `finalizeRequests(lastId)` freezes the rate of the batch, and
    ///      `addEthAmountLockedForWithdrawal(lockAmount)` moves `lockAmount` ETH from the pool's `totalValueInLp`
    ///      to the NFT. `finalizeRequests(lastId)` also finalizes the pending requests of other users, but the test
    ///      locks only `lockAmount` (the sum of `amountOfEEth` of our requests): each claim needs
    ///      `ethAmountLockedForWithdrawal >= amountOfEEth` and then subtracts exactly `amountOfEEth`, so our claims
    ///      pass and the escrow that existed before is not touched.
    ///      The funder's `LiquidityPool.deposit` raises `totalValueInLp` by `lockAmount` first, so the lock does not
    ///      depend on the live in-pool ETH (2 ETH on some blocks). A `vm.deal` to the pool would not raise
    ///      `totalValueInLp`.
    function _finalize(uint256 lastId, uint256 lockAmount) internal {
        address funder = makeAddr("PoolFunder");
        vm.deal(funder, lockAmount);
        vm.prank(funder);
        LIQUIDITY_POOL.deposit{ value: lockAmount }(address(0));

        vm.startPrank(ETHERFI_ADMIN);
        NFT_ADMIN.finalizeRequests(lastId);
        POOL_ADMIN.addEthAmountLockedForWithdrawal(uint128(lockAmount));
        vm.stopPrank();
        assertGe(NFT_ADMIN.lastFinalizedRequestId(), lastId, "requests finalized");
    }

    /// @dev Sum of `amountOfEEth` of `ids`.
    function _sumAmountOfEEth(uint256[] memory ids) internal view returns (uint256 sum) {
        for (uint256 i = 0; i < ids.length; ++i) {
            sum += WITHDRAW_NFT.getRequest(ids[i]).amountOfEEth;
        }
    }

    /// @dev The payout rule of the NFT: `min(amountOfEEth, shareOfEEth * frozenRateFor(id) / 1e18)`.
    function _expectedPayout(uint256 id) internal view returns (uint256) {
        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = WITHDRAW_NFT.getRequest(id);
        uint256 frozenRate = NFT_ADMIN.frozenRateFor(id);
        assertGt(frozenRate, 0, "finalization froze a rate");
        return Math.min(request.amountOfEEth, Math.mulDiv(request.shareOfEEth, frozenRate, 1e18));
    }

    /// @dev Signed difference of `value` to `base`, in hundredths of a basis point.
    function _centiBps(uint256 value, uint256 base) internal pure returns (int256) {
        return (int256(value) - int256(base)) * 1_000_000 / int256(base);
    }

    /// @dev Assert the adapter holds no ETH, WETH or weETH and at most 2 wei of eETH (share rounding).
    function _assertAdapterClean() internal view {
        _assertAdapterClean(2);
    }

    /// @dev Assert the adapter holds no ETH, WETH or weETH, at most `maxEEthDust` wei of eETH, and no allowance.
    function _assertAdapterClean(uint256 maxEEthDust) internal view {
        assertEq(address(adapter).balance, 0, "adapter ETH");
        assertEq(IERC20(address(WETH)).balanceOf(address(adapter)), 0, "adapter WETH");
        assertEq(WEETH.balanceOf(address(adapter)), 0, "adapter weETH");
        assertLe(EETH.balanceOf(address(adapter)), maxEEthDust, "adapter eETH dust");
        assertEq(EETH.allowance(address(adapter), address(WEETH)), 0, "adapter eETH allowance to weETH");
        assertEq(EETH.allowance(address(adapter), address(LIQUIDITY_POOL)), 0, "adapter eETH allowance to pool");
    }
}
