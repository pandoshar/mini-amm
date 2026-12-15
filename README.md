# Mini-AMM

A minimal constant-product decentralized exchange (the Uniswap V2 idea, `x · y = k`) for one pair of ERC-20 tokens, written in Solidity with Foundry tests, invariant tests and a small web frontend.

![tests](https://github.com/pandoshar/mini-amm/actions/workflows/test.yml/badge.svg)

## What it does

- **Liquidity providers** deposit both tokens and receive LP shares. The pool contract itself is the LP token (OpenZeppelin `ERC20`, symbol `MLP`).
- **Traders** swap an exact amount of one token for the other. A 0.3% fee stays in the pool and belongs to the LPs.
- **Reserves are internal accounting**, not `balanceOf`. Tokens sent to the pool directly do not move the price. `sync()` accepts them into the reserves and `skim()` sends them out.

| Function | Description |
|---|---|
| `quote(amountIn, reserveIn, reserveOut)` | Amount of the other token at the current ratio, no fee |
| `getAmountOut(amountIn, reserveIn, reserveOut)` | Swap output with the 0.3% fee (Uniswap V2 formula) |
| `getAmountIn(amountOut, reserveIn, reserveOut)` | Input needed for an exact output, rounded up (bonus) |
| `addLiquidity(aDesired, bDesired, minShares)` | Deposits only the amounts that keep the ratio and mints shares |
| `removeLiquidity(shares, minA, minB)` | Burns shares and returns the proportional reserves |
| `swap(tokenIn, amountIn, minAmountOut, to)` | Exact-input swap with slippage protection |
| `sync()` / `skim(to)` | Handle donated tokens (bonus) |

### How it differs from Uniswap V2

To be clear about what it is: this is a teaching-sized version.

- One pool and one pair. There is no factory and no router.
- No flash swaps, no `swap(amount0Out, amount1Out, to, data)` callback interface, no TWAP price oracle, no protocol fee switch.
- Exact-input swaps only. `getAmountIn` is provided for quoting, but there is no exact-output swap function.
- Reserves are `uint256` rather than packed `uint112`, and errors are custom errors.

## Deriving `getAmountOut` from `x · y = k`

Let the reserves be `x` (input token) and `y` (output token). A trader sends `Δx`, and the pool keeps 0.3% of it as a fee, so only `γ·Δx` with `γ = 0.997` takes part in the curve. The pool pays out `Δy` so that the product does not fall:

```
(x + γ·Δx) · (y − Δy) = x · y
y − Δy = x·y / (x + γ·Δx)
Δy     = y − x·y / (x + γ·Δx)
Δy     = y·(x + γ·Δx − x) / (x + γ·Δx)
Δy     = γ·Δx · y / (x + γ·Δx)
```

With integers (`γ = 997/1000`, multiply the numerator and denominator by 1000):

```
amountOut = amountIn·997 · reserveOut / (reserveIn·1000 + amountIn·997)      (rounded down)
```

The full `Δx` (fee included) is added to the reserves, so after the trade `(x + Δx)(y − Δy) > x·y`. **k grows by the fee.** Rounding the output down only increases `k` further.

Example from the task: reserves `1,000,000 A / 4,000,000 B`, sell `100,000 A` → receive `362,644 B`, `k` goes from `4.000000·10¹²` to `4.0010916·10¹²`.

## Price impact: big trades move the price more

Pool `1,000,000 A / 4,000,000 B` (spot price 4 B per A):

| Sell A | Receive B | Your price (B per A) | Price impact |
|---:|---:|---:|---:|
| 1,000 | 3,984 | 3.9840 | 0.40% (≈ the fee) |
| 10,000 | 39,486 | 3.9486 | 1.29% |
| 100,000 | 362,644 | 3.6264 | 9.34% |
| 250,000 | 798,078 | 3.1923 | 20.19% |
| 500,000 | 1,330,663 | 2.6613 | 33.47% |
| 1,000,000 | 1,996,995 | 1.9970 | 50.08% |

```mermaid
xychart-beta
    title "Price impact vs trade size (pool 1M A / 4M B)"
    x-axis "A sold (thousands)" [1, 10, 100, 250, 500, 1000]
    y-axis "price impact %" 0 --> 55
    line [0.40, 1.29, 9.34, 20.19, 33.47, 50.08]
```

The frontend draws the same curve live for the current pool, together with the pool's position on the `x·y = k` hyperbola before and after the trade.

## Security model

There are no privileged roles: no owner, no admin, no pause. Every function is permissionless, and all token transfers use OpenZeppelin `SafeERC20`.

| Risk | What it is | How it is handled |
|---|---|---|
| **Slippage** | The price moves (because of other trades) between signing and execution | Every state-changing function takes a minimum (`minShares`, `minAmountA/B`, `minAmountOut`) and reverts with `SlippageExceeded` if the pool would give less |
| **Reentrancy** | A token with a transfer hook (ERC-777 style) calls back into the pool mid-transaction to trade at a stale price | `nonReentrant` on every state-changing function **and** Checks-Effects-Interactions: reserves are updated before tokens leave the pool. Tested with a callback token that tries to swap again from inside the transfer |
| **Share inflation (first depositor attack)** | The first LP mints a tiny number of shares and then donates tokens, making one share so expensive that later depositors' shares round down to 0 | `MINIMUM_LIQUIDITY = 1000` shares are minted to `0xdEaD` on the first deposit and can never be burned, and donations don't change the reserves until `sync()` |
| **Price manipulation via donations** | Sending tokens to the pool to move the price | The price comes from internal `reserveA/reserveB`, never from `balanceOf` |
| **Rounding** | Small errors that leak value from the pool over many operations | Every division rounds in favour of the pool: swap outputs and withdrawals round down, `getAmountIn` rounds up, and deposits mint `min(...)` shares |
| **Overflow** | Large intermediate products | Solidity 0.8 checked arithmetic plus OpenZeppelin `Math.mulDiv` (512-bit intermediate) in `quote`, `getAmountOut`, the share math and withdrawals |

## Known limitations

- **Fee-on-transfer and rebasing tokens are not supported.** The pool books the requested amount, not the amount received, so the books drift from reality (`test_FeeOnTransferToken_BreaksAccounting` documents this).
- **No protection against sandwich attacks beyond `minAmountOut`.** A searcher can still trade right before and after you, up to your slippage tolerance.
- No deadline parameter. A transaction left pending for a long time can execute later, but only within your minimums.
- Not audited. Do not use it with real funds.

## Tests

```bash
git clone --recursive https://github.com/pandoshar/mini-amm.git
cd mini-amm
forge test
forge coverage --no-match-coverage "(test|script)/"
```

The suite has **36 tests**: 28 unit tests, 4 fuzz tests (1,000 runs each) and 4 invariants (256 runs × 64 calls).

- **Math**: `getAmountOut` checked against five values computed independently with exact integer arithmetic, including the task's `(100, 1000, 1000) → 90` and `(100000, 1e6, 4e6) → 362644`. Also `quote`, `getAmountIn` and reverts.
- **Liquidity**: first deposit (`1,999,000` shares to the provider and `1,000` locked), proportional and unbalanced second deposits (the excess is never taken), slippage, missing `approve`, partial and last-provider withdrawals (the pool keeps working).
- **Swaps**: the task example to the wei, both directions, `minAmountOut`, invalid token or recipient, empty pool, dust trades, missing balance.
- **Security**: donations don't move the price, a callback-token reentrancy attack fails, share price never drops after deposit/withdraw round trips, `sync` and `skim`.
- **Fuzz**:
  - `getAmountOut(x) < reserveOut` for any `x`
  - `getAmountIn` always buys at least the requested output
  - no swap ever decreases `k`
  - a deposit followed by a withdrawal never profits
- **Invariants** (random sequences of swaps, deposits, withdrawals, donations, `sync` and `skim`):
  - no swap ever decreased `reserveA × reserveB`
  - the value of one LP share (`√k / totalSupply`) never drops
  - the pool's token balances always cover its reserves
  - the 1,000 locked shares stay locked and the reserves never reach zero

Coverage of `src/MiniAMM.sol`:

| % Lines | % Statements | % Branches | % Funcs |
|---:|---:|---:|---:|
| 100.00% (85/85) | 99.24% (131/132) | 96.97% (32/33) | 100.00% (9/9) |

## Local playground and frontend

One command starts a local chain, deploys two test tokens and the pool with liquidity (1 TKA = 4 TKB), and serves the frontend:

```bash
./start.sh
# → open http://localhost:5174/?pool=0x...   (Ctrl+C stops everything)
```

`frontend/index.html` is a single page with no build step (ethers v6 from a CDN). It offers:

- **Swap** with a live quote, price impact, fee, slippage tolerance and minimum received
- **Add liquidity**, which keeps the pool ratio automatically and shows how much will really be taken and how many shares you get
- **Remove liquidity** with a percentage slider
- **Tokens**: mint test tokens, donate to the pool, `sync()` and `skim()`
- Live charts of the `x·y = k` curve and of price impact
- Readable errors (`SlippageExceeded`, `InsufficientLiquidity`, …)

Manual alternative: run `anvil`, then `forge script script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 --broadcast`, then `cd frontend && python3 -m http.server 5174`.

## Repository layout

```
src/MiniAMM.sol                       the pool
test/MiniAMM.t.sol                    unit + fuzz tests
test/invariant/                       invariant handler and properties
test/mocks/                           ERC-20, callback (reentrancy) token, fee-on-transfer token
script/DeployLocal.s.sol              local deployment with test tokens and initial liquidity
script/TestToken.sol                  mintable test ERC-20 (local only)
frontend/index.html                   single-page dApp
start.sh                              one-command local playground
.github/workflows/test.yml            CI: build, test, coverage
```

## License

MIT
