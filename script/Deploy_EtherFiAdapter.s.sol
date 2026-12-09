// SPDX-License-Identifier: UNLICENSED
pragma solidity >=0.8.34 <0.9.0;

import { console2 } from "forge-std/src/console2.sol";

import { YoEtherFiAdapter } from "../src/adapters/etherfi/YoEtherFiAdapter.sol";
import { IEtherFiLiquidityPool } from "../src/interfaces/external/IEtherFiLiquidityPool.sol";
import { IWeETH } from "../src/interfaces/external/IWeETH.sol";
import { IWETH9 } from "../src/interfaces/external/IWETH9.sol";
import { IYoRegistry } from "../src/interfaces/IYoRegistry.sol";

import { BaseScript } from "./Base.s.sol";

/// @dev The ether.fi `WithdrawRequestNFT` getter that the pre-deploy cross-check reads.
interface IEtherFiWithdrawRequestNFTPool {
    function liquidityPool() external view returns (address);
}

/// @notice Deploys the immutable {YoEtherFiAdapter} on Ethereum mainnet: deposit WETH -> weETH, request
///         withdraw weETH -> WithdrawRequestNFT, claim NFT -> WETH. The adapter reads the LiquidityPool, eETH
///         and the WithdrawRequestNFT from weETH. Before the deploy, the script checks that weETH points to
///         the ether.fi contracts below, and reverts on another chain.
///
///         The deploy is deterministic (CREATE2 with the versioned `SALT`), so {predictAddress} gives the
///         address before the deploy, for the Safe batches (`script/safe-batches/gen-yo-yoeth-etherfi-weeth.sh`).
///         The address is a hash of the creation code: it changes with the compiler settings
///         (`FOUNDRY_PROFILE`; `just deploy` uses `optimized`) and, because `bytecode_hash = "ipfs"` embeds the
///         metadata hash, with the exact source text (comments included) of every file that the adapter
///         imports. Deploy from the merged commit with `EXPECTED_ADAPTER` set to the adapter address in the
///         Safe batch, or build the batch again after the deploy.
///
///         The referral is `address(0)`, as for the Lido adapter ({Deploy_V3_Stack}).
///
///         Post-deploy steps (governance Safe), written by `gen-yo-yoeth-etherfi-weeth.sh`:
///           - Grant the operator role `deposit`, `requestWithdraw` and `claimWithdraw` on the vault's authority.
///           - `approvalRegistry.setApproval(vault, WETH, adapter, cap)` and
///             `approvalRegistry.setApproval(vault, weETH, adapter, cap)`.
///           - `vault.manage(WithdrawRequestNFT, setApprovalForAll(adapter, true))`.
///
///         The swap leg of the Discount Entry needs a weETH/USD feed in {YoChainlinkOracle}. Chainlink has no
///         weETH/USD feed on Ethereum, so deploy a {ChainlinkCompositeAggregator} (weETH/ETH x ETH/USD) with
///         {Deploy_ChainlinkCompositeFeed}:
///           FEED_MUL=0x5c9C449BbC9a6075A2c061dF312a35fd1E05fF22 FEED_BASE=0x5f4eC3Df9cbd43714FE2740f5E3616155c5b8419 \
///           OUTPUT_DECIMALS=8 FEED_DESCRIPTION="weETH / USD (composite)" FOUNDRY_PROFILE=optimized \
///               forge script script/Deploy_ChainlinkCompositeFeed.s.sol --rpc-url mainnet -vvv
///
///         Run:
///           YO_REGISTRY=0x56c3119DC3B1a75763C87D5B0A2C55E489502232 FOUNDRY_PROFILE=optimized \
///               forge script script/Deploy_EtherFiAdapter.s.sol --rpc-url mainnet -vvv
///
///         Required env vars:
///           - YO_REGISTRY:        live YoRegistry proxy (adapter `rescue` auth).
///         Optional env vars:
///           - EXPECTED_ADAPTER:   the address the Safe batch targets; the script reverts before the deploy
///                                 unless it predicts it.
///           - ETH_FROM, MNEMONIC: broadcaster key (see {BaseScript}).
contract Deploy_EtherFiAdapter is BaseScript {
    /// @dev The ether.fi mainnet contracts that weETH must point to (ether.fi "Deployed Contracts" page; read on
    ///      chain 2026-12-09).
    address internal constant ETHERFI_LIQUIDITY_POOL = 0x308861A430be4cce5502d0A12724771Fc6DaF216;
    address internal constant ETHERFI_EETH = 0x35fA164735182de50811E8e2E824cFb9B6118ac2;
    address internal constant ETHERFI_WITHDRAW_REQUEST_NFT = 0x7d5706f6ef3F89B3951E23e557CDFBC3239D4E2c;

    /// @dev No ether.fi referral, as for the Lido adapter.
    address internal constant REFERRAL = address(0);

    error EtherFiAddressMismatch(string what, address expected, address actual);
    error PredictedAddressMismatch(address expected, address predicted);
    error UnexpectedAddress(address predicted, address deployed);

    /// @notice Deploy the adapter for the YoRegistry in `YO_REGISTRY`.
    function run() public returns (YoEtherFiAdapter adapter) {
        adapter = deploy(IYoRegistry(getYoRegistry()));
    }

    /// @notice Deploy the adapter for `yoRegistry` at {predictAddress}. Reverts before the deploy on another
    ///         chain, when weETH does not point to the expected ether.fi contracts, or when `EXPECTED_ADAPTER` is
    ///         set to another address.
    function deploy(IYoRegistry yoRegistry) public returns (YoEtherFiAdapter adapter) {
        if (!isEtherFiSupportedChain()) {
            revert ChainNotSupported("YoEtherFiAdapter", chainId);
        }
        IWeETH weETH = IWeETH(getWeETH());
        _checkEtherFi(weETH);

        address predicted = predictAddress(yoRegistry);
        address expected = vm.envOr({ name: "EXPECTED_ADAPTER", defaultValue: address(0) });
        if (expected != address(0) && expected != predicted) {
            revert PredictedAddressMismatch(expected, predicted);
        }

        vm.startBroadcast(broadcaster);
        adapter = new YoEtherFiAdapter{ salt: SALT }(weETH, IWETH9(getWETH()), REFERRAL, yoRegistry);
        vm.stopBroadcast();
        if (address(adapter) != predicted) {
            revert UnexpectedAddress(predicted, address(adapter));
        }

        console2.log("=== YO ether.fi Adapter Deployed ===");
        console2.log("Chain ID:                  ", chainId);
        console2.log("Version:                   ", YO_VERSION);
        console2.log("Salt:                      ");
        console2.logBytes32(SALT);
        console2.log("");
        console2.log("YoEtherFiAdapter:          ", address(adapter));
        console2.log("weETH:                     ", address(adapter.weETH()));
        console2.log("eETH:                      ", address(adapter.eETH()));
        console2.log("LiquidityPool:             ", address(adapter.liquidityPool()));
        console2.log("WithdrawRequestNFT:        ", address(adapter.withdrawRequestNFT()));
        console2.log("WETH:                      ", address(adapter.weth()));
        console2.log("Referral:                  ", adapter.referral());
        console2.log("YoRegistry (existing):     ", address(yoRegistry));
    }

    /// @notice The adapter's creation code with the mainnet constructor arguments.
    function initCode(IYoRegistry yoRegistry) public view returns (bytes memory) {
        return abi.encodePacked(
            type(YoEtherFiAdapter).creationCode, abi.encode(getWeETH(), getWETH(), REFERRAL, yoRegistry)
        );
    }

    /// @notice The adapter's CREATE2 address: the canonical CREATE2 factory, `SALT`, and {initCode}.
    function predictAddress(IYoRegistry yoRegistry) public view returns (address) {
        return vm.computeCreate2Address(SALT, keccak256(initCode(yoRegistry)));
    }

    /// @dev Revert unless weETH, its LiquidityPool and the WithdrawRequestNFT point to each other and to the
    ///      expected addresses.
    function _checkEtherFi(IWeETH weETH) internal view {
        address pool = weETH.liquidityPool();
        _requireAddress("weETH.liquidityPool", ETHERFI_LIQUIDITY_POOL, pool);
        _requireAddress("weETH.eETH", ETHERFI_EETH, weETH.eETH());
        address nft = IEtherFiLiquidityPool(pool).withdrawRequestNFT();
        _requireAddress("liquidityPool.withdrawRequestNFT", ETHERFI_WITHDRAW_REQUEST_NFT, nft);
        _requireAddress("withdrawRequestNFT.liquidityPool", pool, IEtherFiWithdrawRequestNFTPool(nft).liquidityPool());
    }

    function _requireAddress(string memory what, address expected, address actual) internal pure {
        if (actual != expected) {
            revert EtherFiAddressMismatch(what, expected, actual);
        }
    }
}
