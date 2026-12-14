# Diamond V2 integration guide for aggregators

Diamond V2 runs on BNB Smart Chain (chain ID `56`) at
`0x00008A130e1a6B9195c17818cACF5d9990AA1B99`. All three markets use this
address and share the USDT reserve. Pass the input and output asset addresses
to identify a market.

| Integration files | Purpose |
| --- | --- |
| [Deployment registry](../mainnet/diamond-v2.json) | Chain ID, contract, assets, lane IDs, and the observed pause status |
| [Trading ABI](../abi/DiamondV2.trading.abi.json) | Quote and swap selectors, status getters, errors, and event topics |
| [RPC quickstart](../examples/diamond-v2-rpc/README.md) | Run a quote or swap simulation with Node.js and Viem |
| [Foundry tests](../examples/diamond-v2-foundry/README.md) | Run V1 and V2 through one test router on a BSC fork |

**Deployment status.** At BSC block `139305818` on 14 December 2026, the
contract and all three lanes were paused. `latestUpdateBlock(asset)` was zero
on each lane. The shared reserve held 1,000 USDT. Read `paused()` and
`lanePaused(asset)` at runtime before routing orders. Fresh raw quotes can
remain nonzero during a global pause even though swaps revert. Treat either
pause flag or a zero quote as unavailable.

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
  existing single-pair adapter. Use a separate source identifier, such as
  `lunarbase-diamond-v2`, and keep an independent enable flag for each
  Diamond lane. The single-pair adapter continues to discover its pairs
  with `X()` and `Y()`.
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
- Simulate the full route from its actual sender to verify caller-dependent
  pricing, token transfers, allowances, native value, and the final recipient.
  Ship the Diamond adapter with the lanes disabled. The operator needs to
  configure each lane's pricing curve, publish fresh prices, fund the base
  assets and shared USDT reserve, and clear the global and lane pauses.
  Make each lane eligible when it returns an executable quote and the router
  simulation satisfies the trade limits.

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

The [RPC quickstart](../examples/diamond-v2-rpc/README.md) contains a runnable
quote and simulation command. The snippets below use Viem 2.x and run from
the repository root with
`BSC_RPC_URL` and `DIAMOND_CALLER` set. Use the immediate caller that the pool
will see, including the router address if the router executes the swap.
Set `DIAMOND_ASSET` to `BNB`, `BTCB`, or `NVDAB`.

The amount is the first argument to both quote functions. BID quotes the
base asset into USDT. ASK quotes USDT into the base asset. Quote amounts
and limits use raw token units.

~~~js
import { readFileSync } from 'node:fs';
import { createPublicClient, formatUnits, getAddress, http, parseUnits } from 'viem';
import { bsc } from 'viem/chains';

const readJson = (path) => JSON.parse(readFileSync(path, 'utf8'));
const deployment = readJson('./mainnet/diamond-v2.json');
const abi = readJson('./abi/DiamondV2.trading.abi.json');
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

async function readStatus(blockNumber) {
  const request = { ...contract, blockNumber };
  const [paused, lanePaused, latestUpdateBlock] = await Promise.all([
    publicClient.readContract({ ...request, functionName: 'paused' }),
    publicClient.readContract({ ...request, functionName: 'lanePaused', args: [base.address] }),
    publicClient.readContract({ ...request, functionName: 'latestUpdateBlock', args: [base.address] }),
  ]);
  return { paused: paused || lanePaused, latestUpdateBlock };
}

const blockNumber = await publicClient.getBlockNumber();
const status = await readStatus(blockNumber);
if (status.paused || status.latestUpdateBlock === 0n) {
  console.log({ market: market.symbol, status: status.paused ? 'paused' : 'awaiting initial price' });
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

The examples below reuse the setup above. They check the pause before
quoting and simulate the transaction with the caller, limit, recipient, and
deadline that will be used for execution.

~~~js
async function readyBlock() {
  const block = await publicClient.getBlock();
  const status = await readStatus(block.number);
  if (status.paused) throw new Error('Diamond V2 market is paused');
  if (status.latestUpdateBlock === 0n) throw new Error('Diamond V2 market has no initial price');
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
    ...contract, functionName: 'swapExactIn',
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
  const amountOut = parseUnits('0.01', base.decimals);
  const amountIn = await publicClient.readContract({
    ...contract, blockNumber: block.number, functionName: 'quoteExactOut',
    args: [amountOut, cash.address, base.address],
  });
  if (amountIn === 0n) throw new Error('Exact-output quote unavailable');
  const amountInMaximum = (amountIn * 10_050n + 9_999n) / 10_000n;

  return publicClient.simulateContract({
    ...contract, functionName: 'swapExactOut',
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
rounds down, and the exact-output maximum rounds up. After a successful
simulation, submit its `request` with a BSC wallet client for the same
account when the user confirms the trade.

## Events and reserves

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
