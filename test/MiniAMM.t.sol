// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Test} from "forge-std/Test.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

import {MiniAMM} from "../src/MiniAMM.sol";
import {TestERC20} from "./mocks/TestERC20.sol";
import {CallbackToken} from "./mocks/CallbackToken.sol";
import {FeeOnTransferToken} from "./mocks/FeeOnTransferToken.sol";

contract MiniAMMTest is Test {
    event LiquidityAdded(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event LiquidityRemoved(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event Swap(address indexed sender, address indexed tokenIn, uint256 amountIn, uint256 amountOut, address indexed to);

    TestERC20 internal tokenA;
    TestERC20 internal tokenB;
    MiniAMM internal amm;

    address internal alice = makeAddr("alice");
    address internal bob = makeAddr("bob");
    address internal carol = makeAddr("carol");
    address internal constant DEAD = address(0xdEaD);

    uint256 internal constant FUNDS = 1e30;

    function setUp() public {
        tokenA = new TestERC20("Token A", "TKA");
        tokenB = new TestERC20("Token B", "TKB");
        amm = new MiniAMM(IERC20(address(tokenA)), IERC20(address(tokenB)));

        address[2] memory users = [alice, bob];
        for (uint256 i = 0; i < users.length; ++i) {
            tokenA.mint(users[i], FUNDS);
            tokenB.mint(users[i], FUNDS);
            vm.startPrank(users[i]);
            tokenA.approve(address(amm), type(uint256).max);
            tokenB.approve(address(amm), type(uint256).max);
            vm.stopPrank();
        }
    }

    // ------------------------------------------------------------------ helpers

    function _seed(uint256 a, uint256 b) internal returns (uint256 shares) {
        vm.prank(alice);
        (,, shares) = amm.addLiquidity(a, b, 0);
    }

    function _k() internal view returns (uint256) {
        return amm.reserveA() * amm.reserveB();
    }

    // ------------------------------------------------------------------ constructor

    function test_Constructor_Validates() public {
        vm.expectRevert(bytes("zero token"));
        new MiniAMM(IERC20(address(0)), IERC20(address(tokenB)));
        vm.expectRevert(bytes("identical tokens"));
        new MiniAMM(IERC20(address(tokenA)), IERC20(address(tokenA)));
        assertEq(address(amm.tokenA()), address(tokenA));
        assertEq(address(amm.tokenB()), address(tokenB));
    }

    // ------------------------------------------------------------------ STEP 1: math

    /// @dev Expected values computed independently (Python, exact integer arithmetic).
    function test_GetAmountOut_KnownValues() public view {
        assertEq(amm.getAmountOut(100, 1000, 1000), 90);
        assertEq(amm.getAmountOut(100_000, 1_000_000, 4_000_000), 362_644);
        assertEq(amm.getAmountOut(1000, 5000, 10_000), 1662);
        assertEq(amm.getAmountOut(1e18, 1000e18, 1000e18), 996_006_981_039_903_216);
        assertEq(amm.getAmountOut(50e18, 1000e18, 2000e18), 94_965_947_516_311_854_074);
    }

    function test_GetAmountOut_DustReturnsZero() public view {
        assertEq(amm.getAmountOut(1, 1000, 1000), 0);
    }

    function test_GetAmountOut_Reverts() public {
        vm.expectRevert(MiniAMM.InsufficientAmount.selector);
        amm.getAmountOut(0, 1000, 1000);
        vm.expectRevert(MiniAMM.InsufficientLiquidity.selector);
        amm.getAmountOut(1, 0, 1000);
        vm.expectRevert(MiniAMM.InsufficientLiquidity.selector);
        amm.getAmountOut(1, 1000, 0);
    }

    function test_Quote() public {
        assertEq(amm.quote(500_000, 1_000_000, 4_000_000), 2_000_000);
        assertEq(amm.quote(1_000_000, 4_000_000, 1_000_000), 250_000);
        assertEq(amm.quote(7, 3, 2), 4, "rounds down");
        vm.expectRevert(MiniAMM.InsufficientAmount.selector);
        amm.quote(0, 1, 1);
        vm.expectRevert(MiniAMM.InsufficientLiquidity.selector);
        amm.quote(1, 0, 1);
        vm.expectRevert(MiniAMM.InsufficientLiquidity.selector);
        amm.quote(1, 1, 0);
    }

    function test_GetAmountIn_KnownValuesAndReverts() public {
        assertEq(amm.getAmountIn(90, 1000, 1000), 100);
        assertEq(amm.getAmountIn(362_644, 1_000_000, 4_000_000), 100_000);

        vm.expectRevert(MiniAMM.InsufficientAmount.selector);
        amm.getAmountIn(0, 1000, 1000);
        vm.expectRevert(MiniAMM.InsufficientLiquidity.selector);
        amm.getAmountIn(1, 0, 1000);
        vm.expectRevert(MiniAMM.InsufficientLiquidity.selector);
        amm.getAmountIn(1000, 1000, 1000); // cannot buy the whole reserve
    }

    // ------------------------------------------------------------------ STEP 2: add liquidity

    function test_AddLiquidity_FirstDeposit() public {
        vm.expectEmit(true, false, false, true, address(amm));
        emit LiquidityAdded(alice, 1_000_000, 4_000_000, 1_999_000);
        vm.prank(alice);
        (uint256 usedA, uint256 usedB, uint256 shares) = amm.addLiquidity(1_000_000, 4_000_000, 0);

        assertEq(usedA, 1_000_000);
        assertEq(usedB, 4_000_000);
        assertEq(shares, 1_999_000);
        assertEq(amm.balanceOf(alice), 1_999_000);
        assertEq(amm.balanceOf(DEAD), 1000, "locked forever");
        assertEq(amm.totalSupply(), 2_000_000);
        assertEq(amm.reserveA(), 1_000_000);
        assertEq(amm.reserveB(), 4_000_000);
        assertEq(tokenA.balanceOf(address(amm)), 1_000_000);
    }

    function test_AddLiquidity_FirstDepositTooSmall() public {
        vm.prank(alice);
        vm.expectRevert(MiniAMM.InsufficientLiquidityMinted.selector);
        amm.addLiquidity(1000, 1000, 0); // sqrt = 1000, not > MINIMUM_LIQUIDITY
    }

    function test_AddLiquidity_ProportionalSecondDeposit() public {
        _seed(1_000_000, 4_000_000);
        vm.prank(bob);
        (uint256 usedA, uint256 usedB, uint256 shares) = amm.addLiquidity(500_000, 2_000_000, 0);
        assertEq(usedA, 500_000);
        assertEq(usedB, 2_000_000);
        assertEq(shares, 1_000_000, "50% more liquidity -> 50% of 2_000_000 supply");
        assertEq(amm.reserveA(), 1_500_000);
        assertEq(amm.reserveB(), 6_000_000);
    }

    function test_AddLiquidity_TooMuchB_ExcessStaysWithUser() public {
        _seed(1_000_000, 4_000_000);
        uint256 bBefore = tokenB.balanceOf(bob);
        vm.prank(bob);
        (uint256 usedA, uint256 usedB, uint256 shares) = amm.addLiquidity(500_000, 9_000_000, 0);
        assertEq(usedA, 500_000);
        assertEq(usedB, 2_000_000, "only the optimal B");
        assertEq(bBefore - tokenB.balanceOf(bob), 2_000_000, "excess B never taken");
        assertEq(shares, 1_000_000);
    }

    function test_AddLiquidity_TooMuchA_ExcessStaysWithUser() public {
        _seed(1_000_000, 4_000_000);
        uint256 aBefore = tokenA.balanceOf(bob);
        vm.prank(bob);
        (uint256 usedA, uint256 usedB,) = amm.addLiquidity(5_000_000, 1_000_000, 0);
        assertEq(usedA, 250_000, "optimal A for 1_000_000 B");
        assertEq(usedB, 1_000_000);
        assertEq(aBefore - tokenA.balanceOf(bob), 250_000, "excess A never taken");
    }

    function test_AddLiquidity_Reverts() public {
        vm.startPrank(alice);
        vm.expectRevert(MiniAMM.InsufficientAmount.selector);
        amm.addLiquidity(0, 1, 0);
        vm.expectRevert(MiniAMM.InsufficientAmount.selector);
        amm.addLiquidity(1, 0, 0);
        vm.expectRevert(abi.encodeWithSelector(MiniAMM.SlippageExceeded.selector, 1_999_000, 2_000_000));
        amm.addLiquidity(1_000_000, 4_000_000, 2_000_000);
        vm.stopPrank();
    }

    function test_AddLiquidity_WithoutApproveRevertsWithoutSideEffects() public {
        tokenA.mint(carol, 1e18);
        tokenB.mint(carol, 1e18);
        vm.prank(carol);
        tokenA.approve(address(amm), type(uint256).max); // B not approved

        vm.prank(carol);
        vm.expectRevert();
        amm.addLiquidity(1e9, 1e9, 0);

        assertEq(amm.totalSupply(), 0);
        assertEq(amm.reserveA(), 0);
        assertEq(tokenA.balanceOf(carol), 1e18, "nothing moved");
    }

    // ------------------------------------------------------------------ STEP 3: remove liquidity

    function test_RemoveLiquidity_Partial() public {
        _seed(1_000_000, 4_000_000);
        uint256 aBefore = tokenA.balanceOf(alice);
        uint256 bBefore = tokenB.balanceOf(alice);

        vm.expectEmit(true, false, false, true, address(amm));
        emit LiquidityRemoved(alice, 500_000, 2_000_000, 1_000_000);
        vm.prank(alice);
        (uint256 a, uint256 b) = amm.removeLiquidity(1_000_000, 0, 0);

        assertEq(a, 500_000);
        assertEq(b, 2_000_000);
        assertEq(tokenA.balanceOf(alice) - aBefore, 500_000);
        assertEq(tokenB.balanceOf(alice) - bBefore, 2_000_000);
        assertEq(amm.reserveA(), 500_000);
        assertEq(amm.reserveB(), 2_000_000);
        assertEq(amm.totalSupply(), 1_000_000);
    }

    function test_RemoveLiquidity_LastProviderLeavesLockedSharesAndPoolWorks() public {
        uint256 shares = _seed(1_000_000, 4_000_000);
        vm.prank(alice);
        (uint256 a, uint256 b) = amm.removeLiquidity(shares, 0, 0);
        assertEq(a, 999_500); // 1_999_000 / 2_000_000 of reserves, rounded down
        assertEq(b, 3_998_000);
        assertEq(amm.totalSupply(), 1000, "DEAD shares remain");
        assertEq(amm.reserveA(), 500);
        assertEq(amm.reserveB(), 2000);

        // the pool still works: bob can add liquidity at the same price
        vm.prank(bob);
        (uint256 usedA, uint256 usedB, uint256 bobShares) = amm.addLiquidity(1000, 4000, 0);
        assertEq(usedA, 1000);
        assertEq(usedB, 4000);
        assertEq(bobShares, 2000);
    }

    function test_RemoveLiquidity_Reverts() public {
        uint256 shares = _seed(1_000_000, 4_000_000);
        vm.startPrank(alice);
        vm.expectRevert(MiniAMM.InsufficientAmount.selector);
        amm.removeLiquidity(0, 0, 0);
        vm.expectRevert(MiniAMM.InsufficientLiquidityBurned.selector);
        amm.removeLiquidity(1, 0, 0); // 1 * 1_000_000 / 2_000_000 = 0
        vm.expectRevert(abi.encodeWithSelector(MiniAMM.SlippageExceeded.selector, 500_000, 500_001));
        amm.removeLiquidity(1_000_000, 500_001, 0);
        vm.expectRevert(abi.encodeWithSelector(MiniAMM.SlippageExceeded.selector, 2_000_000, 2_000_001));
        amm.removeLiquidity(1_000_000, 0, 2_000_001);
        vm.stopPrank();

        vm.prank(bob); // bob has no shares
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, bob, 0, shares)
        );
        amm.removeLiquidity(shares, 0, 0);
    }

    // ------------------------------------------------------------------ STEP 4: swap

    function test_Swap_AtoB_MatchesSpecExample() public {
        _seed(1_000_000, 4_000_000);
        uint256 kBefore = _k();
        uint256 bBefore = tokenB.balanceOf(carol);

        vm.expectEmit(true, true, true, true, address(amm));
        emit Swap(bob, address(tokenA), 100_000, 362_644, carol);
        vm.prank(bob);
        uint256 out = amm.swap(IERC20(address(tokenA)), 100_000, 362_644, carol);

        assertEq(out, 362_644);
        assertEq(tokenB.balanceOf(carol) - bBefore, 362_644, "output goes to `to`");
        assertEq(amm.reserveA(), 1_100_000);
        assertEq(amm.reserveB(), 3_637_356);
        assertEq(_k(), 4_001_091_600_000);
        assertGt(_k(), kBefore, "fee stays in the pool");
    }

    function test_Swap_BtoA() public {
        _seed(1_000_000, 4_000_000);
        uint256 expected = amm.getAmountOut(400_000, 4_000_000, 1_000_000);
        vm.prank(bob);
        uint256 out = amm.swap(IERC20(address(tokenB)), 400_000, 0, bob);
        assertEq(out, expected);
        assertEq(amm.reserveB(), 4_400_000);
        assertEq(amm.reserveA(), 1_000_000 - expected);
        assertGe(_k(), 4_000_000_000_000);
    }

    function test_Swap_Reverts() public {
        IERC20 a = IERC20(address(tokenA));

        vm.prank(bob);
        vm.expectRevert(MiniAMM.InsufficientLiquidity.selector);
        amm.swap(a, 1000, 0, bob); // empty pool

        _seed(1_000_000, 4_000_000);
        vm.startPrank(bob);
        vm.expectRevert(MiniAMM.InvalidToken.selector);
        amm.swap(IERC20(address(0x1234)), 1000, 0, bob);
        vm.expectRevert(MiniAMM.InvalidRecipient.selector);
        amm.swap(a, 1000, 0, address(0));
        vm.expectRevert(MiniAMM.InsufficientAmount.selector);
        amm.swap(a, 0, 0, bob);
        vm.expectRevert(abi.encodeWithSelector(MiniAMM.SlippageExceeded.selector, 362_644, 362_645));
        amm.swap(a, 100_000, 362_645, bob);
        vm.stopPrank();
    }

    function test_Swap_DustOutputReverts() public {
        _seed(4_000_000, 1_000_000);
        vm.prank(bob);
        vm.expectRevert(MiniAMM.InsufficientOutputAmount.selector);
        amm.swap(IERC20(address(tokenA)), 1, 0, bob); // 1*997*1e6 / (4e6*1000 + 997) = 0
    }

    function test_Swap_WithoutBalanceRevertsWithoutSideEffects() public {
        _seed(1_000_000, 4_000_000);
        vm.prank(carol);
        tokenA.approve(address(amm), type(uint256).max); // approved, but carol has no tokens
        vm.prank(carol);
        vm.expectRevert();
        amm.swap(IERC20(address(tokenA)), 1000, 0, carol);
        assertEq(amm.reserveA(), 1_000_000);
        assertEq(amm.reserveB(), 4_000_000);
    }

    function test_Swap_BigTradesMoveThePriceMore() public {
        _seed(1_000_000e18, 1_000_000e18);
        // effective price (out per 1 in) gets worse as the trade grows
        uint256 small = amm.getAmountOut(1_000e18, 1_000_000e18, 1_000_000e18) * 1e18 / 1_000e18;
        uint256 medium = amm.getAmountOut(100_000e18, 1_000_000e18, 1_000_000e18) * 1e18 / 100_000e18;
        uint256 large = amm.getAmountOut(1_000_000e18, 1_000_000e18, 1_000_000e18) * 1e18 / 1_000_000e18;
        assertGt(small, medium);
        assertGt(medium, large);
        assertLt(large, 0.5e18, "selling as much as the whole reserve gives < half the spot price");
    }

    // ------------------------------------------------------------------ STEP 5: security

    function test_Donation_DoesNotMoveThePrice() public {
        _seed(1_000_000, 4_000_000);
        uint256 quoteBefore = amm.getAmountOut(10_000, amm.reserveA(), amm.reserveB());

        vm.prank(bob);
        require(tokenB.transfer(address(amm), 3_000_000)); // direct donation, no function call

        assertEq(amm.reserveB(), 4_000_000, "reserves are internal accounting");
        vm.prank(bob);
        uint256 out = amm.swap(IERC20(address(tokenA)), 10_000, 0, bob);
        assertEq(out, quoteBefore, "same price as before the donation");
    }

    function test_Reentrancy_CallbackTokenCannotSwapAtStalePrice() public {
        CallbackToken cbk = new CallbackToken();
        MiniAMM pool = new MiniAMM(IERC20(address(cbk)), IERC20(address(tokenB)));

        cbk.mint(alice, 1_000_000e18);
        vm.startPrank(alice);
        cbk.approve(address(pool), type(uint256).max);
        tokenB.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1_000_000e18, 1_000_000e18, 0);
        vm.stopPrank();

        // the token contract itself will try to re-enter with 100k tokenB
        tokenB.mint(address(cbk), 100_000e18);
        cbk.arm(address(pool), IERC20(address(tokenB)), 100_000e18);

        // bob buys CBK with tokenB -> pool sends CBK out -> hook fires -> re-entrant swap attempt
        vm.prank(bob);
        tokenB.approve(address(pool), type(uint256).max);
        vm.prank(bob);
        uint256 out = pool.swap(IERC20(address(tokenB)), 100_000e18, 0, bob);

        assertTrue(cbk.reentryAttempted(), "hook fired");
        assertFalse(cbk.reentrySucceeded(), "re-entrant swap must fail");
        assertEq(cbk.balanceOf(bob), out);
        assertEq(tokenB.balanceOf(address(cbk)), 100_000e18, "attacker kept its tokens: no trade happened");
        // accounting is still exact
        assertEq(pool.reserveA(), cbk.balanceOf(address(pool)));
        assertEq(pool.reserveB(), tokenB.balanceOf(address(pool)));
    }

    function test_SharePrice_NeverDropsAfterRoundTrips() public {
        _seed(1_000_000, 4_000_000);
        uint256 valueBefore = amm.reserveA() * 1e18 / amm.totalSupply();

        vm.startPrank(bob);
        for (uint256 i = 0; i < 5; ++i) {
            (,, uint256 s) = amm.addLiquidity(333_333, 1_333_337, 0);
            amm.removeLiquidity(s, 0, 0);
        }
        vm.stopPrank();

        uint256 valueAfter = amm.reserveA() * 1e18 / amm.totalSupply();
        assertGe(valueAfter, valueBefore, "rounding always favours the pool");
    }

    // ------------------------------------------------------------------ BONUS 2: sync / skim

    function test_Skim_SendsOnlyTheExcess() public {
        _seed(1_000_000, 4_000_000);
        vm.startPrank(bob);
        require(tokenA.transfer(address(amm), 123));
        require(tokenB.transfer(address(amm), 456));
        vm.stopPrank();

        vm.prank(carol); // anyone can call
        amm.skim(carol);
        assertEq(tokenA.balanceOf(carol), 123);
        assertEq(tokenB.balanceOf(carol), 456);
        assertEq(amm.reserveA(), 1_000_000);
        assertEq(tokenA.balanceOf(address(amm)), 1_000_000);

        vm.expectRevert(MiniAMM.InvalidRecipient.selector);
        amm.skim(address(0));
    }

    function test_Sync_AcceptsDonationIntoReserves() public {
        _seed(1_000_000, 4_000_000);
        vm.prank(bob);
        require(tokenA.transfer(address(amm), 1_000_000));

        vm.prank(carol);
        amm.sync();
        assertEq(amm.reserveA(), 2_000_000);
        assertEq(amm.reserveB(), 4_000_000);
        // donation now belongs to the LPs
        vm.prank(alice);
        (uint256 a,) = amm.removeLiquidity(1_000_000, 0, 0);
        assertEq(a, 1_000_000);
    }

    // ------------------------------------------------------------------ known limitation

    function test_FeeOnTransferToken_BreaksAccounting() public {
        FeeOnTransferToken fee = new FeeOnTransferToken();
        MiniAMM pool = new MiniAMM(IERC20(address(fee)), IERC20(address(tokenB)));
        fee.mint(alice, 1e24);
        vm.startPrank(alice);
        fee.approve(address(pool), type(uint256).max);
        tokenB.approve(address(pool), type(uint256).max);
        pool.addLiquidity(1e21, 1e21, 0);
        vm.stopPrank();
        // the pool booked 1e21 but received only 99%
        assertEq(pool.reserveA(), 1e21);
        assertLt(fee.balanceOf(address(pool)), pool.reserveA());
    }

    // ------------------------------------------------------------------ fuzz

    /// @dev The output can never reach the whole reserve.
    function testFuzz_GetAmountOutBelowReserve(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) public view {
        amountIn = bound(amountIn, 1, 1e36);
        reserveIn = bound(reserveIn, 1, 1e36);
        reserveOut = bound(reserveOut, 1, 1e36);
        assertLt(amm.getAmountOut(amountIn, reserveIn, reserveOut), reserveOut);
    }

    /// @dev Paying getAmountIn(x) always yields at least x.
    function testFuzz_GetAmountInIsEnough(uint256 amountOut, uint256 reserveIn, uint256 reserveOut) public view {
        reserveIn = bound(reserveIn, 1000, 1e30);
        reserveOut = bound(reserveOut, 1000, 1e30);
        amountOut = bound(amountOut, 1, reserveOut - 1);
        uint256 amountIn = amm.getAmountIn(amountOut, reserveIn, reserveOut);
        assertGe(amm.getAmountOut(amountIn, reserveIn, reserveOut), amountOut);
    }

    /// @dev Any swap keeps k from decreasing.
    function testFuzz_SwapNeverDecreasesK(uint256 ra, uint256 rb, uint256 amountIn, bool aToB) public {
        ra = bound(ra, 1e6, 1e27);
        rb = bound(rb, 1e6, 1e27);
        _seed(ra, rb);
        amountIn = bound(amountIn, 1, 1e27);
        IERC20 tIn = aToB ? IERC20(address(tokenA)) : IERC20(address(tokenB));
        (uint256 rIn, uint256 rOut) = aToB ? (ra, rb) : (rb, ra);
        vm.assume(amm.getAmountOut(amountIn, rIn, rOut) > 0);

        uint256 kBefore = _k();
        vm.prank(bob);
        amm.swap(tIn, amountIn, 0, bob);
        assertGe(_k(), kBefore);
    }

    /// @dev Depositing and immediately withdrawing never returns more than was deposited.
    function testFuzz_AddRemoveRoundTripNeverProfits(uint256 a, uint256 b) public {
        _seed(1_000_000e18, 3_000_000e18);
        a = bound(a, 1e6, 1e26);
        b = bound(b, 1e6, 1e26);
        uint256 aBefore = tokenA.balanceOf(bob);
        uint256 bBefore = tokenB.balanceOf(bob);

        vm.startPrank(bob);
        (,, uint256 s) = amm.addLiquidity(a, b, 0);
        amm.removeLiquidity(s, 0, 0);
        vm.stopPrank();

        assertLe(tokenA.balanceOf(bob), aBefore);
        assertLe(tokenB.balanceOf(bob), bBefore);
    }
}
