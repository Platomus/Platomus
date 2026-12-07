// Sealed notes: pq/ (the X25519MLKEM768 group, the envelope, reader keys) and the vendored noble bundle.
// No network: everything here is local.   node --test
//
// The reader key derivation and the recovery code have to stay byte for byte the ones
// quantumintel.cloud uses, or one recovery code would open different keys on the two sites and
// notes sealed on one would never open on the other. The known answers below were computed from
// the RFC 10024 on Elysium code on 3 Dec 2026.
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createHash } from 'node:crypto';

// keystore.js reaches for localStorage only when a key is saved or unlocked; a Map stands in here.
const mem = new Map();
Object.defineProperty(globalThis, 'localStorage', {
  configurable: true,
  writable: true,
  value: {
    getItem: (k) => (mem.has(k) ? mem.get(k) : null),
    setItem: (k, v) => mem.set(k, String(v)),
    removeItem: (k) => mem.delete(k),
  },
});
const ks = await import('../pq/keystore.js');
const { sealText, openEnvelope, PROFILE } = await import('../pq/seal.js');
const { GROUP } = await import('../pq/hybrid.js');
const { classify } = await import('../radar/lib/exposure.js');

const sha = (u8) => createHash('sha256').update(u8).digest('hex');
const hex = (u8) => Buffer.from(u8).toString('hex');

const MASTER = Uint8Array.from({ length: 32 }, (_, i) => i);
const A1 = '0x1111111111111111111111111111111111111111';
const A2 = '0xAbCdEf0123456789aBcDeF0123456789AbCdEf01';
const KAT = {
  code: 'R10K-000G-40R4-0M30-E209-185G-R38E-1W81-24GK-2GAH-C5RR-34D1-P70X-3RFG-CC6W',
  shares: [
    [A1, 1, 'afcfc686111ccf1ff31016c8ef97a50853f6fc6a9a0783aa514bc7f9f9b573df'],
    [A1, 2, '46e429d2452e35321aee9bd06cb2c2e6f40532de055148cae11882d3c946ad90'],
    [A2, 1, '1e3defa06a99ba7a8ef301948a2b71f8f9592ac3a02edd5bbe7a75982aa341d5'],
  ],
  nobleSha256: '7430928b77b2f4f36a27325dbf65a8cf2f06369b40d38fccb5e9b7a3b2653d80',
};
// The Rfc10024 directory on Elysium, the contract a note is bound to.
const CTX = {
  chainId: 99901,
  contract: '0x254F8D3BaE3dD4f5eb229ebD415c76C82B94E11F',
  to: A1,
  from: '0x2222222222222222222222222222222222222222',
  keyVersion: 1,
};

