# Onlend circuit-breaker fallback defeated by primary-feed reverts — PoC

Proof of concept for a finding against Onlend's lending contracts
(github.com/Onlend/onlend-contracts @ `4c2cfe91e1cd5b1ee5b2d08814e476db32e05ea7`),
produced during the Sherlock Onlend audit engagement.

## What it proves

`NodeManager._processParents` processes every parent eagerly and lets any parent revert
bubble up. The fallback parent of `STALENESS_CIRCUIT_BREAKER` /
`PRICE_DEVIATION_CIRCUIT_BREAKER` is only reached when the primary processes successfully
but is stale or deviating. When the primary feed fails harder — a negative Chainlink
answer (reverts in `AggregatorV3Node`'s `SafeCast.toUint256`) or a reverting aggregator —
`getPrice` reverts and the configured fallback is never consulted, even when the
fallback is fresh and healthy. Borrows, collateral withdrawals and liquidations on pools
priced by the node revert until the primary feed recovers.

Tests (`test/poc/C2FallbackRevert.t.sol`):

- `test_C2_FallbackServesWhenPrimaryMerelyStale` — control: stale primary, fallback
  serves 2000e18.
- `test_C2_NegativePrimaryAnswerDefeatsFallback` — primary answer −5e8, fresh fallback:
  `getPrice` reverts.
- `test_C2_RevertingPrimaryFeedDefeatsFallback` — primary `latestRoundData` reverts,
  fresh fallback: `getPrice` reverts.

## Run

```bash
forge test --match-path "test/poc/C2FallbackRevert.t.sol"
```

All 3 tests pass against the audited commit. `src/` is the audited Onlend source,
included so the PoC runs standalone; original licenses (BUSL-1.1 / MIT per file) apply.
