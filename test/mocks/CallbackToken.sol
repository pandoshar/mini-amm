// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

interface IPool {
    function swap(IERC20 tokenIn, uint256 amountIn, uint256 minAmountOut, address to) external returns (uint256);
}

/// @notice ERC-20 with an ERC-777-style hook: when the pool SENDS this token out, the token immediately
///         tries to swap again inside the same transaction, hoping to trade at the stale (pre-update) price.
contract CallbackToken is ERC20 {
    address public pool;
    IERC20 public attackTokenIn;
    uint256 public attackAmountIn;
    bool public armed;
    bool public reentryAttempted;
    bool public reentrySucceeded;

    constructor() ERC20("Callback Token", "CBK") {}

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }

    /// @dev The token contract itself is the attacker: it must hold `tokenIn_` and have approved the pool.
    function arm(address pool_, IERC20 tokenIn_, uint256 amountIn_) external {
        pool = pool_;
        attackTokenIn = tokenIn_;
        attackAmountIn = amountIn_;
        armed = true;
        tokenIn_.approve(pool_, type(uint256).max);
    }

    function _update(address from, address to, uint256 value) internal override {
        super._update(from, to, value);
        if (armed && pool != address(0) && from == pool) {
            armed = false;
            reentryAttempted = true;
            try IPool(pool).swap(attackTokenIn, attackAmountIn, 0, address(this)) {
                reentrySucceeded = true;
            } catch {}
        }
    }
}
