import { readFileSync } from 'node:fs';
import { createPublicClient, formatUnits, getAddress, http, parseUnits } from 'viem';
import { bsc } from 'viem/chains';

const usage = 'npm run diamond -- <BNB|BTCB|NVDAB> <sell|buy> <exact-in|exact-out> <amount> [quote|simulate]';

const readJson = (path) => JSON.parse(readFileSync(new URL(path, import.meta.url), 'utf8'));
const deployment = readJson('../../mainnet/diamond-v2.json');
const abi = readJson('../../abi/DiamondV2.trading.abi.json');

function output(result) {
  console.log(JSON.stringify(result, (_, value) => typeof value === 'bigint' ? value.toString() : value, 2));
}

async function main([symbol, side, mode, amount, action = 'quote']) {
  if (symbol === '--help') {
    console.log(usage);
    return;
  }

  const market = deployment.pairs.find(({ asset }) => asset.symbol === symbol);
  if (!market || !['sell', 'buy'].includes(side) || !['exact-in', 'exact-out'].includes(mode)
      || !['quote', 'simulate'].includes(action)) {
    throw new Error(usage);
  }

  const rpc = process.env.BSC_RPC_URL;
  const caller = process.env.DIAMOND_CALLER;
  if (!rpc || !caller) throw new Error('Set BSC_RPC_URL and DIAMOND_CALLER');

  const { asset } = market;
  const [input, outputAsset] = side === 'sell' ? [asset, deployment.cash] : [deployment.cash, asset];
  const exactIn = mode === 'exact-in';
  const specified = exactIn ? input : outputAsset;
  const quoted = exactIn ? outputAsset : input;
  const decimal = new RegExp('^[0-9]+(?:\\.[0-9]{1,' + specified.decimals + '})?$');
  if (!decimal.test(amount ?? '')) throw new Error('Enter an amount in ' + specified.symbol + ' units');
  const rawAmount = parseUnits(amount, specified.decimals);
  if (rawAmount <= 0n || rawAmount >= 2n ** 256n) throw new Error('Amount is outside the supported range');

  const client = createPublicClient({ chain: bsc, transport: http(rpc) });
  const account = getAddress(caller);
  const contract = { address: deployment.address, abi, account };
  const chainId = await client.getChainId();
  if (chainId !== deployment.chainId) throw new Error('BSC_RPC_URL must serve BNB Smart Chain');

  const { number: blockNumber, timestamp } = await client.getBlock();
  const atBlock = { ...contract, blockNumber };
  const [paused, lanePaused, lastUpdate, laneId] = await Promise.all([
    client.readContract({ ...atBlock, functionName: 'paused' }),
    client.readContract({ ...atBlock, functionName: 'lanePaused', args: [asset.address] }),
    client.readContract({ ...atBlock, functionName: 'latestUpdateBlock', args: [asset.address] }),
    client.readContract({ ...atBlock, functionName: 'laneId', args: [asset.address] }),
  ]);
  if (laneId !== BigInt(market.laneId)) throw new Error('The contract returned a different lane ID');

  const state = { chainId, blockNumber, market: market.symbol, laneId, paused, lanePaused, lastUpdate };
  if (paused || lanePaused || lastUpdate === 0n) {
    output({ ...state, status: paused || lanePaused ? 'paused' : 'awaiting_initial_price' });
    return;
  }

  const quote = await client.readContract({
    ...atBlock,
    functionName: exactIn ? 'quoteExactIn' : 'quoteExactOut',
    args: [rawAmount, input.address, outputAsset.address],
  });
  if (quote === 0n) {
    output({ ...state, status: 'quote_unavailable' });
    return;
  }

  const result = {
    ...state,
    side,
    mode,
    specifiedAmount: { asset: specified.symbol, raw: rawAmount, units: amount },
    quotedAmount: { asset: quoted.symbol, raw: quote, units: formatUnits(quote, quoted.decimals) },
  };
  if (action === 'quote') {
    output({ ...result, status: 'quoted' });
    return;
  }

  const amountOutMinimum = quote * 9_950n / 10_000n;
  const amountInMaximum = (quote * 10_050n + 9_999n) / 10_000n;
  if (exactIn && amountOutMinimum === 0n) throw new Error('Amount is too small for a positive minimum output');
  const order = {
    assetIn: input.address,
    assetOut: outputAsset.address,
    recipient: account,
    deadline: timestamp + 120n,
    ...(exactIn ? { amountIn: rawAmount, amountOutMinimum } : { amountOut: rawAmount, amountInMaximum }),
  };
  const value = input.native ? (exactIn ? rawAmount : amountInMaximum) : 0n;
  const simulated = await client.simulateContract({
    ...contract,
    functionName: exactIn ? 'swapExactIn' : 'swapExactOut',
    args: [order],
    value,
  });
  output({ ...result, status: 'simulated', order, value, simulatedAmount: simulated.result });
}

main(process.argv.slice(2)).catch((error) => {
  console.error(error.shortMessage ?? error.message);
  process.exitCode = 1;
});
