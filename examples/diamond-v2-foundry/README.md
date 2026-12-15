# Diamond V2 fork tests

This example exercises the BSC single-pair pool and Diamond V2 through the
same test router. The fork uses the deployed contracts, tokens, WBNB, and
Permit2 at BSC block `139305818`. The fixture adds synthetic balances and
curve and price parameters, then enables the Diamond lanes locally.

From this directory, with Foundry and a BSC RPC that serves the pinned
block's state:

```sh
mkdir -p lib
git clone --depth 1 --branch v1.9.7 https://github.com/foundry-rs/forge-std.git lib/forge-std
forge build
forge test --fork-url "$BSC_RPC_URL" --fork-block-number 139305818 --no-storage-caching -vv
```

The tests use fork-local state changes and signatures. They check:

- V1 and V2 BNB/USDT execution through one router, including a V1 swap
  with a recipient balance check during both a V2 lane pause and a global
  V2 pause. Separate tests mock V1 pause and stale prices to check that
  the router excludes V1 while V2 remains available.
- Exact-input and exact-output in both directions across BNB, BTCB, and
  NVDAB, including recipient balances, quote parity, and swap events.
- Native BNB and WBNB conversion, exact-output refunds, ERC-20 approvals,
  Permit2 settlement, and nonce reuse rejection.
- Caller-dependent pricing, shared USDT capacity across lanes, lane and
  global pause behavior, stale prices, slippage limits, and deadlines.

`AggregatorHarness.sol` is a test router. Use the same tests against your
own executor to validate its custody, settlement, and routing behavior.
The [integration guide](../../docs/diamond-v2.md) and
[trading ABI](../../abi/DiamondV2.trading.abi.json) define the adapter surface.
