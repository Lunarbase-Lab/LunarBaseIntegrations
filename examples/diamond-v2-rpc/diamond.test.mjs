import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { once } from 'node:events';
import { readFileSync } from 'node:fs';
import { createServer } from 'node:http';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { promisify } from 'node:util';
import { decodeFunctionData, encodeFunctionResult } from 'viem';

const readJson = (path) => JSON.parse(readFileSync(new URL(path, import.meta.url), 'utf8'));
const abi = readJson('../../abi/DiamondV2.trading.abi.json');
const deployment = readJson('../../mainnet/diamond-v2.json');
const cli = fileURLToPath(new URL('./diamond.mjs', import.meta.url));
const block = '0x100';

test('status, quote and swap simulation use the same block', async (t) => {
  const calls = [];
  const server = createServer(async (req, res) => {
    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    const { method, params, id } = JSON.parse(Buffer.concat(chunks));
    let result;
    if (method === 'eth_chainId') result = '0x38';
    if (method === 'eth_getBlockByNumber') result = { number: block, timestamp: '0x1234', transactions: [] };
    if (method === 'eth_call') {
      const [{ data }, tag] = params;
      const { functionName, args } = decodeFunctionData({ abi, data });
      calls.push({ functionName, tag });
      const lane = deployment.pairs.find(({ asset }) => asset.address === args?.[0]);
      const state = { paused: false, lanePaused: false, latestUpdateBlock: 256n, laneId: lane?.laneId };
      result = encodeFunctionResult({ abi, functionName, result: state[functionName] ?? 10n ** 18n });
    }
    res.setHeader('Content-Type', 'application/json');
    res.end(JSON.stringify({ jsonrpc: '2.0', id, result }));
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => server.close());
  const env = {
    ...process.env,
    BSC_RPC_URL: 'http://127.0.0.1:' + server.address().port,
    DIAMOND_CALLER: '0x000000000000000000000000000000000000dEaD',
  };

  for (const { asset } of deployment.pairs) {
    for (const side of ['buy', 'sell']) {
      for (const [mode, suffix] of [['exact-in', 'In'], ['exact-out', 'Out']]) {
        calls.length = 0;
        const args = [cli, asset.symbol, side, mode, '0.1', 'simulate'];
        const { stdout } = await promisify(execFile)(process.execPath, args, { env, timeout: 10000 });
        const response = JSON.parse(stdout);
        assert.equal(response.status, 'simulated');
        assert.equal(BigInt(response.blockNumber), BigInt(block));
        assert.deepEqual(calls.slice(-2).map(({ functionName }) => functionName),
          ['quoteExact' + suffix, 'swapExact' + suffix]);
        for (const { functionName, tag } of calls) assert.equal(tag, block, functionName);
      }
    }
  }
});
