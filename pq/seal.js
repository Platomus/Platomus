/*
 * pq/seal.js: sealed notes, the Elysium profile of RFC 10024. Browser and Node. No DOM.
 *
 * A copy of js/pq/seal.js from the RFC 10024 on Elysium repo (quantumintel.cloud). Everything below this header is
 * that file byte for byte, so a note sealed on either site opens on the other. test/pq.js compares the two whenever
 * the original is checked out beside this repo, and holds known answers for when it is not.
 *
 *   th   = SHA-256( "RFC10024-ELYSIUM-SEAL-V1" || chainId (8, big endian) || contract (20) || to (20) || from (20)
 *                   || keyVersion (4, big endian) || client share (1216) || server share (1120) )
 *   prk  = HKDF-Extract(salt = th, IKM = ML-KEM secret (32) || X25519 secret (32))
 *   key  = HKDF-Expand(prk, "rfc10024 elysium aead key", 32)
 *   body = text length (2, big endian) || UTF-8 text || zero padding to the next multiple of 64 bytes
 *   envelope = 0x01 || server share (1120) || AES-256-GCM(key, nonce = 12 zero bytes, aad = th).seal(body)
 *
 * Every envelope uses a fresh ML-KEM encapsulation and a fresh X25519 scalar, so no AEAD key is ever used twice and
 * the fixed nonce never repeats under one key. Binding chain, contract, both addresses, the key version and both
 * shares means an envelope copied to another chain, contract, sender, recipient or key version does not open.
 *
 *   sealText({ clientShare, text, ctx })                    -> Uint8Array envelope
 *   openEnvelope({ envelope, secretKey, clientShare, ctx }) -> string
 *   ctx = { chainId, contract, to, from, keyVersion }
 */
import { sha256, hkdfExtract, hkdfExpand, gcm } from '../vendor/noble-pq.js';
import { GROUP, encapsulate, decapsulate, concat } from './hybrid.js';

export const PROFILE = Object.freeze({
  label: 'RFC10024-ELYSIUM-SEAL-V1',
  info: 'rfc10024 elysium aead key',
  version: 0x01,
  pad: 64,
  maxText: 2000,          // bytes of UTF-8
  tagLen: 16,
  minEnvelope: 1 + GROUP.serverShareLen + 64 + 16,
  maxEnvelope: 1 + GROUP.serverShareLen + 4096 + 16,
});

const enc = new TextEncoder();
const dec = new TextDecoder('utf-8', { fatal: true });

export class SealError extends Error {
  constructor(message, code) { super(message); this.name = 'SealError'; this.code = code; }
}

function addr20(a) {
  if (typeof a !== 'string' || !/^0x[0-9a-fA-F]{40}$/.test(a)) throw new SealError(`not an address: ${a}`, 'bad_ctx');
  const out = new Uint8Array(20);
  for (let i = 0; i < 20; i++) out[i] = parseInt(a.slice(2 + i * 2, 4 + i * 2), 16);
  return out;
}

function be(n, len) {
  const out = new Uint8Array(len);
  let v = BigInt(n);
  for (let i = len - 1; i >= 0; i--) { out[i] = Number(v & 0xffn); v >>= 8n; }
  if (v !== 0n) throw new SealError(`${n} does not fit in ${len} bytes`, 'bad_ctx');
  return out;
}

export function transcript(ctx, clientShare, serverShare) {
  const { chainId, contract, to, from, keyVersion } = ctx || {};
  if (!Number.isSafeInteger(Number(chainId)) || Number(chainId) <= 0) throw new SealError('chainId is missing', 'bad_ctx');
  if (!Number.isInteger(Number(keyVersion)) || Number(keyVersion) < 1) throw new SealError('keyVersion is missing', 'bad_ctx');
  return sha256(concat(enc.encode(PROFILE.label), be(chainId, 8), addr20(contract), addr20(to), addr20(from),
    be(keyVersion, 4), clientShare, serverShare));
}

function aeadKey(sharedSecret, th) {
  return hkdfExpand(sha256, hkdfExtract(sha256, sharedSecret, th), enc.encode(PROFILE.info), 32);
}

export function padBody(text) {
  const t = enc.encode(String(text));
  if (t.length === 0) throw new SealError('the note is empty', 'empty');
  if (t.length > PROFILE.maxText) throw new SealError(`the note is ${t.length} bytes; the limit is ${PROFILE.maxText}`, 'too_long');
  const n = Math.ceil((2 + t.length) / PROFILE.pad) * PROFILE.pad;
  const body = new Uint8Array(n);
  body[0] = t.length >> 8; body[1] = t.length & 0xff;
  body.set(t, 2);
  return body;
}

export function unpadBody(body) {
  if (body.length < 2 || body.length % PROFILE.pad !== 0) throw new SealError('body has the wrong size', 'bad_body');
  const len = (body[0] << 8) | body[1];
  if (len === 0 || 2 + len > body.length) throw new SealError('body length is out of range', 'bad_body');
  for (let i = 2 + len; i < body.length; i++) if (body[i] !== 0) throw new SealError('padding is not zero', 'bad_body');
  return dec.decode(body.subarray(2, 2 + len));
}

const ZERO_NONCE = new Uint8Array(12);

export function sealText({ clientShare, text, ctx }) {
  const body = padBody(text);
  const { serverShare, sharedSecret } = encapsulate(clientShare);
  const th = transcript(ctx, clientShare, serverShare);
  const sealed = gcm(aeadKey(sharedSecret, th), ZERO_NONCE, th).encrypt(body);
  sharedSecret.fill(0);
  return concat(Uint8Array.of(PROFILE.version), serverShare, sealed);
}

export function parseEnvelope(envelope) {
  if (!(envelope instanceof Uint8Array)) throw new SealError('envelope must be bytes', 'bad_envelope');
  if (envelope.length < PROFILE.minEnvelope || envelope.length > PROFILE.maxEnvelope) throw new SealError('envelope size is out of range', 'bad_envelope');
  if (envelope[0] !== PROFILE.version) throw new SealError(`unknown envelope version ${envelope[0]}`, 'bad_envelope');
  const serverShare = envelope.subarray(1, 1 + GROUP.serverShareLen);
  const sealed = envelope.subarray(1 + GROUP.serverShareLen);
  if ((sealed.length - PROFILE.tagLen) % PROFILE.pad !== 0) throw new SealError('sealed body has the wrong size', 'bad_envelope');
  return { serverShare, sealed };
}

export function openEnvelope({ envelope, secretKey, clientShare, ctx }) {
  const { serverShare, sealed } = parseEnvelope(envelope);
  const sharedSecret = decapsulate(serverShare, secretKey);
  const th = transcript(ctx, clientShare, serverShare);
  let body;
  try { body = gcm(aeadKey(sharedSecret, th), ZERO_NONCE, th).decrypt(sealed); } catch {
    throw new SealError('the envelope does not open with this key and context', 'no_open');
  } finally { sharedSecret.fill(0); }
  return unpadBody(body);
}
