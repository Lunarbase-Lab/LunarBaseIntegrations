# Diamond V2 RPC quickstart

From this directory, using Node.js 20 or newer:

```sh
npm ci
export BSC_RPC_URL='https://bsc-rpc.publicnode.com'
export DIAMOND_CALLER='0x000000000000000000000000000000000000dEaD'
npm run diamond -- BNB sell exact-in 0.01
npm run diamond -- BTCB buy exact-out 0.0001
```

The example caller is suitable for a public quote check. Use the immediate
execution caller for integration testing, including the router when it
calls the Diamond. The amount is in decimal units of the input token for
exact input, or the output token for exact output. For example,
`BNB buy exact-in 10` spends 10 USDT and `BNB sell exact-out 10` targets
10 USDT on output.

Add `simulate` as the last argument to run an `eth_call` of a direct swap
with 50 bps of slippage and a two-minute deadline. The caller needs the
required balance and allowance. The script checks both pause flags and
reports unavailable markets before simulating. It sends only read-only RPC
requests.

Use the [Diamond V2 integration guide](../../docs/diamond-v2.md) for
router execution, activation, event indexing, and the Foundry tests.
