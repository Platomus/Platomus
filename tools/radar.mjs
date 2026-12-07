// tools/radar.mjs: the newest pools on Elysium, read from the chain with the code behind platomus.com/radar.
//   node tools/radar.mjs                  newest pools, one line each
//   node tools/radar.mjs --only=v3        Uniswap v3 pools of about the last three days
//   node tools/radar.mjs --only=platomus  pools opened by PlatomusLaunch
//   node tools/radar.mjs --rss            the same answer as RSS 2.0, as platomus.com/radar.xml serves it
//   node tools/radar.mjs --json           the raw /ix/radar answer
// Public reads only, no keys. ELYSIUM_RPC picks another node.
import { build, feedXml } from '../radar/radar.js';

const args = process.argv.slice(2);
const only = (args.find((a) => a.startsWith('--only=')) || '').slice(7) || null;
if (only && only !== 'v3' && only !== 'platomus') {
  console.error('usage: node tools/radar.mjs [--only=v3|--only=platomus] [--rss|--json]');
  process.exit(1);
}

let out;
try {
  out = await build({ only });
} catch (err) {
  console.error(`the node did not answer: ${err?.message || err}. Try again in a moment.`);
  process.exit(2);
}
if (args.includes('--json')) {
  console.log(JSON.stringify(out, null, 2));
} else if (args.includes('--rss')) {
  process.stdout.write(feedXml(out, { only }));
} else {
  const now = Math.floor(Date.now() / 1000);
  const name = (m) => m?.symbol || (m?.address ? `${m.address.slice(0, 6)}...${m.address.slice(-4)}` : 'n/a');
  console.log(`head block ${out.head}, ${out.rows.length} pools, ${out.tookMs} ms${out.complete ? '' : ' (some cells not read in time: n/a)'}`);
  for (const r of out.rows) {
    const age = r.ts ? `${Math.max(0, now - r.ts)}s ago` : 'n/a';
    const venue = `${r.venue.label}${r.venue.hook ? `, ${r.venue.hook}` : ''}`;
    const dep = r.exposure ? `deployer tx ${r.exposure.nonce}` : 'deployer n/a';
    const liq = !r.liquidity ? 'liquidity n/a'
      : r.liquidity.usd != null ? `about $${Math.round(r.liquidity.usd).toLocaleString('en-US')}`
      : r.liquidity.inRange ? 'in range' : 'none in range';
    console.log(`${String(r.block).padEnd(9)} ${age.padEnd(10)} ${`${name(r.token)} / ${name(r.pair)}`.padEnd(24)} ${venue.padEnd(30)} ${dep.padEnd(18)} ${liq}${r.platomus === true ? '  PlatomusLaunch' : ''}`);
  }
}
