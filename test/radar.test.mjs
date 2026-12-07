// The radar: radar/radar.js, what builds platomus.com/radar, /ix/radar and /radar.xml.
// No network: decoding is checked against the shape of real Elysium logs (topics and data laid out
// as the node returns them), and the walk against a fake node that refuses wide answers the way
// the public Elysium node does.   node --test
import test from 'node:test';
import assert from 'node:assert/strict';
import * as RADAR from '../radar/radar.js';
import { ADDR } from '../radar/lib/chain.js';
import { encodeParams } from '../radar/lib/abi.js';

const ZERO_WORD = '0x' + '0'.repeat(64);
const word = (h) => '0x' + String(h).replace(/^0x/, '').toLowerCase().padStart(64, '0');

function v4Log({ block, id, c0, c1, fee = 0x800000, spacing = 200, hooks = RADAR.MONTRA_HOOK, idx = 0, ts = 1796576781 }) {
  return {
    address: ADDR.v4PoolManager.toLowerCase(),
    topics: [RADAR.TOPIC.initialize, word(id), word(c0), word(c1)],
    data: encodeParams(['uint24', 'int24', 'address', 'uint160', 'int24'], [fee, spacing, hooks, 2n ** 96n, 0]),
    blockNumber: '0x' + block.toString(16),
    blockTimestamp: '0x' + ts.toString(16),
    transactionHash: word('0xabc' + block.toString(16)),
    logIndex: '0x' + idx.toString(16),
  };
}

function v3Log({ block, t0, t1, fee = 3000, spacing = 60, pool, idx = 0 }) {
  return {
    address: ADDR.uniV3Factory.toLowerCase(),
    topics: [RADAR.TOPIC.poolCreated, word(t0), word(t1), word(fee.toString(16))],
    data: encodeParams(['int24', 'address'], [spacing, pool]),
    blockNumber: '0x' + block.toString(16),
    blockTimestamp: '0x' + (1796500000 + block).toString(16),
    transactionHash: word('0xdef' + block.toString(16)),
    logIndex: '0x' + idx.toString(16),
  };
}

test('radar: v3 PoolCreated and v4 Initialize decode into one row shape, token side by address', () => {
  const coin = '0x6ed75a1af45e53a1261040e226d0fa78ac0eeb5b';
  const v4 = RADAR.fromV4Log(v4Log({ block: 18638896, id: '0x5e5a5ced2bf7e15b7c1b2f2f4ea19630858b56f90426a76124e3caf3d4ee7e95', c0: ZERO_WORD, c1: coin }));
  assert.equal(v4.version, 'v4');
  assert.equal(v4.token, coin, 'the coin, not native HYPE, is the token');
  assert.equal(v4.pair, '0x0000000000000000000000000000000000000000', 'native HYPE is the pair');
  assert.equal(v4.hooks, RADAR.MONTRA_HOOK);
  assert.equal(v4.ts, 1796576781, 'time from the log itself, no block read');
  assert.equal(RADAR.venueOf(v4).label, 'v4 dynamic fee', 'the dynamic fee flag is not a fee tier');
  assert.equal(RADAR.venueOf(v4).hook, 'Montra hook');

  const pool = '0x7b623bc1b5f160b939fa5fcc7878e5d891569435';
  const v3 = RADAR.fromV3Log(v3Log({ block: 18592486, t0: '0x71137192861a5edcb788a5afda77de63a8dd2c20', t1: ADDR.whype, fee: 100, spacing: 1, pool }));
  assert.equal(v3.id, pool, 'a v3 row is keyed by its pool address');
  assert.equal(v3.token, '0x71137192861a5edcb788a5afda77de63a8dd2c20');
  assert.equal(v3.pair, ADDR.whype.toLowerCase());
  assert.equal(RADAR.venueOf(v3).label, 'v3 0.01%');
  assert.equal(RADAR.venueOf({ ...v3, fee: 3000 }).label, 'v3 0.3%');
  assert.equal(RADAR.venueOf({ ...v4, fee: 0, hooks: null }).label, 'v4 0%', 'a zero fee v4 pool is 0%, not n/a');
  assert.equal(RADAR.venueOf({ ...v4, hooks: null }).hooked, false, 'a v4 pool without a hook says so');

  assert.equal(RADAR.fromV3Log(v4Log({ block: 1, id: '0x1', c0: ZERO_WORD, c1: coin })), null, 'a v4 log is not a v3 row');
  // A copycat that calls itself USDC is still a token: sides are by address only.
  const fake = '0x1111111111111111111111111111111111111111';
  assert.equal(RADAR.sides(fake, ADDR.usdc).token, fake);
});

