// tools/exposure-check.mjs: is an address's public key on Elysium yet? The same rule as platomus.com/quantum.
//   node tools/exposure-check.mjs 0xAddress [0xAddress ...]
// Two reads per address through the public Elysium RPC, no keys needed:
//   exposed   nonce above 0: the address has signed, so its secp256k1 public key is on chain for good
//   hidden    nonce 0 and no code: only a hash of the key is known so far
//   contract  code that is not an EIP-7702 delegation (contracts do not sign)
// An EIP-7702 account (code 0xef0100 + address) still signs with its key, so it is classed by its nonce.
const RPC = process.env.ELYSIUM_RPC || 'https://rpc.elysium.kinetiq.xyz';
const addrs = process.argv.slice(2);
if (!addrs.length || addrs.some((a) => !/^0x[0-9a-fA-F]{40}$/.test(a))) {
  console.error('usage: node tools/exposure-check.mjs 0xAddress [0xAddress ...]');
  process.exit(1);
}
const calls = addrs.flatMap((a, i) => [
  { jsonrpc: '2.0', id: 2 * i, method: 'eth_getTransactionCount', params: [a, 'latest'] },
  { jsonrpc: '2.0', id: 2 * i + 1, method: 'eth_getCode', params: [a, 'latest'] },
]);
const res = await fetch(RPC, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify(calls) });
const out = await res.json();
const by = Object.fromEntries((Array.isArray(out) ? out : [out]).map((r) => [r.id, r]));
for (const [i, a] of addrs.entries()) {
  const n = by[2 * i], c = by[2 * i + 1];
  if (!n || n.error || !c || c.error) { console.log(`${a}  unreadable, try again`); continue; }
  const nonce = Number(BigInt(n.result));
  const code = String(c.result || '0x').toLowerCase();
  const delegated = /^0xef0100[0-9a-f]{40}$/.test(code);
  const state = code !== '0x' && !delegated ? 'contract' : nonce > 0 ? 'exposed' : 'hidden';
  console.log(`${a}  ${state.padEnd(8)}  nonce ${nonce}${delegated ? '  (EIP-7702 delegated)' : ''}`);
}