test('vendor: the noble bundle is the one RFC 10024 on Elysium ships, and imports nothing', () => {
  const bytes = fs.readFileSync(new URL('../vendor/noble-pq.js', import.meta.url));
  assert.equal(sha(bytes), KAT.nobleSha256);
  assert.ok(bytes.length < 64 * 1024, `the bundle is ${bytes.length} bytes`);
  assert.ok(!/from\s*['"]/.test(bytes.toString('utf8')), 'no import inside the bundle');
  assert.ok(fs.existsSync(new URL('../vendor/noble.LICENSE', import.meta.url)), 'its MIT licence ships beside it');
});

test('keys: one master gives the known reader keys and recovery code', () => {
  assert.equal(ks.toRecoveryCode(MASTER), KAT.code);
  for (const [a, v, want] of KAT.shares) assert.equal(sha(ks.readerKey(MASTER, a, v).share), want, `share for ${a} v${v}`);
  assert.equal(hex(ks.readerKey(MASTER, A2, 1).share), hex(ks.readerKey(MASTER, A2.toLowerCase(), 1).share), 'the address is case blind');
  assert.notEqual(hex(ks.readerKey(MASTER, A1, 1).share), hex(ks.readerKey(MASTER, A2, 1).share), 'two wallets get unlinkable shares');
  assert.equal(ks.readerKey(MASTER, A1, 1).share.length, GROUP.clientShareLen);
});

test('keys: the recovery code reads forgivingly and refuses a typo', () => {
  const code = ks.toRecoveryCode(MASTER);
  assert.match(code, /^R10K(-[0-9A-HJKMNP-TV-Z]{4}){14}$/);
  assert.equal(hex(ks.fromRecoveryCode(code)), hex(MASTER), 'round trip');
  assert.equal(hex(ks.fromRecoveryCode(code.toLowerCase().replace(/-/g, ' '))), hex(MASTER), 'lowercase with spaces');
  assert.equal(hex(ks.fromRecoveryCode('R10K-' + code.slice(5).replace(/0/g, 'O'))), hex(MASTER), 'the letter O for zero');
  const typo = code.slice(0, 10) + (code[10] === 'A' ? 'B' : 'A') + code.slice(11);
  assert.throws(() => ks.fromRecoveryCode(typo), (err) => err.code === 'bad_check', 'one changed character fails the check');
  assert.throws(() => ks.fromRecoveryCode('R10K-1234'), 'a short code is refused');
});

test('keys: a key locked at rest opens only with its passphrase', async () => {
  ks.forget();
  assert.ok(!ks.hasSaved());
  await ks.saveLocked(MASTER, 'correct horse battery');
  const stored = JSON.parse(globalThis.localStorage.getItem('rfc10024.reader.v1'));
  assert.equal(stored.kdf, 'PBKDF2-SHA-256');
  assert.equal(stored.rounds, 600000);
  assert.ok(!JSON.stringify(stored).includes(Buffer.from(MASTER).toString('base64')), 'the master is not stored in the clear');
  assert.equal(hex(await ks.unlock('correct horse battery')), hex(MASTER));
  await assert.rejects(ks.unlock('wrong horse battery'), (err) => err.code === 'wrong');
  await assert.rejects(ks.saveLocked(MASTER, 'short'), (err) => err.code === 'weak', 'under 8 characters is refused');
  ks.forget();
  assert.ok(!ks.hasSaved());
});

test('seal: a note round trips, and a wrong context, key or bit refuses to open', () => {
  const reader = ks.readerKey(MASTER, CTX.to, CTX.keyVersion);
  const text = 'Meet at the agora at dawn. Bring the ledger.';
  const env = sealText({ clientShare: reader.share, text, ctx: CTX });
  assert.equal(env[0], 1, 'envelope version byte');
  assert.equal(env.length, 1 + 1120 + 64 + 16, 'one 64 byte block for a short note');
  assert.equal(openEnvelope({ envelope: env, secretKey: reader.secretKey, clientShare: reader.share, ctx: CTX }), text);

  const wrong = { chainId: 1, contract: '0x0000000000000000000000000000000000000001', to: '0x3333333333333333333333333333333333333333', from: '0x4444444444444444444444444444444444444444', keyVersion: 2 };
  for (const [field, value] of Object.entries(wrong)) {
    assert.throws(
      () => openEnvelope({ envelope: env, secretKey: reader.secretKey, clientShare: reader.share, ctx: { ...CTX, [field]: value } }),
      /does not open/,
      `a wrong ${field} refuses`,
    );
  }
  const stranger = ks.readerKey(ks.createMaster(), CTX.to, CTX.keyVersion);
  assert.throws(() => openEnvelope({ envelope: env, secretKey: stranger.secretKey, clientShare: stranger.share, ctx: CTX }), 'another master cannot open it');
  for (const at of [5, 1100, 1130, env.length - 1]) {
    const bent = Uint8Array.from(env);
    bent[at] ^= 0x20;
    assert.throws(() => openEnvelope({ envelope: bent, secretKey: reader.secretKey, clientShare: reader.share, ctx: CTX }), `one flipped bit at byte ${at}`);
  }
  const v2 = ks.readerKey(MASTER, CTX.to, 2);
  assert.throws(() => openEnvelope({ envelope: env, secretKey: v2.secretKey, clientShare: v2.share, ctx: { ...CTX, keyVersion: 2 } }), 'the next key version does not open the last one');

  const lines = 'Line one\nLine two, with ünïcödé and 量子';
  const back = openEnvelope({ envelope: sealText({ clientShare: reader.share, text: lines, ctx: CTX }), secretKey: reader.secretKey, clientShare: reader.share, ctx: CTX });
  assert.equal(back, lines, 'line breaks and non ASCII text survive');
});

test('seal: note sizes grow in 64 byte blocks, stay in bounds, and the limit holds', () => {
  const reader = ks.readerKey(MASTER, CTX.to, CTX.keyVersion);
  for (const n of [1, 62, 63, 500, 1999, 2000]) {
    const env = sealText({ clientShare: reader.share, text: 'x'.repeat(n), ctx: CTX });
    assert.equal(env.length, 1 + GROUP.serverShareLen + Math.ceil((n + 2) / 64) * 64 + 16, `${n} bytes`);
    assert.ok(env.length >= PROFILE.minEnvelope && env.length <= PROFILE.maxEnvelope);
  }
  assert.equal(PROFILE.maxText, 2000);
  assert.throws(() => sealText({ clientShare: reader.share, text: 'x'.repeat(2001), ctx: CTX }), '2001 bytes is refused before sealing');
  assert.throws(() => sealText({ clientShare: reader.share, text: '', ctx: CTX }), 'an empty note is refused');
});

test('exposure: three states from the nonce and the code, and never a guess', () => {
  assert.equal(classify({ nonce: '0x0', code: '0x' })?.state, 'hidden');
  assert.equal(classify({ nonce: '0x4ee', code: '0x' })?.state, 'exposed');
  assert.equal(classify({ nonce: '0x4ee', code: '0x' })?.nonce, 1262);
  assert.equal(classify({ nonce: '0x1', code: '0x6080604052' })?.state, 'contract');
  const d = classify({ nonce: '0x4ee', code: '0xef0100000000009b1d0af20d8c6d0a44e162d11f9b8f00' });
  assert.ok(d?.state === 'exposed' && d.delegated === true, 'an EIP-7702 delegated account is classed by its nonce');
  assert.equal(classify({ nonce: '0x1', code: '0xef0100' + '00'.repeat(19) })?.state, 'contract', 'a short 0xef0100 prefix is not a delegation');
  assert.equal(classify({ nonce: null, code: '0x' }), null);
  assert.equal(classify({ nonce: '0x0', code: null }), null);
  assert.equal(classify({ nonce: 'garbage', code: '0x' }), null);
  assert.equal(classify({ nonce: '0x0', code: '0xzz' }), null);
});
