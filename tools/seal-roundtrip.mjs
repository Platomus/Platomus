// tools/seal-roundtrip.mjs: seal a note and open it again, locally, with the same code platomus.com/quantum runs.
// No chain, no keys of yours: a throwaway 32 byte secret makes the reader key for a sample address.
//   node tools/seal-roundtrip.mjs ["your note text"]
import { createMaster, readerKey, toRecoveryCode, fromRecoveryCode } from '../pq/keystore.js';
import { sealText, openEnvelope, PROFILE } from '../pq/seal.js';
import { GROUP } from '../pq/hybrid.js';

const text = process.argv[2] || 'The ledger balances. Meet at the stoa at dawn.';
const to = '0x000000000000000000000000000000000000dEaD'; // any recipient address; only the binding matters here
const from = '0x0000000000000000000000000000000000000001';
const ctx = { chainId: 99901, contract: '0x254F8D3BaE3dD4f5eb229ebD415c76C82B94E11F', to, from, keyVersion: 1 };

const master = createMaster();
const key = readerKey(master, to, 1);
const envelope = sealText({ clientShare: key.share, text, ctx });
const opened = openEnvelope({ envelope, secretKey: key.secretKey, clientShare: key.share, ctx });

// The same recovery code rebuilds the same reader key.
const again = readerKey(fromRecoveryCode(toRecoveryCode(master)), to, 1);
const sameKey = Buffer.from(again.share).equals(Buffer.from(key.share));

// A note bound to one context does not open in another.
let crossChain = 'opened (unexpected)';
try { openEnvelope({ envelope, secretKey: key.secretKey, clientShare: key.share, ctx: { ...ctx, chainId: 1 } }); }
catch (e) { crossChain = `refused (${e.code || e.message})`; }

console.log(`group             0x${GROUP.id.toString(16)} X25519MLKEM768`);
console.log(`reader key        ${key.share.length} bytes`);
console.log(`note              ${Buffer.byteLength(text)} bytes of UTF-8`);
console.log(`envelope          ${envelope.length} bytes (min ${PROFILE.minEnvelope}, max ${PROFILE.maxEnvelope})`);
console.log(`opened            ${opened === text ? 'yes, text matches' : 'NO'}`);
console.log(`recovery code     ${sameKey ? 'rebuilds the same reader key' : 'MISMATCH'}`);
console.log(`other chain id    ${crossChain}`);
