# Diamond V2 integration guide for aggregators

Diamond V2 runs on BNB Smart Chain (chain ID `56`) at
`0x00008A130e1a6B9195c17818cACF5d9990AA1B99`. All three markets use this
address and share the USDT reserve. Pass the input and output asset addresses
to identify a market.

| Integration files | Purpose |
| --- | --- |
| [Deployment registry](../mainnet/diamond-v2.json) | Chain ID, contract, assets, lane IDs, and the observed pause status |
| [Trading ABI](../abi/DiamondV2.trading.abi.json) | Quote and swap selectors, status getters, errors, and event topics |
| [Rust and TypeScript packages](#diamond-v2-math-packages) | Simulate exact-input and exact-output trades from a local snapshot |
| [RPC quickstart](../examples/diamond-v2-rpc/README.md) | Run a quote or swap simulation with Node.js and Viem |
| [Foundry tests](../examples/diamond-v2-foundry/README.md) | Run V1 and V2 through one test router on a BSC fork |

**Deployment snapshot.** At BSC block `139482440` on 15 December 2026, the
Diamond and all three lanes were paused. Prices had expired, base reserves
were zero and the shared reserve held 1,000 USDT. The registry records an
earlier observation. Run the [routing checks](#routing-checks) on live state.

| Market | Lane ID | Base asset | Decimals |
| --- | ---: | --- | ---: |
| BNB/USDT | 0 | `0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE` (native BNB) | 18 |
| BTCB/USDT | 2 | `0x7130d2A12B9BCbFAe4f2634d864A1Ee1Ce3Ead9c` | 18 |
| NVDAB/USDT | 1 | `0x02Fca66C1D1aFB4E2A7884261eB00F63598a7436` | 18 |

USDT is `0x55d398326f99059fF775485246999027B3197955` with 18 decimals.
The [deployment registry](../mainnet/diamond-v2.json) contains these values
and the block at which the pause status was observed. Call the Diamond
address with the [trading ABI](../abi/DiamondV2.trading.abi.json).

## Add Diamond V2 alongside the single-pair pools

- Register Diamond V2 as an additional liquidity source alongside the
  existing [V1 single-pair adapter](../README.md#v1-single-pair-pools).
  Use a separate source identifier, such as `lunarbase-diamond-v2`, and
  keep an independent enable flag for each Diamond lane. The V1 adapter
  continues to discover its pairs with `X()` and `Y()`.
- Key each Diamond market by chain ID, Diamond address, and lane ID. Seed
  discovery from the Diamond registry and verify the IDs with
  `laneId(asset)`. Pass the ordered assets to quote and swap calls.
  Track one shared USDT inventory across the Diamond markets and account
  for earlier legs before pricing a later leg of the same route.
- Encode the amount-first quote functions and the Diamond swap tuples. For a
  native-input leg, map your router's native token marker to the Diamond
  sentinel and use the payable swap. Wrap or unwrap WBNB at the router
  boundary when the route uses WBNB.
- Update event topics and decoders for this deployment. The public
  `lunarbase-pmm-v2-client` 0.4.1 ABI expects an earlier `SwapExecuted` topic
  and different return layouts for `lane(address)` and
  `partners(address,address)`. Use RPC quotes as the reference when
  validating an off-chain simulator against Diamond V2.
- Ship the Diamond adapter with the lanes disabled. Enable each lane
  independently once it has a configured curve, fresh price, sufficient
  liquidity and a successful simulation through your executor.

## Routing checks

Read the following state at one canonical block. Repeat the checks when the
block changes and before submitting the route.

1. **Check both pauses.** Exclude every V2 lane if `paused()` is true.
   If only `lanePaused(asset)` is true, exclude that lane. In a funded fork
   test all 12 raw quotes stayed positive during a global pause, while
   swaps reverted. V1 has its own pause state.
2. **Check the price for this lane.** `latestUpdateBlock(asset)` is the
   block of a packed update shared by two lane slots. A fresh update for
   the adjacent lane can leave this lane stale. Reject a zero update block,
   a zero price, a zero quote or a reverted quote. For off-chain pricing
   decode the lane's age, price and both bid and ask retreat values from
   the same packed word. Age `255` means unavailable. The price expires
   when `currentBlock + age > latestUpdateBlock + blockDelay(asset)`.
   Refresh both retreats even when the anchor price is unchanged.
3. **Check liquidity across the whole route.** Apply every fill, including
   fees, before quoting the next leg against the same Diamond. A BNB sale
   draws from the same USDT reserve as a subsequent BTCB sale.
4. **Simulate the full executor call.** Use the real sender, router,
   recipient, approvals, native value, gas pricing, slippage limits and
   deadline. Exclude the route if simulation fails or the resulting token
   amounts violate the limits.

### Diamond V2 math packages

Keep the V1 adapter installed. Choose the Diamond package for your runtime.

| Runtime | Package | Install |
| --- | --- | --- |
| Rust | [lunarbase-v2-math](https://crates.io/crates/lunarbase-v2-math) · [API](https://docs.rs/lunarbase-v2-math/0.1.0/lunarbase_v2_math/) | `cargo add lunarbase-v2-math@0.1.0` |
| TypeScript / Node.js (ESM and CommonJS) | [@lunarbase-gg/v2-math](https://www.npmjs.com/package/@lunarbase-gg/v2-math) | `npm install @lunarbase-gg/v2-math@0.1.0` |

1. **Read a snapshot.** Both packages include `integration/core-views.json`
   for state reads. Follow `integration/rust/main.rs` or
   `integration/typescript/watch.ts` to read the packed price and router
   membership at the same block hash. The readers expect storage version 5.
   Use the [trading ABI](../abi/DiamondV2.trading.abi.json) for RPC quotes and swaps.
2. **Quote one USDT market.** Start with `integration/direct.rs` or
   `integration/direct.ts`. For BNB/USDT, register only the BNB lane.
   USDT is the shared CASH token. BID sells BNB for USDT and ASK buys BNB
   with USDT. Pass the input amount for exact input or the requested output
   for exact output, in the corresponding token’s smallest units.
3. **Match the caller.** The lane builder defaults to a fee exemption.
   For a non-exempt caller, use `no_whitelist()` in Rust or `noWhitelist()`
   in TypeScript. Check the [fee and guard settings](#off-chain-pricing-and-transaction-fees)
   before enabling local pricing. Discard unavailable quotes and run the
   [routing checks](#routing-checks) before execution.

For a BASE-to-BASE route, register both BASE lanes in one `LBCore` and
route through USDT. Simulate fills in execution order to update the shared
reserve. The router must execute both legs on-chain.

### Off-chain pricing and transaction fees

Use the Diamond RPC quote as the reference for each direction and order
mode. The V1 math package and the earlier V2 packages at version `0.4.1`
target different contract layouts. Include the immediate caller's partner
settings for the output asset and the transaction origin's fee policy.

Check these settings before relying on local math. The [trading ABI](../abi/DiamondV2.trading.abi.json)
covers quotes and swaps. For configuration reads, use these additional Viem
ABI entries in your client.

~~~js
import { parseAbi } from 'viem';

const configAbi = parseAbi([
  'function mevTaxParams() view returns (uint64 thresholdWei, uint64 scaleWei)',
  'function pancakeGuardConfig(address asset) view returns ((address pool, address quoter, address wrappedNative, uint32 twapWindowSeconds, uint32 maxOverpayPpm, uint32 minSwapWealthPpm))',
  'function moolahGuardEnabled(address asset) view returns (bool)',
]);
~~~

| Read on the Diamond | Effect on routing |
| --- | --- |
| `mevTaxParams()` | Returns `(uint64 thresholdWei, uint64 scaleWei)`. With a nonzero scale, a priority fee above the threshold can change the quote, including for partners. |
| `pancakeGuardConfig(asset)` | A nonzero `quoter` enables the guard, which can cap output or make a quote unavailable. |
| `moolahGuardEnabled(asset)` | An enabled Moolah guard can prevent a swap. |

At block `139482440`, the MEV tax parameters were `(0, 0)` and both guards
were disabled on all three lanes. On a local fork with a 1 gwei priority
fee, enabling the tax with a zero threshold and a 100 gwei scale changed
all 12 reference quotes. The Rust and TypeScript implementations we tested
did not account for that tax. If a setting is unknown or unsupported, use
RPC and full transaction simulation with the intended gas parameters, or
skip the route.

## Verify your executor

1. Confirm the new source and the existing single-pair source can both
   quote and execute BNB/USDT when Diamond V2 is available.
2. Compare each quote with the executor's actual token balance changes on
   a BSC fork. Cover both directions and both order modes on every market
   your router supports. Check WBNB conversion and unused native value
   returned by exact-output swaps when applicable.
3. Check that a global or lane pause blocks new Diamond routes even when
   the price is fresh. Check that the second Diamond leg sees the first
   leg's effect on the shared USDT reserve.

The [Foundry example](../examples/diamond-v2-foundry/README.md) runs these
scenarios against the deployed bytecode with a test router. Substitute
your own executor to verify its routing and settlement.

## Quote through RPC

For a ready-to-run CLI, use the [RPC quickstart](../examples/diamond-v2-rpc/README.md).
To run the JavaScript below, save the quote snippet as
`examples/diamond-v2-rpc/demo.mjs` next to `diamond.mjs`. This lets Node
resolve the same Viem dependency as the CLI. From the repository root, run

~~~sh
npm ci --prefix examples/diamond-v2-rpc
export BSC_RPC_URL='https://bsc-rpc.publicnode.com'
export DIAMOND_CALLER='0x000000000000000000000000000000000000dEaD'
export DIAMOND_ASSET='BNB'
node examples/diamond-v2-rpc/demo.mjs
~~~

Choose `BNB`, `BTCB`, or `NVDAB`. The sample caller is for public quotes.
For a direct swap, use the actual caller. These examples assume the MEV
tax is disabled.

**For routed trades**, a direct call with the router as `DIAMOND_CALLER`
sets both `msg.sender` and `tx.origin` to the router. In a real transaction
the Diamond sees the router as `msg.sender` and the original sender as
`tx.origin`. When `blacklistFeeMultiplier() > 1`, the origin's blacklist
status can change a partner's fee exemption. Treat this direct quote as
preliminary. Follow the [transaction fee checks](#off-chain-pricing-and-transaction-fees)
and simulate the complete router call from the real sender.

The amount is the first argument to both quote functions. BID quotes the
base asset into USDT. ASK quotes USDT into the base asset. Quote amounts
and limits use raw token units.

~~~js
import { readFileSync } from 'node:fs';
import { createPublicClient, formatUnits, getAddress, http, parseUnits } from 'viem';
import { bsc } from 'viem/chains';

const readJson = (path) => JSON.parse(readFileSync(new URL(path, import.meta.url), 'utf8'));
const deployment = readJson('../../mainnet/diamond-v2.json');
const abi = readJson('../../abi/DiamondV2.trading.abi.json');
const symbol = process.env.DIAMOND_ASSET ?? 'BNB';
const market = deployment.pairs.find(({ asset }) => asset.symbol === symbol);
if (!market) throw new Error('Unknown Diamond V2 market');
if (!process.env.BSC_RPC_URL || !process.env.DIAMOND_CALLER) {
  throw new Error('Set BSC_RPC_URL and DIAMOND_CALLER');
}
const publicClient = createPublicClient({ chain: bsc, transport: http(process.env.BSC_RPC_URL) });
const account = getAddress(process.env.DIAMOND_CALLER);
const { asset: base } = market;
const { address, cash } = deployment;
const contract = { address, abi, account };

async function unavailableReason(blockNumber) {
  const request = { ...contract, blockNumber };
  const [paused, lanePaused, latestUpdateBlock, delay, laneId] = await Promise.all([
    publicClient.readContract({ ...request, functionName: 'paused' }),
    publicClient.readContract({ ...request, functionName: 'lanePaused', args: [base.address] }),
    publicClient.readContract({ ...request, functionName: 'latestUpdateBlock', args: [base.address] }),
    publicClient.readContract({ ...request, functionName: 'blockDelay', args: [base.address] }),
    publicClient.readContract({ ...request, functionName: 'laneId', args: [base.address] }),
  ]);
  if (laneId !== BigInt(market.laneId)) throw new Error('Unexpected Diamond lane');
  if (paused || lanePaused) return 'paused';
  if (latestUpdateBlock === 0n) return 'awaiting initial price';
  // A lane can be older than its packed update. The RPC quote checks its age.
  if (blockNumber > latestUpdateBlock + delay) return 'expired';
  return null;
}

if (await publicClient.getChainId() !== deployment.chainId) throw new Error('Wrong chain');
const blockNumber = await publicClient.getBlockNumber();
const status = await unavailableReason(blockNumber);
if (status !== null) {
  console.log({ market: market.symbol, status });
} else {
  const request = { ...contract, blockNumber };
  const [bidOut, askOut] = await Promise.all([
    publicClient.readContract({
      ...request, functionName: 'quoteExactIn',
      args: [parseUnits('0.01', base.decimals), base.address, cash.address],
    }),
    publicClient.readContract({
      ...request, functionName: 'quoteExactIn',
      args: [parseUnits('10', cash.decimals), cash.address, base.address],
    }),
  ]);
  console.log({
    market: market.symbol,
    bid: bidOut > 0n ? formatUnits(bidOut, cash.decimals) : null,
    ask: askOut > 0n ? formatUnits(askOut, base.decimals) : null,
  });
}
~~~

Here `bid` is USDT received for 0.01 units of the base asset, and `ask` is
base units received for 10 USDT. Divide output by input for the BID price
and input by output for the ASK price, after decimal conversion.

## Prepare and simulate swaps

Use the direct swap overload with a single parameter tuple. For ERC-20
input, the immediate caller grants the Diamond an allowance covering the
input or maximum input. When the router is the immediate caller, it should
collect that input from the user before calling the Diamond.

For native BNB input, use the Diamond native sentinel as `assetIn`. Send
`amountIn` as `value` for exact input and `amountInMaximum` as `value` for
exact output. In an exact-output swap the Diamond refunds unused BNB to its
caller. A router that collected the user's BNB must accept and forward that
refund. For ERC-20 inputs, send zero native value.

If calling the Diamond's Permit2 overload directly, the Permit2 owner is
the Diamond's immediate caller and the signed spender is the Diamond. An
aggregator can also collect user funds through its own Permit2 flow and
settle with the direct Diamond overload using the router's allowance.

Append the functions below to `demo.mjs`. Each function checks both
pauses and the update block, then quotes and simulates the direct swap
at that same block. For the exact-output example, the target
is 0.0001 BTCB or 0.01 units of the other base assets.

~~~js
async function readyBlock() {
  const block = await publicClient.getBlock();
  const status = await unavailableReason(block.number);
  if (status !== null) throw new Error('Diamond V2 market unavailable: ' + status);
  return block;
}

// Sell an exact amount of the base asset for USDT.
async function prepareExactInput() {
  const block = await readyBlock();
  const amountIn = parseUnits('0.01', base.decimals);
  const amountOut = await publicClient.readContract({
    ...contract, blockNumber: block.number, functionName: 'quoteExactIn',
    args: [amountIn, base.address, cash.address],
  });
  const amountOutMinimum = amountOut * 9_950n / 10_000n;
  if (amountOutMinimum === 0n) throw new Error('Exact-input quote unavailable');

  return publicClient.simulateContract({
    ...contract, blockNumber: block.number, functionName: 'swapExactIn',
    args: [{
      assetIn: base.address,
      assetOut: cash.address,
      recipient: account,
      amountIn,
      amountOutMinimum,
      deadline: block.timestamp + 120n,
    }],
    value: base.native ? amountIn : 0n,
  });
}

// Buy an exact amount of the base asset with USDT.
async function prepareExactOutput() {
  const block = await readyBlock();
  const amountOut = parseUnits(base.symbol === 'BTCB' ? '0.0001' : '0.01', base.decimals);
  const amountIn = await publicClient.readContract({
    ...contract, blockNumber: block.number, functionName: 'quoteExactOut',
    args: [amountOut, cash.address, base.address],
  });
  if (amountIn === 0n) throw new Error('Exact-output quote unavailable');
  const amountInMaximum = (amountIn * 10_050n + 9_999n) / 10_000n;

  return publicClient.simulateContract({
    ...contract, blockNumber: block.number, functionName: 'swapExactOut',
    args: [{
      assetIn: cash.address,
      assetOut: base.address,
      recipient: account,
      amountOut,
      amountInMaximum,
      deadline: block.timestamp + 120n,
    }],
    value: 0n,
  });
}
~~~

The maximum and minimum use 50 bps of slippage. The exact-input minimum
rounds down, and the exact-output maximum rounds up. Pinning the block
makes the comparison reproducible. Before submitting a user-confirmed
trade, refresh the quote and simulate the full transaction on current
state with the original user limits. Skip the route if the limits fail.

## Events and reserves

The example uses `address` and `abi` from the [RPC setup](#quote-through-rpc).
Filter by the Diamond address and the `SwapExecuted` signature before
decoding a receipt with the trading ABI. A partner swap can also emit
`PartnerFeeTaken`, which is absent from this ABI. Decoding every log
strictly can therefore fail on a successful swap. Use the fee fields on
`SwapExecuted` to account for the partner fee once.

~~~js
import { decodeEventLog, toEventSelector } from 'viem';

const swapTopic = toEventSelector(abi.find(
  (item) => item.type === 'event' && item.name === 'SwapExecuted',
));

function diamondSwaps(receipt) {
  return receipt.logs
    .filter((log) => log.address.toLowerCase() === address.toLowerCase()
      && log.topics[0] === swapTopic)
    .map(({ data, topics }) => decodeEventLog({ abi, data, topics, strict: true }).args);
}
~~~

- `SwapExecuted` indexes `router`, `assetIn`, and `assetOut`. Determine the
  market from the ordered assets. The event also carries `exactIn`,
  `amountIn`, `amountOut`, `edgeCash`, `treasuryFee`, `partnerFee`, and
  `partnerFeeRemainderAfter`.
- `Sync` identifies the lane and reports its reserve and the shared cash
  reserve. Count the shared USDT reserve once per Diamond when aggregating
  inventory.
- `LaneQuotesUpdated` emits a packed quote word keyed by a pair of lane
  slots. Its event `pairId` groups two lanes and is derived by integer
  division of `laneId(asset)` by two. Resolve the current lane ID on chain
  before assigning an update to a market.
- `PausedSet` and `LanePausedSet` are signals to refresh runtime status.
  A read of the current contract state determines whether to submit a trade.