test('radar: the deployer tag is the exposure rule over the deploy transaction', () => {
  assert.equal(RADAR.exposureOfSender({ from: '0xabc', nonce: 0 }).state, 'exposed', 'sending exposes the key');
  assert.equal(RADAR.exposureOfSender({ from: '0xabc', nonce: 0 }).nonce, 1, 'nonce 0 means this was its first transaction');
  assert.equal(RADAR.exposureOfSender({ from: '0xabc', nonce: 1869 }).nonce, 1870);
  assert.equal(RADAR.exposureOfSender(null), null, 'an unread transaction is n/a, never hidden');
  assert.equal(RADAR.exposureOfSender({ from: '0xabc', nonce: null }), null);
});

test('radar: /radar.xml is RSS 2.0, escapes deployer typed names, and says n/a for unread cells', () => {
  const row = {
    id: '0xabc1',
    version: 'v4',
    block: 19240822,
    ts: 1796644955,
    tx: '0xdead',
    token: { address: '0x7a3fcf986e9b2fdf42b0aeb551f19c1f94236614', name: 'A<b>&"c"\u0001', symbol: 'X&Y' },
    pair: { address: ZERO_WORD, name: 'Hyperliquid', symbol: 'HYPE' },
    venue: { label: 'v4 dynamic fee', hooked: true, hook: 'Montra hook' },
    deployer: '0x5069b67675f8030fbc12c19288accd17c4f2c4ab',
    exposure: { state: 'exposed', nonce: 1 },
    liquidity: null,
    platomus: null,
  };
  const xml = RADAR.feedXml({ ok: true, head: 19240830, generatedAt: 1796644963, rows: [row] }, { origin: 'https://platomus.com' });
  assert.ok(xml.startsWith('<?xml version="1.0" encoding="UTF-8"?>\n<rss version="2.0"'), 'an RSS 2.0 document');
  assert.ok(xml.includes('<title>X&amp;Y / HYPE opened, v4 dynamic fee, Montra hook</title>'), 'the title, escaped');
  assert.ok(xml.includes('A&lt;b&gt;&amp;&quot;c&quot; ('), 'a name is escaped and control characters dropped');
  assert.ok(!xml.includes('\u0001'), 'no control character reaches the XML');
  assert.ok(xml.includes('<link>https://platomus.com/pools/0x7a3fcf986e9b2fdf42b0aeb551f19c1f94236614</link>'), 'links the token page');
  assert.ok(xml.includes('<guid isPermaLink="false">elysium-pool-0xabc1</guid>'), 'keyed by the pool id');
  assert.ok(xml.includes('2026-12-07 12:02:35 UTC'), 'the block time in UTC');
  assert.ok(xml.includes('its first transaction on Elysium'), 'tx 1 is said in words');
  assert.ok(xml.includes('Liquidity: n/a (not read yet).'), 'an unread cell is n/a');
  const two = RADAR.feedLines({ ...row, exposure: { state: 'exposed', nonce: 1943 }, liquidity: { inRange: false } });
  assert.ok(two.some((l) => l.includes('transaction number 1,943')), 'a long history deployer');
  assert.ok(two.includes('Liquidity in range: no.'));
  assert.ok(RADAR.feedXml({ ok: true, rows: [] }, { only: 'v3' }).includes(RADAR.FEED_TITLES.v3), 'filtered feeds say so in the title');
});

