// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { console2 } from "forge-std/src/console2.sol";
import { Vm } from "forge-std/src/Vm.sol";

import { YoAdapterBase } from "src/adapters/base/YoAdapterBase.sol";
import { YoEtherFiAdapter } from "src/adapters/etherfi/YoEtherFiAdapter.sol";
import { IEtherFiWithdrawRequestNFT } from "src/interfaces/external/IEtherFiWithdrawRequestNFT.sol";
import { IYoEtherFiAdapter } from "src/interfaces/IYoEtherFiAdapter.sol";

import { EtherFiForkBase, IEtherFiBlacklister, IWeETHBlacklisted } from "./EtherFiForkBase.t.sol";

/// @notice Mainnet fork simulations of {YoEtherFiAdapter} through `YoVault.manage` of the LIVE yoETH vault.
///         Real: yoETH, the shared `RolesAuthority`, `YoApprovalRegistry`, `YoRegistry`, the role-12 operator,
///         WETH, and the ether.fi LiquidityPool, weETH, eETH and WithdrawRequestNFT. Simulated: the governance
///         Safe batch (pranked), the ether.fi finalization (EtherFiAdmin pranked, see {EtherFiForkBase._finalize}),
///         the negative rebase (EtherFiAdmin pranked), and the WETH top-up of the vault (ETH wrapped by a funder).
///         Fork block: the latest block.
contract EtherFiForkTest is EtherFiForkBase {
    uint256 internal constant DEPOSIT_AMOUNT = 100 ether;
    uint256 internal constant BURN_AMOUNT = 10 ether;
    /// @dev The split case mints its weETH through the adapter in at most this many deposits (each at most the
    ///      WETH cap); above that, it `deal`s the weETH to the vault.
    uint256 internal constant MAX_SPLIT_DEPOSITS = 10;
    /// @dev The time that the request waits in the queue before the simulated finalization.
    uint256 internal constant QUEUE_WAIT = 1 days;

    function setUp() public {
        _setUpEtherFi();
        _fundVaultWeth(DEPOSIT_AMOUNT);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                 1. DIRECT MINT
    //////////////////////////////////////////////////////////////////////////*/

    function testFork_DirectMint_DepositMintsWeETH() external {
        uint256 rate = WEETH.getRate();
        // Shares that the pool mints for the deposit, at the state before the deposit.
        uint256 sharesMinted = LIQUIDITY_POOL.sharesForAmount(DEPOSIT_AMOUNT);
        uint256 vaultWethBefore = IERC20(address(WETH)).balanceOf(address(YO_ETH));
        uint256 vaultWeETHBefore = WEETH.balanceOf(address(YO_ETH));

        _approve(IERC20(address(WETH)), address(adapter), DEPOSIT_AMOUNT);
        vm.expectEmit(true, true, true, true, address(adapter));
        emit YoAdapterBase.AdapterAction(
            address(YO_ETH),
            address(WEETH),
            address(WETH),
            YoAdapterBase.AdapterDirection.Deposit,
            DEPOSIT_AMOUNT
        );
        (bytes memory ret, uint256 gasUsed) =
            _manageGas(address(adapter), abi.encodeCall(YoEtherFiAdapter.deposit, (DEPOSIT_AMOUNT)));
        uint256 received = abi.decode(ret, (uint256));

        // Exact: the adapter wraps the eETH value of the minted shares (deposit and wrap do not move the rate).
        assertEq(
            received,
            LIQUIDITY_POOL.sharesForAmount(LIQUIDITY_POOL.amountForShare(sharesMinted)),
            "weETH == wrap of the minted eETH"
        );
        assertLe(sharesMinted - received, 1, "at most 1 wei below the minted shares");
        assertApproxEqRel(received, DEPOSIT_AMOUNT * 1e18 / rate, 1e9, "weETH == WETH / getRate");
        assertEq(IERC20(address(WETH)).balanceOf(address(YO_ETH)), vaultWethBefore - DEPOSIT_AMOUNT, "vault WETH");
        assertEq(WEETH.balanceOf(address(YO_ETH)), vaultWeETHBefore + received, "vault weETH");
        _assertAdapterClean();

        console2.log("block:                      ", block.number);
        console2.log("WETH in:                    ", DEPOSIT_AMOUNT);
        console2.log("weETH out:                  ", received);
        console2.log("weETH.getRate():            ", rate);
        console2.log("weETH per WETH (1e18):      ", received * 1e18 / DEPOSIT_AMOUNT);
        console2.log("sharesForAmount (pre-call): ", sharesMinted);
        console2.log("adapter eETH dust (wei):    ", EETH.balanceOf(address(adapter)));
        console2.log("gas manage(deposit):        ", gasUsed);
    }

    /*//////////////////////////////////////////////////////////////////////////
                                     2. BURN
    //////////////////////////////////////////////////////////////////////////*/

    function testFork_Burn_RequestFinalizeClaim() external {
        uint256 weETHAmount = _depositThroughAdapter(BURN_AMOUNT);
        uint256 vaultWeETHBefore = WEETH.balanceOf(address(YO_ETH));

        vm.recordLogs();
        (uint256[] memory ids, uint256 gasRequest) = _requestThroughAdapter(weETHAmount);
        assertEq(ids.length, 1, "one request");
        uint256 id = ids[0];
        _assertRequestedLogs(ids);

        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = WITHDRAW_NFT.getRequest(id);
        assertApproxEqAbs(request.amountOfEEth, LIQUIDITY_POOL.amountForShare(weETHAmount), 2, "eETH requested");
        assertEq(request.shareOfEEth, LIQUIDITY_POOL.sharesForAmount(request.amountOfEEth), "shares of the request");
        assertTrue(request.isValid, "request valid");
        assertEq(WITHDRAW_NFT.ownerOf(id), address(YO_ETH), "vault owns the NFT");
        assertEq(WEETH.balanceOf(address(YO_ETH)), vaultWeETHBefore - weETHAmount, "vault weETH");
        _assertRequestList(ids, block.timestamp);
        _assertAdapterClean();

        vm.warp(block.timestamp + QUEUE_WAIT);
        _finalize(id, request.amountOfEEth);
        (uint256 payout, uint256 gasClaim) = _claimAndCheck(id);

        assertEq(adapter.requestIdCountOf(address(YO_ETH)), 0, "id removed after the claim");
        _assertAdapterClean();

        console2.log("block:                      ", block.number);
        console2.log("weETH requested:            ", weETHAmount);
        console2.log("request id:                 ", id);
        console2.log("amountOfEEth:               ", request.amountOfEEth);
        console2.log("shareOfEEth:                ", request.shareOfEEth);
        console2.log("frozenRateFor(id):          ", NFT_ADMIN.frozenRateFor(id));
        console2.log(
            "shares x frozen rate:       ", Math.mulDiv(request.shareOfEEth, NFT_ADMIN.frozenRateFor(id), 1e18)
        );
        console2.log("WETH paid:                  ", payout);
        console2.log("gas manage(requestWithdraw):", gasRequest);
        console2.log("gas manage(claimWithdraw):  ", gasClaim);
    }

    /// @notice A request above `maxWithdrawAmount` (1,000 eETH) splits into equal requests that sum to the
    ///         unwrapped eETH; each one finalizes and claims.
    function testFork_Burn_SplitAboveMaxWithdraw() external {
        uint256 maxWithdraw = LIQUIDITY_POOL.maxWithdrawAmount();
        // About 1.7 times the live pool maximum, in eETH.
        uint256 weETHAmount = _vaultWeETHFor(maxWithdraw * 17 / 10);
        uint256 eETHValue = LIQUIDITY_POOL.amountForShare(weETHAmount);
        assertGt(eETHValue, maxWithdraw, "above the pool maximum");

        uint256 dustBefore = EETH.balanceOf(address(adapter));
        vm.recordLogs();
        (uint256[] memory ids, uint256 gasRequest) = _requestThroughAdapter(weETHAmount);
        _assertRequestedLogs(ids);
        assertEq(ids.length, Math.ceilDiv(eETHValue, maxWithdraw), "smallest number of requests");
        uint256 total = _assertEqualChunks(ids, maxWithdraw);
        assertApproxEqAbs(total, eETHValue, 2, "requests sum to the unwrapped eETH");
        _assertRequestList(ids, block.timestamp);
        // Each eETH transfer rounds its shares down; the test allows 2 wei of new dust for each request.
        uint256 dustAdded = EETH.balanceOf(address(adapter)) - dustBefore;
        assertLe(dustAdded, 2 * ids.length, "eETH dust of the split call");
        _assertAdapterClean(dustBefore + 2 * ids.length);

        vm.warp(block.timestamp + QUEUE_WAIT);
        _finalize(ids[ids.length - 1], total);
        uint256 paid;
        for (uint256 i = 0; i < ids.length; ++i) {
            (uint256 payout, uint256 gasClaim) = _claimAndCheck(ids[i]);
            paid += payout;
            console2.log("gas manage(claimWithdraw):  ", gasClaim);
        }
        assertEq(adapter.requestIdCountOf(address(YO_ETH)), 0, "all ids removed");
        _assertAdapterClean(dustBefore + 2 * ids.length);

        console2.log("block:                      ", block.number);
        console2.log("eETH dust before (wei):     ", dustBefore);
        console2.log("eETH dust of split call:    ", dustAdded);
        console2.log("weETH requested:            ", weETHAmount);
        console2.log("eETH value:                 ", eETHValue);
        console2.log("requests:                   ", ids.length);
        console2.log("eETH requested (sum):       ", total);
        console2.log("WETH paid (sum):            ", paid);
        console2.log("gas manage(requestWithdraw):", gasRequest);
    }

    /// @notice A negative rebase between the request and the finalization lowers the payout below the eETH
    ///         requested: the finalization freezes the lower rate.
    function testFork_Burn_NegativeRebaseLowersPayout() external {
        uint256 weETHAmount = _depositThroughAdapter(BURN_AMOUNT);
        (uint256[] memory ids,) = _requestThroughAdapter(weETHAmount);
        uint256 id = ids[0];
        IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = WITHDRAW_NFT.getRequest(id);

        // A loss of 1 bp of the pooled ETH. `LiquidityPool.rebase` bounds only a positive rebase; EtherFiAdmin
        // bounds the negative side before it calls the pool, so the prank reaches the pool directly.
        uint256 rateBefore = WEETH.getRate();
        int128 loss = -int128(int256(POOL_ADMIN.getTotalPooledEther() / 10_000));
        vm.prank(ETHERFI_ADMIN);
        POOL_ADMIN.rebase(loss, 0);
        uint256 rateAfter = WEETH.getRate();
        assertLt(rateAfter, rateBefore, "rate fell");

        vm.warp(block.timestamp + QUEUE_WAIT);
        _finalize(id, request.amountOfEEth);
        (uint256 payout,) = _claimAndCheck(id);
        assertLt(payout, request.amountOfEEth, "payout below the eETH requested");
        _assertAdapterClean();

        console2.log("block:                      ", block.number);
        console2.log("rebase (wei, negative):     ", uint256(-int256(loss)));
        console2.log("rate before:                ", rateBefore);
        console2.log("rate after:                 ", rateAfter);
        console2.log("amountOfEEth:               ", request.amountOfEEth);
        console2.log("frozenRateFor(id):          ", NFT_ADMIN.frozenRateFor(id));
        console2.log("WETH paid:                  ", payout);
        console2.log("payout vs request (bps x100):");
        console2.logInt(_centiBps(payout, request.amountOfEEth));
    }

    /// @notice A stranger claims the finalized request while the vault holds the NFT: the vault receives raw ETH,
    ///         the adapter claim reverts at the NFT pull, the vault wraps the ETH through `manage`, and
    ///         `pruneRequestIds` removes the dead id.
    function testFork_Burn_ThirdPartyClaimAndRecovery() external {
        uint256 weETHAmount = _depositThroughAdapter(BURN_AMOUNT);
        (uint256[] memory ids,) = _requestThroughAdapter(weETHAmount);
        uint256 id = ids[0];
        _finalize(id, WITHDRAW_NFT.getRequest(id).amountOfEEth);
        uint256 expected = _expectedPayout(id);

        uint256 vaultEthBefore = address(YO_ETH).balance;
        address stranger = makeAddr("Stranger");
        vm.prank(stranger);
        WITHDRAW_NFT.claimWithdraw(id);
        assertEq(address(YO_ETH).balance - vaultEthBefore, expected, "vault received raw ETH");

        // The adapter claim reverts at `transferFrom` of the burned NFT; nothing is emitted.
        _manageExpectRevert(
            address(adapter), abi.encodeCall(YoEtherFiAdapter.claimWithdraw, (id)), bytes("ERC721: invalid token ID")
        );

        // Recovery: role 12 wraps the ETH through `manage(WETH, deposit(), value)`.
        uint256 vaultWethBefore = IERC20(address(WETH)).balanceOf(address(YO_ETH));
        _manage(address(WETH), abi.encodeWithSignature("deposit()"), expected);
        assertEq(IERC20(address(WETH)).balanceOf(address(YO_ETH)) - vaultWethBefore, expected, "ETH wrapped");
        assertEq(address(YO_ETH).balance, vaultEthBefore, "vault ETH back to before");

        // The dead id stays in the list until a prune.
        assertEq(adapter.requestIdCountOf(address(YO_ETH)), 1, "dead id still listed");
        vm.prank(stranger);
        assertEq(adapter.pruneRequestIds(address(YO_ETH), ids), 1, "one id pruned");
        assertEq(adapter.requestIdCountOf(address(YO_ETH)), 0, "list empty");
        _assertAdapterClean();

        console2.log("block:                      ", block.number);
        console2.log("third-party payout (ETH):   ", expected);
    }

    /// @notice Neither yoETH nor the adapter is blacklisted by ether.fi. The pool, weETH, eETH and the NFT share
    ///         one `Blacklister`.
    function testFork_Blacklist_VaultAndAdapterAreClean() external view {
        IEtherFiBlacklister blacklister = IEtherFiBlacklister(NFT_ADMIN.blacklister());
        assertEq(address(blacklister), POOL_ADMIN.blacklister(), "pool blacklister");
        assertEq(address(blacklister), IWeETHBlacklisted(address(WEETH)).blacklister(), "weETH blacklister");
        assertEq(address(blacklister), IWeETHBlacklisted(address(EETH)).blacklister(), "eETH blacklister");

        // `nonBlacklisted` reverts with `BlacklistedUser` for a blacklisted address.
        blacklister.nonBlacklisted(address(YO_ETH));
        blacklister.nonBlacklisted(address(adapter));
        assertLe(blacklister.blacklistedUntil(address(YO_ETH)), block.timestamp, "yoETH not blacklisted");
        assertLe(blacklister.blacklistedUntil(address(adapter)), block.timestamp, "adapter not blacklisted");

        console2.log("block:                      ", block.number);
        console2.log("blacklister:                ", address(blacklister));
        console2.log("blacklistedUntil(yoETH):    ", blacklister.blacklistedUntil(address(YO_ETH)));
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      HELPERS
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev Claim `id` through the adapter, and check the payout rule, the events, the vault WETH and the burn.
    function _claimAndCheck(uint256 id) internal returns (uint256 payout, uint256 gasUsed) {
        uint256 expected = _expectedPayout(id);
        assertEq(NFT_ADMIN.getClaimableAmount(id), expected, "claimable == min formula");
        uint256 vaultWethBefore = IERC20(address(WETH)).balanceOf(address(YO_ETH));

        vm.expectEmit(true, true, false, true, address(adapter));
        emit IYoEtherFiAdapter.WithdrawClaimed(address(YO_ETH), id, expected);
        vm.expectEmit(true, true, true, true, address(adapter));
        emit YoAdapterBase.AdapterAction(
            address(YO_ETH),
            address(WITHDRAW_NFT),
            address(WETH),
            YoAdapterBase.AdapterDirection.Withdraw,
            expected
        );
        bytes memory ret;
        (ret, gasUsed) = _manageGas(address(adapter), abi.encodeCall(YoEtherFiAdapter.claimWithdraw, (id)));
        payout = abi.decode(ret, (uint256));

        assertEq(payout, expected, "payout == min(amountOfEEth, shares x frozen rate)");
        assertEq(IERC20(address(WETH)).balanceOf(address(YO_ETH)) - vaultWethBefore, expected, "vault WETH");
        assertEq(WITHDRAW_NFT.getRequest(id).shareOfEEth, 0, "request record deleted");
        vm.expectRevert(bytes("ERC721: invalid token ID"));
        WITHDRAW_NFT.ownerOf(id);
    }

    /// @dev The `WithdrawRequested` logs match the ids and the NFT records, in order.
    function _assertRequestedLogs(uint256[] memory ids) internal view {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 n;
        for (uint256 i = 0; i < logs.length; ++i) {
            if (
                logs[i].emitter != address(adapter) || logs[i].topics[0] != IYoEtherFiAdapter.WithdrawRequested.selector
            ) {
                continue;
            }
            IEtherFiWithdrawRequestNFT.WithdrawRequest memory request = WITHDRAW_NFT.getRequest(ids[n]);
            (uint256 eETHAmount, uint256 eETHShares) = abi.decode(logs[i].data, (uint256, uint256));
            assertEq(address(uint160(uint256(logs[i].topics[1]))), address(YO_ETH), "event vault");
            assertEq(uint256(logs[i].topics[2]), ids[n], "event request id");
            assertEq(eETHAmount, request.amountOfEEth, "event eETH amount");
            assertEq(eETHShares, request.shareOfEEth, "event eETH shares");
            ++n;
        }
        assertEq(n, ids.length, "one event for each request");
    }

    /// @dev The adapter lists exactly `ids`, each with the request time `at`, and the vault owns each NFT.
    function _assertRequestList(uint256[] memory ids, uint256 at) internal view {
        assertEq(adapter.requestIdCountOf(address(YO_ETH)), ids.length, "id count");
        (uint256[] memory listed, uint256[] memory requestedAt) = adapter.requestIdsOf(address(YO_ETH), 0, 50);
        assertEq(listed.length, ids.length, "listed ids");
        for (uint256 i = 0; i < ids.length; ++i) {
            assertEq(listed[i], ids[i], "listed id");
            assertEq(requestedAt[i], at, "requestedAt");
            assertEq(WITHDRAW_NFT.ownerOf(ids[i]), address(YO_ETH), "vault owns the NFT");
        }
    }

    /// @dev Give the vault the weETH of `wethAmount`: mint it through the adapter in deposits of at most the WETH
    ///      cap, or `deal` it when that needs more than `MAX_SPLIT_DEPOSITS` deposits.
    function _vaultWeETHFor(uint256 wethAmount) internal returns (uint256 weETHAmount) {
        if (Math.ceilDiv(wethAmount, WETH_CAP) > MAX_SPLIT_DEPOSITS) {
            weETHAmount = LIQUIDITY_POOL.sharesForAmount(wethAmount);
            deal(address(WEETH), address(YO_ETH), WEETH.balanceOf(address(YO_ETH)) + weETHAmount);
            return weETHAmount;
        }
        _fundVaultWeth(wethAmount);
        for (uint256 left = wethAmount; left > 0; left -= Math.min(left, WETH_CAP)) {
            weETHAmount += _depositThroughAdapter(Math.min(left, WETH_CAP));
        }
    }

    /// @dev Each request is at most `maxWithdraw` and at least the pool minimum, and the chunks differ by at most
    ///      1 wei. Returns the sum of `amountOfEEth`.
    function _assertEqualChunks(uint256[] memory ids, uint256 maxWithdraw) internal view returns (uint256 total) {
        uint256 first = WITHDRAW_NFT.getRequest(ids[0]).amountOfEEth;
        for (uint256 i = 0; i < ids.length; ++i) {
            uint256 amount = WITHDRAW_NFT.getRequest(ids[i]).amountOfEEth;
            assertLe(amount, maxWithdraw, "chunk at most the pool maximum");
            assertGe(amount, LIQUIDITY_POOL.minWithdrawAmount(), "chunk at least the pool minimum");
            // `ceil(R / count)` for each request but the last, which takes the rest.
            assertLe(first - amount, ids.length - 1, "equal chunks");
            if (i > 0) {
                assertEq(ids[i], ids[i - 1] + 1, "consecutive ids");
            }
            total += amount;
        }
    }
}
