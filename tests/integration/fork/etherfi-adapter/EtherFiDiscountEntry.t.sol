// SPDX-License-Identifier: MIT
pragma solidity 0.8.34;

import { IERC20 } from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import { Math } from "@openzeppelin/contracts/utils/math/Math.sol";
import { console2 } from "forge-std/src/console2.sol";

import { YoEtherFiAdapter } from "src/adapters/etherfi/YoEtherFiAdapter.sol";
import { YoSwapAdapter } from "src/adapters/swap/YoSwapAdapter.sol";
import { IAggregatorV3 } from "src/interfaces/external/IAggregatorV3.sol";
import { IYoSwapAdapter } from "src/interfaces/IYoSwapAdapter.sol";
import { IYoSwapOracle } from "src/interfaces/IYoSwapOracle.sol";
import { IYoSwapPairRegistry } from "src/interfaces/IYoSwapPairRegistry.sol";
import { ChainlinkCompositeAggregator } from "src/oracles/ChainlinkCompositeAggregator.sol";
import { YoChainlinkOracle } from "src/oracles/YoChainlinkOracle.sol";

import { EtherFiForkBase } from "./EtherFiForkBase.t.sol";

/// @dev Enso Router v2 (verified source on Sourcify). `tokenType` 1 is ERC-20; `data` is `abi.encode(token, amount)`.
interface IEnsoRouter {
    struct Token {
        uint8 tokenType;
        bytes data;
    }

    function routeSingle(Token calldata tokenIn, bytes calldata data) external payable returns (bytes memory);
}

/// @dev The weiroll VM of Enso. Only the router can call it.
interface IEnsoShortcuts {
    function executeShortcut(
        bytes32 accountId,
        bytes32 requestId,
        bytes32[] calldata commands,
        bytes[] calldata state
    )
        external
        payable
        returns (bytes[] memory);
}

/// @dev Curve stableswap-ng `weETH/WETH-ng` pool: coins(0) is WETH, coins(1) is weETH.
interface ICurveStableNG {
    function coins(uint256 i) external view returns (address);
    function get_dy(int128 i, int128 j, uint256 dx) external view returns (uint256);
    function exchange(int128 i, int128 j, uint256 dx, uint256 minDy) external returns (uint256);
}

