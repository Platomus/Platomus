/*
 * pq/keystore.js: the reader key that opens sealed notes. Browser only (WebCrypto and localStorage).
 *
 * A copy of js/pq/keystore.js from the RFC 10024 on Elysium repo (quantumintel.cloud). Everything below this header
 * is that file byte for byte, so one recovery code opens the same reader keys on quantumintel.cloud and on
 * platomus.com. test/pq.js compares the two whenever the original is checked out beside this repo, and holds known
 * answers for when it is not. Change the original first, then copy it here.
 *
 * One random 32 byte master secret per browser, never derived from a wallet key. Per published version:
 *
 *   seed(address, v) = HKDF-SHA-256(IKM = master, salt = "RFC10024-ELYSIUM-KEY-V1", info = "x25519mlkem768 <address> v<v>", 96)
 *
 * The recovery code is the master in Crockford base32 plus 4 check characters, grouped by four: "R10K-XXXX-...".
 * At rest the master sits in localStorage under AES-256-GCM with a key from PBKDF2-SHA-256 (600,000 rounds).
 */
import { sha256, hkdfExtract, hkdfExpand } from '../vendor/noble-pq.js';
import { keygen, GROUP } from './hybrid.js';

const enc = new TextEncoder();
const STORE = 'rfc10024.reader.v1';
const ROUNDS = 600000;
const ALPHABET = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'; // Crockford base32

export class KeyError extends Error {
  constructor(message, code) { super(message); this.name = 'KeyError'; this.code = code; }
}

export function createMaster() {
  const m = new Uint8Array(32);
  globalThis.crypto.getRandomValues(m);
  return m;
}

export function readerSeed(master, address, version) {
  if (!(master instanceof Uint8Array) || master.length !== 32) throw new KeyError('master secret must be 32 bytes', 'bad_master');
  const prk = hkdfExtract(sha256, master, enc.encode('RFC10024-ELYSIUM-KEY-V1'));
  return hkdfExpand(sha256, prk, enc.encode(`x25519mlkem768 ${String(address).toLowerCase()} v${Number(version)}`), GROUP.seedLen);
}

export function readerKey(master, address, version) {
  return keygen(readerSeed(master, address, version));
}

// ------------------------------------------------------------------------------------------- recovery code

function b32(bytes) {
  let bits = 0, val = 0, out = '';
  for (const b of bytes) {
    val = (val << 8) | b; bits += 8;
    while (bits >= 5) { out += ALPHABET[(val >>> (bits - 5)) & 31]; bits -= 5; }
  }
  if (bits > 0) out += ALPHABET[(val << (5 - bits)) & 31];
  return out;
}

function unb32(text, nBytes) {
  const out = new Uint8Array(nBytes);
  let bits = 0, val = 0, o = 0;
  for (const ch of text) {
    const v = ALPHABET.indexOf(ch);
    if (v < 0) throw new KeyError(`"${ch}" is not part of a recovery code`, 'bad_code');
    val = ((val << 5) | v) & 0xffff; bits += 5;
    if (bits >= 8 && o < nBytes) { out[o++] = (val >>> (bits - 8)) & 0xff; bits -= 8; }
  }
  if (o !== nBytes) throw new KeyError('the recovery code is too short', 'bad_code');
  return out;
}

const check = (master) => b32(sha256(master).subarray(0, 3)).slice(0, 4);

export function toRecoveryCode(master) {
  const body = b32(master) + check(master); // 52 + 4 = 56 characters
  return 'R10K-' + body.match(/.{1,4}/g).join('-');
}

export function fromRecoveryCode(text) {
  const clean = String(text || '').toUpperCase().replace(/\s+/g, '').replace(/^R10K-?/, '').replace(/-/g, '')
    .replace(/O/g, '0').replace(/[IL]/g, '1');
  if (clean.length !== 56) throw new KeyError('a recovery code has 56 characters after R10K', 'bad_code');
  const master = unb32(clean.slice(0, 52), 32);
  if (check(master) !== clean.slice(52)) throw new KeyError('the recovery code does not check out: look for a typo', 'bad_check');
  return master;
}

// ------------------------------------------------------------------------------------------------ at rest

const b64 = (u8) => btoa(String.fromCharCode(...u8));
const unb64 = (s) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));

async function wrapKey(passphrase, salt) {
  const base = await crypto.subtle.importKey('raw', enc.encode(passphrase), 'PBKDF2', false, ['deriveKey']);
  return crypto.subtle.deriveKey({ name: 'PBKDF2', hash: 'SHA-256', salt, iterations: ROUNDS }, base,
    { name: 'AES-GCM', length: 256 }, false, ['encrypt', 'decrypt']);
}

export function hasSaved() {
  try { return !!localStorage.getItem(STORE); } catch { return false; }
}

export async function saveLocked(master, passphrase) {
  if (String(passphrase).length < 8) throw new KeyError('use a passphrase of at least 8 characters', 'weak');
  const salt = crypto.getRandomValues(new Uint8Array(16));
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const key = await wrapKey(passphrase, salt);
  const ct = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv, additionalData: enc.encode(STORE) }, key, master));
  localStorage.setItem(STORE, JSON.stringify({ v: 1, kdf: 'PBKDF2-SHA-256', rounds: ROUNDS, salt: b64(salt), iv: b64(iv), ct: b64(ct) }));
}

export async function unlock(passphrase) {
  const raw = localStorage.getItem(STORE);
  if (!raw) throw new KeyError('no reader key is saved in this browser', 'none');
  const s = JSON.parse(raw);
  const key = await wrapKey(passphrase, unb64(s.salt));
  try {
    const m = new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: unb64(s.iv), additionalData: enc.encode(STORE) }, key, unb64(s.ct)));
    if (m.length !== 32) throw new Error('size');
    return m;
  } catch { throw new KeyError('wrong passphrase: try again, or restore from your recovery code', 'wrong'); }
}

export function forget() {
  try { localStorage.removeItem(STORE); } catch { /* storage blocked */ }
}
