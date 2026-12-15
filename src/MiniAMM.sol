// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

/// @title MiniAMM — a constant-product market maker (Uniswap V2 idea) for ONE pair of tokens
/// @notice x * y = k. Liquidity providers deposit both tokens and receive LP shares (this contract IS the LP token).
///         Traders swap one token for the other and pay a 0.3% fee that stays in the pool.
contract MiniAMM is ERC20, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ============================================================
    //  PROVIDED PART (identical to the student starter file)
    // ============================================================
    uint256 public constant MINIMUM_LIQUIDITY = 1000;   // shares locked forever at the first deposit
    address public constant DEAD = address(0xdEaD);     // where the locked shares live
    uint256 public constant FEE_NUMERATOR = 997;        // 0.3% fee  ->  trader keeps 997/1000 of the input
    uint256 public constant FEE_DENOMINATOR = 1000;

    IERC20 public immutable tokenA;
    IERC20 public immutable tokenB;
    uint256 public reserveA;    // the pool's INTERNAL accounting of tokenA (not balanceOf!)
    uint256 public reserveB;

    event LiquidityAdded(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event LiquidityRemoved(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event Swap(address indexed sender, address indexed tokenIn, uint256 amountIn, uint256 amountOut, address indexed to);

    constructor(IERC20 a, IERC20 b) ERC20("MiniAMM LP", "MLP") {
        require(address(a) != address(0) && address(b) != address(0), "zero token");
        require(address(a) != address(b), "identical tokens");
        tokenA = a;
        tokenB = b;
    }

    // ============================================================
    //  IMPLEMENTATION
    // ============================================================

    /// @notice Emitted when the reserves are set to the real balances by `sync`.
    /// @param reserveA New reserve of tokenA.
    /// @param reserveB New reserve of tokenB.
    event Sync(uint256 reserveA, uint256 reserveB);

    /// @notice An input amount is zero.
    error InsufficientAmount();
    /// @notice A reserve is zero (the pool is empty) or an output would drain a whole reserve.
    error InsufficientLiquidity();
    /// @notice The deposit would mint zero shares (or, for the first deposit, not more than MINIMUM_LIQUIDITY).
    error InsufficientLiquidityMinted();
    /// @notice The withdrawal would pay out zero of a token.
    error InsufficientLiquidityBurned();
    /// @notice The swap would pay out zero tokens.
    error InsufficientOutputAmount();
    /// @notice The result is worse than the caller's minimum (slippage protection).
    /// @param actual What the pool would give.
    /// @param minimum What the caller asked for at least.
    error SlippageExceeded(uint256 actual, uint256 minimum);
    /// @notice `tokenIn` is neither tokenA nor tokenB.
    error InvalidToken();
    /// @notice The recipient is the zero address.
    error InvalidRecipient();

    // ------------------------------------------------------------
    // STEP 1 — pure math
    // ------------------------------------------------------------

    /// @notice Amount of the other token that keeps the pool ratio: `amountIn * reserveOut / reserveIn` (rounded down).
    /// @param amountIn Amount of the first token.
    /// @param reserveIn Reserve of the first token.
    /// @param reserveOut Reserve of the other token.
    /// @return Equivalent amount of the other token at the current ratio (no fee).
    function quote(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) public pure returns (uint256) {
        if (amountIn == 0) revert InsufficientAmount();
        if (reserveIn == 0 || reserveOut == 0) revert InsufficientLiquidity();
        return Math.mulDiv(amountIn, reserveOut, reserveIn);
    }

    /// @notice Output of a swap of `amountIn` with the 0.3% fee (Uniswap V2 formula, rounded down).
    /// @dev out = in*997*reserveOut / (reserveIn*1000 + in*997). Returns 0 for dust inputs instead of reverting.
    /// @param amountIn Exact amount sent to the pool.
    /// @param reserveIn Reserve of the input token.
    /// @param reserveOut Reserve of the output token.
    /// @return Amount the trader receives.
    function getAmountOut(uint256 amountIn, uint256 reserveIn, uint256 reserveOut) public pure returns (uint256) {
        if (amountIn == 0) revert InsufficientAmount();
        if (reserveIn == 0 || reserveOut == 0) revert InsufficientLiquidity();
        uint256 inWithFee = amountIn * FEE_NUMERATOR;
        return Math.mulDiv(inWithFee, reserveOut, reserveIn * FEE_DENOMINATOR + inWithFee);
    }

    // ------------------------------------------------------------
    // STEP 2 — add liquidity
    // ------------------------------------------------------------

    /// @notice Deposits both tokens and mints LP shares. Only the amounts that keep the pool ratio are taken.
    /// @dev The caller must `approve` both tokens to this contract first. The first deposit sets the price and
    ///      locks MINIMUM_LIQUIDITY shares at DEAD forever (protection against share-inflation attacks).
    /// @param amountADesired Maximum amount of tokenA the caller is willing to deposit.
    /// @param amountBDesired Maximum amount of tokenB the caller is willing to deposit.
    /// @param minShares Minimum shares to receive, otherwise revert (slippage protection).
    /// @return usedA Amount of tokenA actually taken.
    /// @return usedB Amount of tokenB actually taken.
    /// @return shares LP shares minted to the caller.
    function addLiquidity(uint256 amountADesired, uint256 amountBDesired, uint256 minShares)
        external
        nonReentrant
        returns (uint256 usedA, uint256 usedB, uint256 shares)
    {
        if (amountADesired == 0 || amountBDesired == 0) revert InsufficientAmount();

        uint256 supply = totalSupply();
        if (supply == 0) {
            (usedA, usedB) = (amountADesired, amountBDesired);
            uint256 liquidity = Math.sqrt(usedA * usedB);
            if (liquidity <= MINIMUM_LIQUIDITY) revert InsufficientLiquidityMinted();
            shares = liquidity - MINIMUM_LIQUIDITY;
        } else {
            uint256 optimalB = quote(amountADesired, reserveA, reserveB);
            if (optimalB <= amountBDesired) {
                (usedA, usedB) = (amountADesired, optimalB);
            } else {
                uint256 optimalA = quote(amountBDesired, reserveB, reserveA);
                (usedA, usedB) = (optimalA, amountBDesired);
            }
            shares = Math.min(Math.mulDiv(usedA, supply, reserveA), Math.mulDiv(usedB, supply, reserveB));
        }

        if (shares == 0) revert InsufficientLiquidityMinted();
        if (shares < minShares) revert SlippageExceeded(shares, minShares);

        tokenA.safeTransferFrom(msg.sender, address(this), usedA);
        tokenB.safeTransferFrom(msg.sender, address(this), usedB);

        if (supply == 0) _mint(DEAD, MINIMUM_LIQUIDITY);
        _mint(msg.sender, shares);

        reserveA += usedA;
        reserveB += usedB;

        emit LiquidityAdded(msg.sender, usedA, usedB, shares);
    }

    // ------------------------------------------------------------
    // STEP 3 — remove liquidity
    // ------------------------------------------------------------

    /// @notice Burns `shares` and returns the proportional part of both reserves (rounded down, in favour of the pool).
    /// @param shares LP shares to burn.
    /// @param minAmountA Minimum tokenA to receive, otherwise revert.
    /// @param minAmountB Minimum tokenB to receive, otherwise revert.
    /// @return amountA tokenA sent to the caller.
    /// @return amountB tokenB sent to the caller.
    function removeLiquidity(uint256 shares, uint256 minAmountA, uint256 minAmountB)
        external
        nonReentrant
        returns (uint256 amountA, uint256 amountB)
    {
        if (shares == 0) revert InsufficientAmount();

        uint256 supply = totalSupply();
        amountA = Math.mulDiv(shares, reserveA, supply);
        amountB = Math.mulDiv(shares, reserveB, supply);
        if (amountA == 0 || amountB == 0) revert InsufficientLiquidityBurned();
        if (amountA < minAmountA) revert SlippageExceeded(amountA, minAmountA);
        if (amountB < minAmountB) revert SlippageExceeded(amountB, minAmountB);

        // Effects: burn first (reverts if the caller has fewer shares), then update reserves
        _burn(msg.sender, shares);
        reserveA -= amountA;
        reserveB -= amountB;

        // Interactions
        tokenA.safeTransfer(msg.sender, amountA);
        tokenB.safeTransfer(msg.sender, amountB);

        emit LiquidityRemoved(msg.sender, amountA, amountB, shares);
    }

    // ------------------------------------------------------------
    // STEP 4 — swap an exact input amount
    // ------------------------------------------------------------

    /// @notice Swaps an exact `amountIn` of `tokenIn` for the other token and sends it to `to`.
    /// @dev The caller must `approve` `tokenIn` first. Reserves are updated before the output transfer (CEI).
    /// @param tokenIn tokenA or tokenB.
    /// @param amountIn Exact amount of `tokenIn` to sell.
    /// @param minAmountOut Minimum output, otherwise revert (slippage protection).
    /// @param to Recipient of the output tokens.
    /// @return amountOut Amount of the other token sent to `to`.
    function swap(IERC20 tokenIn, uint256 amountIn, uint256 minAmountOut, address to)
        external
        nonReentrant
        returns (uint256 amountOut)
    {
        bool aToB = tokenIn == tokenA;
        if (!aToB && tokenIn != tokenB) revert InvalidToken();
        if (to == address(0)) revert InvalidRecipient();
        if (reserveA == 0 || reserveB == 0) revert InsufficientLiquidity();

        (uint256 reserveIn, uint256 reserveOut) = aToB ? (reserveA, reserveB) : (reserveB, reserveA);
        amountOut = getAmountOut(amountIn, reserveIn, reserveOut);
        if (amountOut == 0) revert InsufficientOutputAmount();
        if (amountOut < minAmountOut) revert SlippageExceeded(amountOut, minAmountOut);

        tokenIn.safeTransferFrom(msg.sender, address(this), amountIn);

        if (aToB) {
            reserveA += amountIn;
            reserveB -= amountOut;
        } else {
            reserveB += amountIn;
            reserveA -= amountOut;
        }

        IERC20 tokenOut = aToB ? tokenB : tokenA;
        tokenOut.safeTransfer(to, amountOut);

        emit Swap(msg.sender, address(tokenIn), amountIn, amountOut, to);
    }

    // ------------------------------------------------------------
    // BONUS 1 — getAmountIn
    // ------------------------------------------------------------

    /// @notice Input needed to receive exactly `amountOut` (rounded UP, in favour of the pool).
    /// @param amountOut Desired output.
    /// @param reserveIn Reserve of the input token.
    /// @param reserveOut Reserve of the output token. Must be greater than `amountOut`.
    /// @return Required input amount.
    function getAmountIn(uint256 amountOut, uint256 reserveIn, uint256 reserveOut) public pure returns (uint256) {
        if (amountOut == 0) revert InsufficientAmount();
        if (reserveIn == 0 || amountOut >= reserveOut) revert InsufficientLiquidity();
        uint256 numerator = reserveIn * amountOut * FEE_DENOMINATOR;
        uint256 denominator = (reserveOut - amountOut) * FEE_NUMERATOR;
        return numerator / denominator + 1;
    }

    // ------------------------------------------------------------
    // BONUS 2 — donations
    // ------------------------------------------------------------

    /// @notice Sets the reserves to the pool's real token balances (accepts donated tokens into the pool).
    function sync() external nonReentrant {
        reserveA = tokenA.balanceOf(address(this));
        reserveB = tokenB.balanceOf(address(this));
        emit Sync(reserveA, reserveB);
    }

    /// @notice Sends tokens that are above the reserves (donations) to `to`. Reserves are not changed.
    /// @param to Recipient of the excess tokens.
    function skim(address to) external nonReentrant {
        if (to == address(0)) revert InvalidRecipient();
        uint256 extraA = tokenA.balanceOf(address(this)) - reserveA;
        uint256 extraB = tokenB.balanceOf(address(this)) - reserveB;
        if (extraA > 0) tokenA.safeTransfer(to, extraA);
        if (extraB > 0) tokenB.safeTransfer(to, extraB);
    }
}