/// @notice Discount Entry on a mainnet fork: buy weETH below its rate with WETH through the LIVE 25 bps Enso
///         `YoSwapAdapter`, then exit through the ether.fi queue with {YoEtherFiAdapter}. The backend's bound is
///         `minOut = max(quoteMinOut, rateValue * (1 + 5 bp))`, where `quoteMinOut` is the route's expected output
///         less 5 bp and `rateValue = amountIn * 1e18 / weETH.getRate()`. The swap adapter refuses a `minOut`
///         below the oracle floor `quote * (1 - 25 bp)`.
///
///         Real: yoETH, the shared `RolesAuthority`, `YoApprovalRegistry`, `YoSwapPairRegistry`,
///         `YoChainlinkOracle`, the Chainlink ETH/USD feed, the Enso swap adapter, the Enso router and its weiroll VM,
///         the Curve `weETH/WETH-ng` pool, and all of ether.fi. The Chainlink weETH/ETH feed is real in case (a)
///         when it is fresh and the oracle bound accepts `minOut` with it.
///         Simulated: the planned governance batch (pranked Safe) with a new `ChainlinkCompositeAggregator`; the
///         route calldata (a two-command weiroll program, because a fork test cannot call the Enso API; its expected
///         output is the pool's `get_dy`); a market trader that moves the Curve pool to the discount of the case;
///         the weETH/ETH feed answer in cases (b) and (c), and in (a) when the live feed is stale or refuses
///         (`vm.mockCall`, `updatedAt` = block time); the ether.fi
///         finalization (pranked EtherFiAdmin).
///         Fork block: the latest block.
contract EtherFiDiscountEntryForkTest is EtherFiForkBase {
    YoChainlinkOracle internal constant ORACLE = YoChainlinkOracle(0x2800FC940a9B3BCB2CDE3c70797b21296BEcbf07);
    IYoSwapPairRegistry internal constant PAIR_REGISTRY =
        IYoSwapPairRegistry(0xcff9d39441eB668C7fffa752aD1eA47930bB8A76);
    /// @dev The live 25 bps `YoSwapAdapter` bound to the Enso router.
    YoSwapAdapter internal constant ENSO_ADAPTER = YoSwapAdapter(0xa425d3c9A1c048BE1183d8e396406bdA813b4826);
    address internal constant ENSO_ROUTER = 0xF75584eF6673aD213a685a1B58Cc0330B8eA22Cf;
    ICurveStableNG internal constant CURVE = ICurveStableNG(0xDB74dfDD3BB46bE8Ce6C33dC9D82777BCFc3dEd5);
    /// @dev Chainlink weETH/ETH: a market price, 18 decimals, 24 h heartbeat.
    IAggregatorV3 internal constant WEETH_ETH_FEED = IAggregatorV3(0x5c9C449BbC9a6075A2c061dF312a35fd1E05fF22);
    /// @dev Chainlink ETH/USD, 8 decimals. The oracle's WETH config already uses it.
    IAggregatorV3 internal constant ETH_USD_FEED = IAggregatorV3(0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419);

    /// @dev Heartbeat of the weETH config: the 24 h heartbeat of the weETH/ETH leg plus one hour, as the USDC and
    ///      USDT configs (90,000 s) on the same oracle.
    uint32 internal constant WEETH_HEARTBEAT = 90_000;
    uint256 internal constant SWAP_AMOUNT = 20 ether;
    uint256 internal constant BPS = 10_000;
    /// @dev The backend's discount floor: `minOut` is at least the rate value plus this.
    uint256 internal constant DISCOUNT_FLOOR_BPS = 5;
    /// @dev The backend's slippage on the route quote: `quoteMinOut` is the expected output less this.
    uint256 internal constant QUOTE_SLIPPAGE_BPS = 5;

    /// @dev Discounts of the cases, in hundredths of a bp of the rate value (amount out above the rate value).
    int256 internal constant SMALL_DISCOUNT = 1000;
    /// @dev Case (a) uses the live pool when its discount is within this distance of `SMALL_DISCOUNT`.
    int256 internal constant SMALL_TOLERANCE = 200;
    int256 internal constant LARGE_DISCOUNT = 8000;
    /// @dev Precision of the market move, in hundredths of a bp.
    int256 internal constant MOVE_PRECISION = 10;
    /// @dev Case (c): the feed is this far below the market price (a deeper discount than the market's).
    uint256 internal constant STALE_LOW_BPS = 30;

    /// @dev The market trader trades at most this much ETH value; the binary search runs this many steps.
    uint256 internal constant MAX_MOVE = 2000 ether;
    uint256 internal constant SEARCH_STEPS = 32;

    /// @dev weiroll: call type CALL, no extended command, no tuple return.
    uint256 internal constant WEIROLL_FLAG_CALL = 0x01;
    uint8 internal constant ENSO_TOKEN_ERC20 = 1;
    bytes4 internal constant CURVE_EXCHANGE_TO = bytes4(keccak256("exchange(int128,int128,uint256,uint256,address)"));

    struct Entry {
        bool feedMocked;
        int256 marketEthMoved;
        uint256 rate;
        uint256 rateValue;
        uint256 feedPrice;
        uint256 marketPrice;
        uint256 expectedOut;
        uint256 quoteMinOut;
        uint256 minOut;
        uint256 quote;
        uint256 floor;
        bool accepted;
        uint256 amountOut;
        uint256 eETHRequested;
        uint256 wethOut;
        uint256 gasSwap;
        uint256 gasRequest;
        uint256 gasClaim;
    }

    function setUp() public {
        _setUpEtherFi();
        _fundVaultWeth(SWAP_AMOUNT);
        _configureSwap();
    }

    /*//////////////////////////////////////////////////////////////////////////
                                       CASES
    //////////////////////////////////////////////////////////////////////////*/

    /// @notice (a) A discount of about 10 bp (the live pool, or moved to 10 bp when the live pool is far from it).
    ///         The live weETH/ETH feed is used when it is fresh and the oracle bound accepts `minOut` with it;
    ///         otherwise the feed is set to the market price, as in (b).
    function testFork_DiscountEntry_SmallDiscountAccepted() external {
        Entry memory e;
        e.marketEthMoved = _moveMarketTo(SMALL_DISCOUNT, SMALL_TOLERANCE);
        try ORACLE.getQuote(address(WETH), address(WEETH), SWAP_AMOUNT) returns (uint256) {
            _quote(e);
        } catch { }
        if (!e.accepted) {
            e.feedMocked = true;
            _mockFeed(_marketPrice());
            _quote(e);
        }
        assertTrue(e.accepted, "(a) the oracle bound accepts minOut");
        _assertFloorBoundary(e.floor);

        _swap(e);
        _queueExit(e);
        _assertGain(e);
        _logEntry("(a) small discount", e);
    }

    /// @notice (b) A discount of about 80 bp, with the weETH/ETH feed at the market price of the entry.
    function testFork_DiscountEntry_LargeDiscountFeedAtMarketAccepted() external {
        Entry memory e;
        e.marketEthMoved = _moveMarketTo(LARGE_DISCOUNT, MOVE_PRECISION);
        e.feedMocked = true;
        _mockFeed(_marketPrice());
        _quote(e);
        assertTrue(e.accepted, "(b) the oracle bound accepts minOut");
        assertEq(e.minOut, e.quoteMinOut, "(b) minOut follows the market");

        _swap(e);
        _queueExit(e);
        _assertGain(e);
        _logEntry("(b) large discount, feed at the market", e);
    }

    /// @notice (c) The discount of (b), with the feed STALE-LOW: 30 bp below the market price. The oracle quote then
    ///         exceeds the route's output by about 30 bp, and its floor (quote less 25 bp) is above the backend's
    ///         `minOut` (route output less 5 bp). The swap adapter refuses with `SlippageTooLow`. A feed above the
    ///         market (STALE-HIGH) only lowers the floor, so it cannot refuse the backend's `minOut`.
    function testFork_DiscountEntry_LargeDiscountFeedStaleLowRefused() external {
        Entry memory e;
        e.marketEthMoved = _moveMarketTo(LARGE_DISCOUNT, MOVE_PRECISION);
        e.feedMocked = true;
        _mockFeed(_marketPrice() * (BPS - STALE_LOW_BPS) / BPS);
        _quote(e);
        // The bound refuses `minOut` exactly when the feed is below this price.
        uint256 refusalFeed = SWAP_AMOUNT * 1e18 * (BPS - ENSO_ADAPTER.maxSlippageBps()) / BPS / e.minOut;
        assertLt(e.feedPrice, refusalFeed, "(c) the feed is below the refusal price");
        assertFalse(e.accepted, "(c) the oracle bound refuses minOut");

        _approve(IERC20(address(WETH)), address(ENSO_ADAPTER), SWAP_AMOUNT);
        _manageExpectRevert(
            address(ENSO_ADAPTER),
            _swapCall(e.minOut),
            abi.encodeWithSelector(IYoSwapAdapter.SlippageTooLow.selector, e.minOut, e.floor)
        );
        _logEntry("(c) large discount, feed 30 bp below the market", e);
        console2.log("refusal feed price (highest):      ", refusalFeed);
        console2.log("refusal feed vs market (bp x100):");
        console2.logInt(_centiBps(refusalFeed, e.marketPrice));
        console2.log("feed vs market (bp x100):");
        console2.logInt(_centiBps(e.feedPrice, e.marketPrice));
    }

    /*//////////////////////////////////////////////////////////////////////////
                                       STEPS
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev The planned swap-side governance batch, executed as the governance Safe. Each leg runs only when the
    ///      chain does not have its effect yet, so the test also runs after the real batch.
    function _configureSwap() internal {
        assertEq(address(ENSO_ADAPTER.oracle()), address(ORACLE), "Enso adapter oracle");
        assertEq(address(ENSO_ADAPTER.registry()), address(PAIR_REGISTRY), "Enso adapter pair registry");
        assertEq(ENSO_ADAPTER.aggregator(), ENSO_ROUTER, "Enso adapter aggregator");
        assertEq(ENSO_ADAPTER.maxSlippageBps(), 25, "Enso adapter is a 25 bps instance");
        assertTrue(AUTHORITY.canCall(OPERATOR, address(ENSO_ADAPTER), YoSwapAdapter.swap.selector), "role 12: swap");
        assertEq(CURVE.coins(0), address(WETH), "Curve coin 0");
        assertEq(CURVE.coins(1), address(WEETH), "Curve coin 1");
        // The live WETH config (ETH/USD) quotes.
        assertEq(ORACLE.config(address(WETH)).feed, address(ETH_USD_FEED), "WETH feed");
        assertGt(ORACLE.getPriceUSD(address(WETH)), 0, "WETH quotes");

        address weETHFeed = ORACLE.config(address(WEETH)).feed;
        if (weETHFeed == address(0)) {
            // No weETH config yet, so the pair does not quote.
            vm.expectRevert(abi.encodeWithSelector(IYoSwapOracle.UnknownPair.selector, address(WETH), address(WEETH)));
            ORACLE.getQuote(address(WETH), address(WEETH), SWAP_AMOUNT);
            weETHFeed =
                address(new ChainlinkCompositeAggregator(WEETH_ETH_FEED, ETH_USD_FEED, 8, "weETH / USD (composite)"));
            vm.prank(GOV_SAFE);
            ORACLE.setAssetConfig(address(WEETH), weETHFeed, WEETH_HEARTBEAT);
        }
        // The cases mock the weETH/ETH leg, so the weETH config must compose these two feeds.
        assertEq(address(ChainlinkCompositeAggregator(weETHFeed).feedMul()), address(WEETH_ETH_FEED), "weETH/ETH leg");
        assertEq(address(ChainlinkCompositeAggregator(weETHFeed).feedBase()), address(ETH_USD_FEED), "ETH/USD leg");

        vm.startPrank(GOV_SAFE);
        IYoSwapPairRegistry.PairMode checked = IYoSwapPairRegistry.PairMode.ORACLE_CHECKED;
        if (PAIR_REGISTRY.modeOf(address(YO_ETH), address(WETH), address(WEETH)) != checked) {
            PAIR_REGISTRY.setMode(address(YO_ETH), address(WETH), address(WEETH), checked);
        }
        if (APPROVAL_REGISTRY.maxApproval(address(YO_ETH), address(WETH), address(ENSO_ADAPTER)) < SWAP_AMOUNT) {
            APPROVAL_REGISTRY.setApproval(address(YO_ETH), address(WETH), address(ENSO_ADAPTER), SWAP_AMOUNT);
        }
        vm.stopPrank();
        vm.label(weETHFeed, "weETH/USD composite");
        vm.label(address(ENSO_ADAPTER), "YoSwapAdapter(Enso)");
        vm.label(ENSO_ROUTER, "EnsoRouter");
        vm.label(address(CURVE), "Curve weETH/WETH-ng");
        vm.label(address(WEETH_ETH_FEED), "Chainlink weETH/ETH");
    }

    /// @dev The backend's `minOut` and the oracle floor, at the current state.
    function _quote(Entry memory e) internal view {
        (, int256 answer,,,) = WEETH_ETH_FEED.latestRoundData();
        e.feedPrice = uint256(answer);
        e.rate = WEETH.getRate();
        e.rateValue = SWAP_AMOUNT * 1e18 / e.rate;
        e.marketPrice = _marketPrice();
        e.expectedOut = CURVE.get_dy(0, 1, SWAP_AMOUNT);
        e.quoteMinOut = e.expectedOut * (BPS - QUOTE_SLIPPAGE_BPS) / BPS;
        e.minOut = Math.max(e.quoteMinOut, e.rateValue * (BPS + DISCOUNT_FLOOR_BPS) / BPS);
        e.quote = ORACLE.getQuote(address(WETH), address(WEETH), SWAP_AMOUNT);
        e.floor = e.quote * (BPS - ENSO_ADAPTER.maxSlippageBps()) / BPS;
        e.accepted = e.minOut >= e.floor;
    }

    /// @dev Move the Curve pool until `SWAP_AMOUNT` of WETH buys `target` (hundredths of a bp) more weETH than the
    ///      rate value. A trader sells weETH (real ether.fi mint) to deepen the discount, or WETH to reduce it. A
    ///      binary search on snapshots finds the trade size. Does nothing when the pool is within `tolerance`.
    ///      Returns the ETH value traded: positive for weETH sold, negative for WETH sold.
    function _moveMarketTo(int256 target, int256 tolerance) internal returns (int256 ethMoved) {
        int256 current = _marketCentiBps();
        if (current >= target - tolerance && current <= target + tolerance) {
            return 0;
        }
        bool sellWeETH = current < target;
        uint256 lo;
        uint256 hi = MAX_MOVE;
        for (uint256 i = 0; i < SEARCH_STEPS; ++i) {
            uint256 mid = (lo + hi) / 2;
            uint256 snapshot = vm.snapshotState();
            _tradeIntoCurve(sellWeETH, mid);
            bool reached = sellWeETH ? _marketCentiBps() >= target : _marketCentiBps() <= target;
            vm.revertToStateAndDelete(snapshot);
            if (reached) {
                hi = mid;
            } else {
                lo = mid;
            }
        }
        _tradeIntoCurve(sellWeETH, hi);
        assertApproxEqAbs(_marketCentiBps(), target, uint256(tolerance), "market at the target discount");
        ethMoved = sellWeETH ? int256(hi) : -int256(hi);
    }

    function _tradeIntoCurve(bool sellWeETH, uint256 ethAmount) internal {
        address trader = makeAddr("MarketTrader");
        vm.deal(trader, ethAmount);
        vm.startPrank(trader);
        if (sellWeETH) {
            LIQUIDITY_POOL.deposit{ value: ethAmount }(address(0));
            uint256 eETHAmount = EETH.balanceOf(trader);
            EETH.approve(address(WEETH), eETHAmount);
            uint256 weETHAmount = WEETH.wrap(eETHAmount);
            IERC20(address(WEETH)).approve(address(CURVE), weETHAmount);
            CURVE.exchange(1, 0, weETHAmount, 0);
        } else {
            WETH.deposit{ value: ethAmount }();
            IERC20(address(WETH)).approve(address(CURVE), ethAmount);
            CURVE.exchange(0, 1, ethAmount, 0);
        }
        vm.stopPrank();
    }

    /// @dev Set the weETH/ETH answer to `price` with a fresh `updatedAt`, as a feed at that price would report.
    function _mockFeed(uint256 price) internal {
        (uint80 roundId,,,,) = WEETH_ETH_FEED.latestRoundData();
        vm.mockCall(
            address(WEETH_ETH_FEED),
            abi.encodeWithSelector(IAggregatorV3.latestRoundData.selector),
            abi.encode(roundId, int256(price), block.timestamp, block.timestamp, roundId)
        );
    }

    /// @dev `floor` is the lowest `minOut` that the oracle check accepts: `floor - 1` reverts, `floor` swaps. The
    ///      state is restored after.
    function _assertFloorBoundary(uint256 floor) internal {
        uint256 snapshot = vm.snapshotState();
        _approve(IERC20(address(WETH)), address(ENSO_ADAPTER), SWAP_AMOUNT);
        _manageExpectRevert(
            address(ENSO_ADAPTER),
            _swapCall(floor - 1),
            abi.encodeWithSelector(IYoSwapAdapter.SlippageTooLow.selector, floor - 1, floor)
        );
        uint256 out = abi.decode(_manage(address(ENSO_ADAPTER), _swapCall(floor), 0), (uint256));
        assertGe(out, floor, "a swap at the floor passes");
        vm.revertToStateAndDelete(snapshot);
    }

    /// @dev The entry: WETH -> weETH through the live Enso adapter, the Enso router and the Curve pool.
    function _swap(Entry memory e) internal {
        uint256 vaultWethBefore = IERC20(address(WETH)).balanceOf(address(YO_ETH));
        uint256 vaultWeETHBefore = WEETH.balanceOf(address(YO_ETH));

        _approve(IERC20(address(WETH)), address(ENSO_ADAPTER), SWAP_AMOUNT);
        vm.expectEmit(true, true, true, true, address(ENSO_ADAPTER));
        emit IYoSwapAdapter.SwapAction(
            address(YO_ETH),
            ENSO_ROUTER,
            address(WETH),
            address(WEETH),
            SWAP_AMOUNT,
            e.expectedOut
        );
        bytes memory ret;
        (ret, e.gasSwap) = _manageGas(address(ENSO_ADAPTER), _swapCall(e.minOut));
        e.amountOut = abi.decode(ret, (uint256));

        assertEq(e.amountOut, e.expectedOut, "the swap succeeds: amount out == route output");
        assertGe(e.amountOut, e.minOut, "amount out at least minOut");
        assertEq(WEETH.balanceOf(address(YO_ETH)) - vaultWeETHBefore, e.amountOut, "vault weETH");
        assertEq(vaultWethBefore - IERC20(address(WETH)).balanceOf(address(YO_ETH)), SWAP_AMOUNT, "vault WETH");
        assertEq(IERC20(address(WETH)).balanceOf(address(ENSO_ADAPTER)), 0, "swap adapter WETH");
        assertEq(WEETH.balanceOf(address(ENSO_ADAPTER)), 0, "swap adapter weETH");
        assertEq(IERC20(address(WETH)).allowance(address(ENSO_ADAPTER), ENSO_ROUTER), 0, "swap adapter allowance");
    }

    /// @dev The exit: request all the bought weETH, finalize, claim.
    function _queueExit(Entry memory e) internal {
        uint256[] memory ids;
        (ids, e.gasRequest) = _requestThroughAdapter(e.amountOut);
        e.eETHRequested = _sumAmountOfEEth(ids);

        vm.warp(block.timestamp + 1 days);
        _finalize(ids[ids.length - 1], e.eETHRequested);
        uint256 vaultWethBefore = IERC20(address(WETH)).balanceOf(address(YO_ETH));
        for (uint256 i = 0; i < ids.length; ++i) {
            uint256 expected = _expectedPayout(ids[i]);
            (bytes memory ret, uint256 gasUsed) =
                _manageGas(address(adapter), abi.encodeCall(YoEtherFiAdapter.claimWithdraw, (ids[i])));
            assertEq(abi.decode(ret, (uint256)), expected, "payout == min formula");
            e.gasClaim += gasUsed;
        }
        e.wethOut = IERC20(address(WETH)).balanceOf(address(YO_ETH)) - vaultWethBefore;
        assertEq(adapter.requestIdCountOf(address(YO_ETH)), 0, "ids removed");
        _assertAdapterClean();
    }

    /// @dev The exit returns more WETH than the entry cost, and at least the rate value of `minOut`.
    function _assertGain(Entry memory e) internal pure {
        assertGt(e.wethOut, SWAP_AMOUNT, "the queue exit returns more WETH than the entry cost");
        assertGe(e.wethOut + 10, e.minOut * e.rate / 1e18, "the exit returns at least the value of minOut");
    }

    /*//////////////////////////////////////////////////////////////////////////
                                      HELPERS
    //////////////////////////////////////////////////////////////////////////*/

    /// @dev Discount of the entry at the current pool state, in hundredths of a bp of the rate value.
    function _marketCentiBps() internal view returns (int256) {
        return _centiBps(CURVE.get_dy(0, 1, SWAP_AMOUNT), SWAP_AMOUNT * 1e18 / WEETH.getRate());
    }

    /// @dev The market price of weETH in ETH (18 decimals) for the entry: the WETH paid for each weETH.
    function _marketPrice() internal view returns (uint256) {
        return SWAP_AMOUNT * 1e18 / CURVE.get_dy(0, 1, SWAP_AMOUNT);
    }

    function _swapCall(uint256 minOut) internal view returns (bytes memory) {
        return abi.encodeCall(
            YoSwapAdapter.swap,
            (address(WETH), address(WEETH), SWAP_AMOUNT, minOut, block.timestamp, _ensoCurveRoute(minOut))
        );
    }

    /// @dev `EnsoRouter.routeSingle` calldata: the router pulls `SWAP_AMOUNT` WETH from the swap adapter into the
    ///      weiroll VM, which runs `WETH.approve(pool, amount)` and `pool.exchange(0, 1, amount, minDy, adapter)`.
    function _ensoCurveRoute(uint256 minDy) internal pure returns (bytes memory) {
        bytes32[] memory commands = new bytes32[](2);
        // Inputs are state indices; 0xff ends the inputs; output 0xff discards the return value.
        commands[0] = _weirollCall(IERC20.approve.selector, 0x0001ffffffff, address(WETH));
        commands[1] = _weirollCall(CURVE_EXCHANGE_TO, 0x0203010405ff, address(CURVE));
        bytes[] memory state = new bytes[](6);
        state[0] = abi.encode(address(CURVE));
        state[1] = abi.encode(SWAP_AMOUNT);
        state[2] = abi.encode(int128(0));
        state[3] = abi.encode(int128(1));
        state[4] = abi.encode(minDy);
        state[5] = abi.encode(address(ENSO_ADAPTER));
        bytes memory shortcut =
            abi.encodeCall(IEnsoShortcuts.executeShortcut, (bytes32(0), bytes32(0), commands, state));
        IEnsoRouter.Token memory tokenIn = IEnsoRouter.Token(ENSO_TOKEN_ERC20, abi.encode(address(WETH), SWAP_AMOUNT));
        return abi.encodeCall(IEnsoRouter.routeSingle, (tokenIn, shortcut));
    }

    /// @dev A short weiroll command: selector (4 bytes), flags (1), six input indices (6), output index (1),
    ///      target (20).
    function _weirollCall(bytes4 selector, uint48 inputs, address target) internal pure returns (bytes32) {
        return bytes32(
            (uint256(uint32(selector)) << 224) | (WEIROLL_FLAG_CALL << 216) | (uint256(inputs) << 168)
                | (uint256(0xff) << 160) | uint256(uint160(target))
        );
    }

    function _logEntry(string memory label, Entry memory e) internal view {
        console2.log(label);
        console2.log("block:                             ", block.number);
        console2.log("weETH/ETH feed:                    ", e.feedMocked ? "mocked" : "live");
        console2.log("oracle bound:                      ", e.accepted ? "accepted" : "refused");
        console2.log("swap:                              ", e.amountOut > 0 ? "succeeded" : "reverted SlippageTooLow");
        console2.log("market moved (ETH; + weETH sold, - WETH sold, 0 live):");
        console2.logInt(e.marketEthMoved);
        console2.log("weETH.getRate():                   ", e.rate);
        console2.log("weETH/ETH feed price:              ", e.feedPrice);
        console2.log("market price (WETH per weETH):     ", e.marketPrice);
        console2.log("WETH in:                           ", SWAP_AMOUNT);
        console2.log("rate value (weETH):                ", e.rateValue);
        console2.log("oracle quote (weETH):              ", e.quote);
        console2.log("oracle floor (weETH):              ", e.floor);
        console2.log("route output (weETH):              ", e.expectedOut);
        console2.log("quoteMinOut (weETH):               ", e.quoteMinOut);
        console2.log("minOut (weETH):                    ", e.minOut);
        console2.log("amount out (weETH):                ", e.amountOut);
        console2.log("eETH requested:                    ", e.eETHRequested);
        console2.log("WETH out:                          ", e.wethOut);
        console2.log("gas manage(swap / request / claim):", e.gasSwap, e.gasRequest, e.gasClaim);
        _logCentiBps(e);
    }

    function _logCentiBps(Entry memory e) internal pure {
        console2.log("--- prices vs rate, amounts vs rate value, in hundredths of a bp ---");
        console2.log("feed price vs rate:");
        console2.logInt(_centiBps(e.feedPrice, e.rate));
        console2.log("market price vs rate:");
        console2.logInt(_centiBps(e.marketPrice, e.rate));
        console2.log("oracle quote:");
        console2.logInt(_centiBps(e.quote, e.rateValue));
        console2.log("oracle floor (lowest accepted minOut):");
        console2.logInt(_centiBps(e.floor, e.rateValue));
        console2.log("quoteMinOut:");
        console2.logInt(_centiBps(e.quoteMinOut, e.rateValue));
        console2.log("minOut:");
        console2.logInt(_centiBps(e.minOut, e.rateValue));
        if (e.amountOut > 0) {
            console2.log("amount out:");
            console2.logInt(_centiBps(e.amountOut, e.rateValue));
            console2.log("net gain after the queue exit (of the WETH in):");
            console2.logInt(_centiBps(e.wethOut, SWAP_AMOUNT));
        }
    }
}
