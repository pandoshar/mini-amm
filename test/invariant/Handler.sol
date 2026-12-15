// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {CommonBase} from "forge-std/Base.sol";
import {StdCheats} from "forge-std/StdCheats.sol";
import {StdUtils} from "forge-std/StdUtils.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {MiniAMM} from "../../src/MiniAMM.sol";
import {TestERC20} from "../mocks/TestERC20.sol";

/// @notice Drives the pool with random valid sequences of swaps, deposits, withdrawals and donations,
///         and records whether any swap ever decreased k.
contract Handler is CommonBase, StdCheats, StdUtils {
    MiniAMM public amm;
    TestERC20 public tokenA;
    TestERC20 public tokenB;
    address[] internal actors;

    bool public kDecreasedOnSwap;
    bool public sharePriceDropped;
    uint256 public swaps;

    constructor() {
        tokenA = new TestERC20("Token A", "TKA");
        tokenB = new TestERC20("Token B", "TKB");
        amm = new MiniAMM(IERC20(address(tokenA)), IERC20(address(tokenB)));

        for (uint256 i = 0; i < 4; ++i) {
            address a = makeAddr(string(abi.encodePacked("actor", vm.toString(i))));
            actors.push(a);
            tokenA.mint(a, 1e30);
            tokenB.mint(a, 1e30);
            vm.startPrank(a);
            tokenA.approve(address(amm), type(uint256).max);
            tokenB.approve(address(amm), type(uint256).max);
            vm.stopPrank();
        }

        // seed the pool so swaps are possible from the first call
        vm.prank(actors[0]);
        amm.addLiquidity(1_000_000e18, 2_000_000e18, 0);
    }

    function _actor(uint256 seed) internal view returns (address) {
        return actors[seed % actors.length];
    }

    function swap(uint256 actorSeed, uint256 amountIn, bool aToB) external {
        address who = _actor(actorSeed);
        TestERC20 tIn = aToB ? tokenA : tokenB;
        uint256 rIn = aToB ? amm.reserveA() : amm.reserveB();
        uint256 rOut = aToB ? amm.reserveB() : amm.reserveA();
        uint256 cap = 10 * rIn + 1e18;
        uint256 bal = tIn.balanceOf(who);
        if (cap > bal) cap = bal;
        if (cap == 0) return;
        amountIn = bound(amountIn, 1, cap);
        if (amm.getAmountOut(amountIn, rIn, rOut) == 0) return;
        _doSwap(who, tIn, amountIn, _actor(actorSeed % 4 + 1));
    }

    function _doSwap(address who, TestERC20 tIn, uint256 amountIn, address to) internal {
        uint256 kBefore = amm.reserveA() * amm.reserveB();
        vm.prank(who);
        amm.swap(IERC20(address(tIn)), amountIn, 0, to);
        if (amm.reserveA() * amm.reserveB() < kBefore) kDecreasedOnSwap = true;
        swaps++;
    }

    function addLiquidity(uint256 actorSeed, uint256 a, uint256 b) external {
        address who = _actor(actorSeed);
        uint256 balA = tokenA.balanceOf(who);
        uint256 balB = tokenB.balanceOf(who);
        if (balA == 0 || balB == 0) return;
        a = bound(a, 1, balA < 1e27 ? balA : 1e27);
        b = bound(b, 1, balB < 1e27 ? balB : 1e27);
        uint256 rA = amm.reserveA();
        uint256 rB = amm.reserveB();
        uint256 supply = amm.totalSupply();
        // skip inputs that would mint 0 shares (valid revert, not interesting here)
        uint256 optB = amm.quote(a, rA, rB);
        (uint256 usedA, uint256 usedB) = optB <= b ? (a, optB) : (amm.quote(b, rB, rA), b);
        if (usedA == 0 || usedB == 0) return;
        uint256 s1 = usedA * supply / rA;
        uint256 s2 = usedB * supply / rB;
        if ((s1 < s2 ? s1 : s2) == 0) return;

        uint256 vBefore = _valuePerShare();
        vm.prank(who);
        amm.addLiquidity(a, b, 0);
        if (_dropped(vBefore, _valuePerShare())) sharePriceDropped = true;
    }

    function removeLiquidity(uint256 actorSeed, uint256 shares) external {
        address who = _actor(actorSeed);
        uint256 bal = amm.balanceOf(who);
        if (bal == 0) return;
        shares = bound(shares, 1, bal);
        uint256 supply = amm.totalSupply();
        if (shares * amm.reserveA() / supply == 0 || shares * amm.reserveB() / supply == 0) return;

        uint256 vBefore = _valuePerShare();
        vm.prank(who);
        amm.removeLiquidity(shares, 0, 0);
        if (_dropped(vBefore, _valuePerShare())) sharePriceDropped = true;
    }

    function donate(uint256 actorSeed, uint256 amount, bool toA) external {
        address who = _actor(actorSeed);
        TestERC20 t = toA ? tokenA : tokenB;
        uint256 bal = t.balanceOf(who);
        if (bal == 0) return;
        amount = bound(amount, 1, bal < 1e24 ? bal : 1e24);
        vm.prank(who);
        require(t.transfer(address(amm), amount));
    }

    function skim(uint256 actorSeed) external {
        amm.skim(_actor(actorSeed));
    }

    function sync() external {
        amm.sync();
    }

    /// @dev sqrt(k) per share, with 7 extra decimal digits inside the root to keep integer-sqrt rounding tiny.
    ///      Deposits/withdrawals round in favour of the pool, so it must never drop (swaps and sync only raise it).
    function _valuePerShare() internal view returns (uint256) {
        uint256 root = Math.sqrt(amm.reserveA() * amm.reserveB() * 1e14);
        return Math.mulDiv(root, 1e18, amm.totalSupply());
    }

    /// @dev True if the value fell by more than one part per billion (integer-sqrt rounding noise).
    function _dropped(uint256 before, uint256 after_) internal pure returns (bool) {
        return after_ * (1e9 + 1) / 1e9 < before;
    }
}