test('radar: the walk pages backwards, halves a window the node refuses, and is newest first', async () => {
  const coin = (n) => '0x' + n.toString(16).padStart(40, '0');
  const logs = [];
  for (let b = 1000; b <= 20000; b += 500) logs.push(v4Log({ block: b, id: '0x' + b.toString(16), c0: ZERO_WORD, c1: coin(b) }));
  logs.push(v3Log({ block: 19990, t0: coin(7), t1: ADDR.whype, pool: coin(99), idx: 3 }));
  const asked = [];
  RADAR.__setRpcForTests(async (calls) =>
    calls.map((c) => {
      if (c.method !== 'eth_getLogs') return { error: { message: 'unexpected ' + c.method } };
      const f = c.params[0];
      const from = Number(f.fromBlock);
      const to = Number(f.toBlock);
      asked.push(to - from + 1);
      assert.ok(!f.topics.some(Array.isArray), 'no OR of topics reaches the node');
      const hit = logs.filter((l) => l.address === f.address.toLowerCase() && l.topics[0] === f.topics[0] && Number(l.blockNumber) >= from && Number(l.blockNumber) <= to);
      // The public node answers -32005 past its log cap; this fake caps at 4 logs.
      if (hit.length > 4) return { error: { code: -32005, message: 'logs count limit exceeded (10000) consider refine/narrow down your query' } };
      return { result: hit };
    }),
  );
  try {
    const w = await RADAR.walkBack(20000, 6);
    assert.equal(w.rows.length, 6, 'stops once it holds enough');
    assert.equal(w.rows[0].block, 20000, 'newest first');
    assert.equal(w.rows[1].block, 19990, 'v3 and v4 interleave by block');
    assert.ok(w.rows.every((r, i) => i === 0 || w.rows[i - 1].block >= r.block), 'ordered');
    assert.ok(w.hasMore, 'older blocks remain');
    assert.ok(asked.some((n) => n < 4000), 'a refused window was split');
  } finally {
    RADAR.__setRpcForTests(null);
  }
});

test('radar: a pool is priced from its own sqrt price with decimals on both sides', () => {
  const one = 2n ** 96n;
  assert.ok(Math.abs(RADAR.price0In1(one, 18, 18) - 1) < 1e-12, 'sqrt 1 is price 1');
  assert.ok(Math.abs(RADAR.price0In1(2n * one, 18, 18) - 4) < 1e-12, 'sqrt 2 is price 4');
  assert.ok(Math.abs(RADAR.price0In1(one, 18, 6) - 1e12) / 1e12 < 1e-9, 'decimals shift the price');
  assert.equal(RADAR.price0In1(0n, 18, 18), null, 'an uninitialised pool has no price');
});

test('radar: a whole build over a fake node fills every cell from its own read', async () => {
  const coin = '0x' + 'c0'.repeat(20);
  const deployer = '0x' + 'de'.repeat(20);
  const log = v4Log({ block: 500, id: '0x' + '77'.repeat(32), c0: ZERO_WORD, c1: coin, hooks: '0x' + '00'.repeat(20), fee: 3000 });
  const str = (s) => encodeParams(['string'], [s]);
  RADAR.__setRpcForTests(async (calls) =>
    calls.map((c) => {
      if (c.method === 'eth_blockNumber') return { result: '0x1f4' };
      if (c.method === 'eth_getLogs') {
        const f = c.params[0];
        return { result: f.address.toLowerCase() === ADDR.v4PoolManager.toLowerCase() && Number(f.fromBlock) <= 500 && Number(f.toBlock) >= 500 ? [log] : [] };
      }
      if (c.method === 'eth_getTransactionByHash') return { result: { from: deployer, nonce: '0x0' } };
      if (c.method === 'eth_call') {
        const data = c.params[0].data;
        if (data.startsWith('0x06fdde03')) return { result: str('Sample Coin') };
        if (data.startsWith('0x95d89b41')) return { result: str('SAMPLE') };
        if (data.startsWith('0xfa6793d5')) return { result: word('1') }; // StateView.getLiquidity
        return { result: word('0') };
      }
      return { error: { message: 'unexpected ' + c.method } };
    }),
  );
  try {
    const out = await RADAR.build();
    assert.equal(out.ok, true);
    assert.equal(out.head, 500);
    assert.equal(out.rows.length, 1);
    const r = out.rows[0];
    assert.equal(r.token.symbol, 'SAMPLE');
    assert.equal(r.token.name, 'Sample Coin');
    assert.equal(r.pair.symbol, 'HYPE');
    assert.equal(r.venue.label, 'v4 0.3%');
    assert.equal(r.venue.hooked, false);
    assert.equal(r.deployer, deployer);
    assert.deepEqual(r.exposure, { state: 'exposed', nonce: 1 });
    assert.equal(r.liquidity.inRange, true);
    assert.equal(r.platomus, false, 'indexOfCoin 0: not a PlatomusLaunch coin');
  } finally {
    RADAR.__setRpcForTests(null);
  }
});
