#!/usr/bin/env node
// tools/pass-check.mjs: read a wallet's Platomus pass straight from Elysium. No dependencies, no keys, read only.
//
//   node tools/pass-check.mjs 0xYourWallet
//
// Calls PlatomusPass.passUntil(wallet) and PlatomusPass.state() on the public Elysium RPC and prints when the pass
// ends (UTC), plus the pass terms: its length, whether the HYPE path is open, and the burn.
const RPC = process.env.ELYSIUM_RPC || 'https://rpc.elysium.kinetiq.xyz';
const PASS = '0xb61a09a850b4B7a01203ffb8d0e2799314aFf1E0';
const wallet = (process.argv[2] || '').trim();
if (!/^0x[0-9a-fA-F]{40}$/.test(wallet)) {
  console.log('usage: node tools/pass-check.mjs 0xYourWallet');
  process.exit(1);
}

const call = async (data) => {
  const r = await fetch(RPC, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_call', params: [{ to: PASS, data }, 'latest'] }),
  });
  const j = await r.json();
  if (j.error) throw new Error(j.error.message);
  return j.result.slice(2);
};
const word = (hex, i) => BigInt('0x' + hex.slice(i * 64, i * 64 + 64));

const until = Number(word(await call('0xf00b36c7' + wallet.slice(2).toLowerCase().padStart(64, '0')), 0)); // passUntil(address)
const st = await call('0xc19d93fb'); // state()
const token = '0x' + st.slice(24, 64);
const burn = word(st, 1), fee = word(st, 2), hypeOpen = word(st, 3) === 1n, paused = word(st, 4) === 1n;
const length = Number(word(st, 5));

const now = Math.floor(Date.now() / 1000);
const fmt = (s) => new Date(s * 1000).toISOString().replace('T', ' ').slice(0, 16) + ' UTC';
console.log(`wallet      ${wallet}`);
console.log(until > now ? `pass        live until ${fmt(until)} (${((until - now) / 3600).toFixed(1)} h left)` : until ? `pass        ended ${fmt(until)}` : 'pass        never bought');
console.log(`length      ${length / 3600} hours${paused ? ' (pass paused)' : ''}`);
console.log(`hype path   ${hypeOpen ? `open, ${Number(fee) / 1e18} HYPE` : 'closed by the owner'}`);
console.log(/^0x0+$/.test(token) ? 'burn path   opens when the PLATOMUS token is set' : `burn path   ${burn} base units of ${token}`);
