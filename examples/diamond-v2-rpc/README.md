# Diamond V2 RPC quickstart

From this directory, using Node.js 20 or newer:

```sh
npm ci
export BSC_RPC_URL='https://bsc-rpc.publicnode.com'
export DIAMOND_CALLER='0x000000000000000000000000000000000000dEaD'
npm run diamond -- BNB sell exact-in 0.01
npm run diamond -- BTCB buy exact-out 0.0001
```

The example address is for public quotes. For direct swaps, set
`DIAMOND_CALLER` to the account that will call the Diamond.

**Router integrations.** Using a router address as `DIAMOND_CALLER` gives
a preliminary quote. In this direct `eth_call`, both `msg.sender` and
`tx.origin` are the router. In a routed trade the user or relayer originates
the transaction. If the fee multiplier exceeds one, a different origin
can change a partner's fee exemption. Simulate the full router call from
the actual transaction sender with the intended gas parameters before
routing. See [transaction fees](../../docs/diamond-v2.md#off-chain-pricing-and-transaction-fees).

The amount is in decimal units of the input token for
exact input, or the output token for exact output. For example,
`BNB buy exact-in 10` spends 10 USDT and `BNB sell exact-out 10` targets
10 USDT on output.

Add `simulate` as the last argument to run an `eth_call` of a direct swap
with 50 bps of slippage and a two-minute deadline. The caller needs the
required balance and allowance. The CLI checks both pause flags, quotes
and simulates at the same `blockNumber` shown in the output. It sends
only read-only RPC requests. Refresh the quote and simulate again on
current state before submitting a trade.

Run `npm test` to verify block selection across all three markets, both
directions and both order modes using a local mock RPC server.

Use the [Diamond V2 integration guide](../../docs/diamond-v2.md) for
router execution, activation, event indexing, and the Foundry tests.
