# Decentralized Stablecoin (DSC)

[![CI](https://github.com/agent-mino/Foundry-DEfi-Stablecoin/actions/workflows/test.yml/badge.svg)](https://github.com/agent-mino/Foundry-DEfi-Stablecoin/actions/workflows/test.yml)

An algorithmic, overcollateralized stablecoin pegged to $1 USD, backed by wETH and wBTC. Inspired by MakerDAO's DAI but with no governance and no fees — the peg is maintained purely by the collateral and liquidation mechanics.

## Architecture

```
User
 ├─▶ depositCollateral(wETH | wBTC)     ─▶ DSCEngine tracks s_collateralDeposited
 ├─▶ mintDsc(amount)                    ─▶ checks health factor, mints DSC token
 ├─▶ burnDsc + redeemCollateral         ─▶ pay back debt, withdraw collateral
 └─▶ liquidate(user, collateral, debt)  ─▶ cover user's debt, receive collateral + 10% bonus

DSCEngine ──owns──▶ DecentralizedStableCoin (ERC-20, mint/burn restricted to engine)
DSCEngine ──reads──▶ Chainlink price feeds (wETH/USD, wBTC/USD) via OracleLib
```

### Contracts

**`DecentralizedStableCoin`** — ERC-20 with `mint` and `burn` gated to `onlyOwner`. Ownership is transferred to `DSCEngine` at deploy time so only the engine can create or destroy DSC.

**`DSCEngine`** — the core protocol. Handles all collateral accounting, health factor checks, minting, and liquidations. Follows CEI (Checks-Effects-Interactions) throughout and uses `ReentrancyGuard` on all state-changing functions.

**`OracleLib`** — wraps Chainlink's `latestRoundData` with a staleness check. Reverts if the price feed hasn't updated in 3 hours, freezing the protocol rather than operating on stale data.

## Collateral and health factor

The system requires **200% overcollateralization** at all times:

```
health factor = (collateral_value_USD × 50%) / dsc_minted
```

A health factor below 1 means the position is undercollateralized and eligible for liquidation. The liquidator covers the user's DSC debt and receives the equivalent collateral plus a **10% bonus**.

| Constant | Value | Meaning |
|---|---|---|
| `LIQUIDATION_THRESHOLD` | 50 | enforces 200% collateral ratio |
| `LIQUIDATOR_BONUS` | 10% | incentive for calling `liquidate()` |
| `MIN_HEALTH_FACTOR` | 1e18 | positions below this can be liquidated |
| Oracle timeout | 3 hours | stale price freezes all state changes |

## Key functions

| Function | Who | What |
|---|---|---|
| `depositCollateralAndMintDsc` | user | atomic deposit + mint in one transaction |
| `redeemCollateralForDsc` | user | atomic burn + redeem in one transaction |
| `liquidate(collateral, user, debtToCover)` | anyone | cover user's debt, take collateral + 10% |
| `getHealthFactor()` | anyone | read the caller's current health factor |
| `getAccountInformation(user)` | anyone | total DSC minted + collateral value in USD |

## Tests

Unit tests cover individual functions and edge cases. The fuzz suite uses a **Handler-based invariant test**: the Handler constrains calls to valid state transitions and the invariant asserts that total DSC supply never exceeds total collateral value — the core protocol guarantee.

```bash
forge test                                                          # all tests
forge test --match-path test/fuzz/Invariants.t.sol -vvv            # invariant suite
```

## Tech stack

Solidity 0.8.18 · OpenZeppelin (ERC-20, ReentrancyGuard, Ownable) · Chainlink price feeds · Foundry (Forge + Anvil)

## Run locally

Requires [Foundry](https://book.getfoundry.sh/getting-started/installation).

```bash
git clone --recurse-submodules https://github.com/agent-mino/Foundry-DEfi-Stablecoin.git
cd Foundry-DEfi-Stablecoin
forge build
forge test
```

## Deploy

```bash
# Sepolia (set PRIVATE_KEY and SEPOLIA_RPC_URL in .env)
forge script script/DeployDSC.s.sol --broadcast --rpc-url $SEPOLIA_RPC_URL --private-key $PRIVATE_KEY
```

The deploy script wires up both price feeds and transfers DSC ownership to the engine automatically.

## CI

Every push runs `forge fmt --check`, `forge build --sizes`, and `forge test -vvv`.
