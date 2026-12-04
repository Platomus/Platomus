/*
 * pq/hybrid.js: the X25519MLKEM768 hybrid group of RFC 10024 (Section 4).
 *
 * A copy of js/pq/hybrid.js from the RFC 10024 on Elysium repo (quantumintel.cloud). Everything below this header is
 * that file byte for byte; test/pq.js compares the two whenever the original is checked out beside this repo, and
 * holds known answers for when it is not. Change the original first, then copy it here.
 *
 *   client share  = ML-KEM-768 encapsulation key (1184) || X25519 public share (32)        1216 bytes
 *   server share  = ML-KEM-768 ciphertext (1088)        || X25519 public share (32)        1120 bytes
 *   shared secret = ML-KEM-768 shared secret (32)       || X25519 shared secret (32)         64 bytes
 *
 *   keygen(seed?)                       -> { share, secretKey: { dk, x } }   seed: 96 bytes (64 ML-KEM d||z, 32 X25519)
 *   encapsulate(clientShare)            -> { serverShare, sharedSecret }
 *   decapsulate(serverShare, secretKey) -> sharedSecret
 *   parts(share)                        -> { kem, ecdh }
 */
import { ml_kem768, x25519 } from '../vendor/noble-pq.js';

export const GROUP = Object.freeze({
  id: 0x11ec,
  name: 'X25519MLKEM768',
  kemLen: 1184,          // ML-KEM-768 encapsulation key
  ctLen: 1088,           // ML-KEM-768 ciphertext
  ecdhLen: 32,           // X25519 share
  clientShareLen: 1216,
  serverShareLen: 1120,
  secretLen: 64,
  dkLen: 2400,           // ML-KEM-768 decapsulation key
  seedLen: 96,
});

export class HybridError extends Error {
  constructor(message, alert) { super(message); this.name = 'HybridError'; this.alert = alert; }
}

const rand = (n) => {
  const b = new Uint8Array(n);
  globalThis.crypto.getRandomValues(b);
  return b;
};

function concat(...parts) {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of parts) { out.set(p, o); o += p.length; }
  return out;
}

const isZero = (b) => b.every((v) => v === 0);

/** X25519 with the all-zero shared secret check the RFC requires (Section 4.3). */
function x25519Shared(sk, pub) {
  let s;
  try { s = x25519.getSharedSecret(sk, pub); } catch { throw new HybridError('X25519 share is invalid', 'illegal_parameter'); }
  if (isZero(s)) throw new HybridError('X25519 shared secret is all zero', 'illegal_parameter');
  return s;
}

/** A fresh key pair. With a 96-byte seed the result is deterministic (64 bytes d||z for ML-KEM, 32 for X25519). */
export function keygen(seed = null) {
  const s = seed ? Uint8Array.from(seed) : rand(GROUP.seedLen);
  if (s.length !== GROUP.seedLen) throw new HybridError(`seed must be ${GROUP.seedLen} bytes`);
  const kem = ml_kem768.keygen(s.subarray(0, 64));
  const x = s.slice(64, 96);
  const xPub = x25519.getPublicKey(x);
  return { share: concat(kem.publicKey, xPub), secretKey: { dk: kem.secretKey, x } };
}

export function parts(share) {
  if (share.length === GROUP.clientShareLen) return { kem: share.subarray(0, GROUP.kemLen), ecdh: share.subarray(GROUP.kemLen) };
  if (share.length === GROUP.serverShareLen) return { kem: share.subarray(0, GROUP.ctLen), ecdh: share.subarray(GROUP.ctLen) };
  throw new HybridError(`a ${GROUP.name} share is ${GROUP.clientShareLen} or ${GROUP.serverShareLen} bytes, not ${share.length}`, 'illegal_parameter');
}

/** The server side (or the sender of a sealed envelope): encapsulate to a client share. */
export function encapsulate(clientShare) {
  if (!(clientShare instanceof Uint8Array) || clientShare.length !== GROUP.clientShareLen) {
    throw new HybridError(`client share must be ${GROUP.clientShareLen} bytes`, 'illegal_parameter');
  }
  const ek = clientShare.subarray(0, GROUP.kemLen);
  const peerX = clientShare.subarray(GROUP.kemLen);
  let kem;
  // noble runs the FIPS 203 Section 7.2 encapsulation key check (length and modulus) and throws when it fails
  try { kem = ml_kem768.encapsulate(ek); } catch { throw new HybridError('ML-KEM encapsulation key check failed', 'illegal_parameter'); }
  const x = rand(32);
  const xPub = x25519.getPublicKey(x);
  const xs = x25519Shared(x, peerX);
  return { serverShare: concat(kem.cipherText, xPub), sharedSecret: concat(kem.sharedSecret, xs) };
}

/** The client side (or the reader of a sealed envelope): recover the 64-byte shared secret. */
export function decapsulate(serverShare, secretKey) {
  if (!(serverShare instanceof Uint8Array) || serverShare.length !== GROUP.serverShareLen) {
    throw new HybridError(`server share must be ${GROUP.serverShareLen} bytes`, 'illegal_parameter');
  }
  const ct = serverShare.subarray(0, GROUP.ctLen);
  const peerX = serverShare.subarray(GROUP.ctLen);
  let ks;
  try { ks = ml_kem768.decapsulate(ct, secretKey.dk); } catch { throw new HybridError('ML-KEM decapsulation failed', 'internal_error'); }
  const xs = x25519Shared(secretKey.x, peerX);
  return concat(ks, xs);
}

/**
 * The 768 coefficients (mod 3329) of the ML-KEM-768 public vector t (FIPS 203: ByteDecode12 of the first 1152 bytes)
 * and the 32-byte seed rho. Only for drawing: the landing page plots a real key.
 */
export function coefficients(share) {
  const ek = share.subarray(0, GROUP.kemLen);
  const t = new Uint16Array(768);
  for (let i = 0, j = 0; i < 1152; i += 3) {
    const a = ek[i], b = ek[i + 1], c = ek[i + 2];
    t[j++] = (a | (b << 8)) & 0xfff;
    t[j++] = ((b >> 4) | (c << 4)) & 0xfff;
  }
  return { t, rho: ek.subarray(1152, 1184), ecdh: share.subarray(GROUP.kemLen) };
}

export { concat, rand };
