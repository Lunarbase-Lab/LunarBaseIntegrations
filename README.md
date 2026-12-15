# LunarBase PropAMM Integration

**Keep your V1 integration when adding V2.** Both versions list BNB/USDT
on BNB Smart Chain. Register them as separate liquidity sources and check
each source independently before routing.

| Version | Deployment | Markets | Integration files |
| --- | --- | --- | --- |
| [V1 · Single-pair pools](#v1-single-pair-pools) | One proxy per pair | Base ETH/USDC and BSC BNB/USDT | [Registry](mainnet/addresses.json) · [Trading ABI](abi/Pool.trading.abi.json) · [Off-chain math](docs/offchain-integration.md) |
| [V2 · Diamond](#v2-diamond) | One BSC contract with a shared USDT reserve | BNB/USDT, BTCB/USDT and NVDAB/USDT | [Registry](mainnet/diamond-v2.json) · [Trading ABI](abi/DiamondV2.trading.abi.json) · [Aggregator guide](docs/diamond-v2.md) |

<a id="diamond-v2-on-bnb-smart-chain"></a>

## V2 Diamond

Use the [V2 guide](docs/diamond-v2.md) to register each lane, then try the
[RPC quickstart](examples/diamond-v2-rpc/README.md) and
[Foundry fork tests](examples/diamond-v2-foundry/README.md).

For off-chain quotes, install
[Rust `lunarbase-v2-math`](https://crates.io/crates/lunarbase-v2-math) or
[TypeScript `@lunarbase-gg/v2-math`](https://www.npmjs.com/package/@lunarbase-gg/v2-math).
Both ship with a [direct-pair example and snapshot reader](docs/diamond-v2.md#diamond-v2-math-packages).

Keep each V2 lane disabled until it passes the [routing checks](docs/diamond-v2.md#routing-checks).
V2 uses `0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE` for native BNB.
V1 uses `address(0)`.

<a id="pools"></a>
<a id="single-pair-pools"></a>

## V1 Single-pair pools

The single-pair pools use an operator-published Q64.96 anchor, directional
fees and immediate amount-dependent punishment. See the
[`lunarbase-pmm-math` 0.4.1 API](docs/offchain-integration.md).

| Network | Chain ID | Pair (X / Y) | Pool proxy |
| --- | --- | --- | --- |
| Base | `8453` | native ETH / USDC | `0x0000eFC4ec03a7c47D3a38A9Be7Ff1d52dD01b99` |
| BNB Smart Chain | `56` | native BNB / USDT | `0x00007904d186680C709519e71f4Dc3e2DF8f1b99` |

Call the proxy. Both pools use `address(0)` as token X; wrapped native tokens are different assets. Base USDC has 6 decimals, while BNB Chain USDT has 18. Read `X()` and `Y()` on the intended chain and preserve that order when interpreting prices and fees.

[mainnet/addresses.json](mainnet/addresses.json) records the pool proxies, implementation addresses, tokens and decimals. Older mainnet and testnet records remain historical references; they do not establish compatibility with this integration.

<a id="abi"></a>

### V1 ABI

Use [abi/Pool.trading.abi.json](abi/Pool.trading.abi.json) for the documented quote/swap surface and trading-state/event decoding. [abi/Pool.abi.json](abi/Pool.abi.json) is the complete Pool application ABI. Neither includes UUPS administration methods.

<a id="integration-path"></a>
<a id="single-pair-integration-path"></a>

### V1 integration path

1. Select chain and Pool proxy from the registry, then read a coherent state snapshot and the actual caller's fee policy.
2. Quote using the Pool with `eth_call.from` set to the execution caller, or use `lunarbase-pmm-math` with inputs from that snapshot.
3. Execute the appropriate native, direct-allowance or Permit2 entrypoint with `amountOutMinimum` and a deadline.
4. Refresh state after successful swaps and operator updates. A swap changes directional fees and reserves; a quote does not.

<a id="documentation"></a>
<a id="single-pair-documentation"></a>

### V1 documentation

| Guide | Content |
| --- | --- |
| [Overview](docs/overview.md) | Trading model and runtime dependencies |
| [Price discovery](docs/price-discovery.md) | Exact rounding, punishment, fees and caller multiplier |
| [Off-chain integration](docs/offchain-integration.md) | Rust/Go/Node APIs, snapshots, sequential simulation and order books |
| [Settlement](docs/settlement.md) | Native, allowance and Permit2 swaps |
| [Errors and events](docs/errors-and-events.md) | Trading reverts and cache invalidation |
| [Hosted API](docs/api.md) | Routes, authentication and quote limitations |
| [API examples](docs/api-examples.md) | Base ETH/USDC quote examples |
| [Security](docs/security.md) | Execution and operational assumptions |

<a id="quote-semantics"></a>
<a id="single-pair-quote-semantics"></a>

### V1 quote semantics

`feeBidX24` applies to X -> Y and `feeAskX24` to Y -> X. Each quote includes the current input's punishment. A successful swap persists the increased directional fee; an operator update replaces the pricing epoch. Caller multiplication applies after the base fee's integer rounding. The Q24 sentinel `0xffffff` means conceptual 100%.

Read-only quotes can be positive while swaps are paused and do not check every settlement condition. Preserve slippage protection and simulate the actual call. The hosted REST backend currently quotes with multiplier one; its result can differ from a non-whitelisted caller's on-chain quote.
