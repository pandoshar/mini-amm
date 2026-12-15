// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";

import {MiniAMM} from "../../src/MiniAMM.sol";
import {Handler} from "./Handler.sol";

contract MiniAMMInvariantTest is Test {
    Handler internal handler;
    MiniAMM internal amm;

    function setUp() public {
        handler = new Handler();
        amm = handler.amm();

        bytes4[] memory selectors = new bytes4[](6);
        selectors[0] = Handler.swap.selector;
        selectors[1] = Handler.addLiquidity.selector;
        selectors[2] = Handler.removeLiquidity.selector;
        selectors[3] = Handler.donate.selector;
        selectors[4] = Handler.skim.selector;
        selectors[5] = Handler.sync.selector;
        targetContract(address(handler));
        targetSelector(FuzzSelector({addr: address(handler), selectors: selectors}));
    }

    /// @notice After any sequence of swaps, reserveA * reserveB never decreased.
    function invariant_SwapsNeverDecreaseK() public view {
        assertFalse(handler.kDecreasedOnSwap());
    }

    /// @notice The value of one LP share (sqrt(k) / totalSupply) never drops.
    function invariant_SharePriceNeverDrops() public view {
        assertFalse(handler.sharePriceDropped());
    }

    /// @notice The pool always holds at least what its books say.
    function invariant_BalancesCoverReserves() public view {
        assertGe(handler.tokenA().balanceOf(address(amm)), amm.reserveA());
        assertGe(handler.tokenB().balanceOf(address(amm)), amm.reserveB());
    }

    /// @notice The locked shares can never be withdrawn, so the pool can never be fully drained.
    function invariant_LockedLiquidityStays() public view {
        assertEq(amm.balanceOf(amm.DEAD()), amm.MINIMUM_LIQUIDITY());
        assertGt(amm.reserveA(), 0);
        assertGt(amm.reserveB(), 0);
    }
}
