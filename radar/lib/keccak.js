// keccak-256 (the pre-NIST padding Ethereum uses), zero dependencies,
// identical in the browser and Node. Needed for function selectors, the
// Uniswap v4 pool id, and EIP-55 checksums.

const RC = [
  0x00000001, 0x00000000, 0x00008082, 0x00000000, 0x0000808a, 0x80000000, 0x80008000, 0x80000000,
  0x0000808b, 0x00000000, 0x80000001, 0x00000000, 0x80008081, 0x80000000, 0x00008009, 0x80000000,
  0x0000008a, 0x00000000, 0x00000088, 0x00000000, 0x80008009, 0x00000000, 0x8000000a, 0x00000000,
  0x8000808b, 0x00000000, 0x0000008b, 0x80000000, 0x00008089, 0x80000000, 0x00008003, 0x80000000,
  0x00008002, 0x80000000, 0x00000080, 0x80000000, 0x0000800a, 0x00000000, 0x8000000a, 0x80000000,
  0x80008081, 0x80000000, 0x00008080, 0x80000000, 0x80000001, 0x00000000, 0x80008008, 0x80000000,
]
const ROT = [0, 1, 62, 28, 27, 36, 44, 6, 55, 20, 3, 10, 43, 25, 25, 39, 41, 45, 15, 21, 8, 18, 2, 61, 56, 14]
const PI = [10, 7, 11, 17, 18, 3, 5, 16, 8, 21, 24, 4, 15, 23, 19, 13, 12, 2, 20, 14, 22, 9, 6, 1]
// rho offsets in lane order (index 0 unused)
const RHO = [1, 3, 6, 10, 15, 21, 28, 36, 45, 55, 2, 14, 27, 41, 56, 8, 25, 43, 62, 18, 39, 61, 20, 44]

function keccakF(s) {
  // s: BigUint64Array(25)
  for (let round = 0; round < 24; round++) {
    // theta
    const c = new BigUint64Array(5)
    for (let x = 0; x < 5; x++) c[x] = s[x] ^ s[x + 5] ^ s[x + 10] ^ s[x + 15] ^ s[x + 20]
    for (let x = 0; x < 5; x++) {
      const t = c[(x + 4) % 5] ^ rotl(c[(x + 1) % 5], 1n)
      for (let y = 0; y < 25; y += 5) s[x + y] ^= t
    }
    // rho + pi
    let last = s[1]
    for (let i = 0; i < 24; i++) {
      const j = PI[i]
      const tmp = s[j]
      s[j] = rotl(last, BigInt(RHO[i]))
      last = tmp
    }
    // chi
    for (let y = 0; y < 25; y += 5) {
      const r = [s[y], s[y + 1], s[y + 2], s[y + 3], s[y + 4]]
      for (let x = 0; x < 5; x++) s[y + x] = r[x] ^ (~r[(x + 1) % 5] & r[(x + 2) % 5])
    }
    // iota
    s[0] ^= (BigInt(RC[round * 2 + 1] >>> 0) << 32n) | BigInt(RC[round * 2] >>> 0)
  }
}

const MASK = (1n << 64n) - 1n
function rotl(v, n) {
  return ((v << n) | (v >> (64n - n))) & MASK
}

/** keccak-256 of a byte array. Returns a Uint8Array(32). */
export function keccak256Bytes(input) {
  const rate = 136 // 1088 bits for keccak-256
  const bytes = input instanceof Uint8Array ? input : new Uint8Array(input)
  const padLen = rate - (bytes.length % rate)
  const padded = new Uint8Array(bytes.length + padLen)
  padded.set(bytes)
  padded[bytes.length] = 0x01 // keccak padding, not SHA-3's 0x06
  padded[padded.length - 1] |= 0x80

  const s = new BigUint64Array(25)
  const view = new DataView(padded.buffer, padded.byteOffset, padded.byteLength)
  for (let off = 0; off < padded.length; off += rate) {
    for (let i = 0; i < rate / 8; i++) s[i] ^= view.getBigUint64(off + i * 8, true)
    keccakF(s)
  }

  const out = new Uint8Array(32)
  const ov = new DataView(out.buffer)
  for (let i = 0; i < 4; i++) ov.setBigUint64(i * 8, s[i], true)
  return out
}

const HEXCH = '0123456789abcdef'
function hex(bytes) {
  let s = ''
  for (const b of bytes) s += HEXCH[b >> 4] + HEXCH[b & 15]
  return s
}

/** keccak-256 of a 0x-prefixed hex string. Returns 0x-prefixed hex. */
export function keccak256(hexInput) {
  const h = String(hexInput).replace(/^0x/, '')
  const bytes = new Uint8Array(h.length >> 1)
  for (let i = 0; i < bytes.length; i++) bytes[i] = parseInt(h.substr(i * 2, 2), 16)
  return '0x' + hex(keccak256Bytes(bytes))
}

/** keccak-256 of a UTF-8 string. Returns 0x-prefixed hex. */
export function keccak256Utf8(str) {
  return '0x' + hex(keccak256Bytes(new TextEncoder().encode(str)))
}

/** The 4-byte selector for a solidity signature, e.g. "transfer(address,uint256)". */
export function selector(signature) {
  return keccak256Utf8(signature).slice(0, 10)
}

/** EIP-55 checksummed address. */
export function checksumAddress(addr) {
  const a = String(addr).toLowerCase().replace(/^0x/, '')
  const h = keccak256Utf8(a).slice(2)
  let out = '0x'
  for (let i = 0; i < a.length; i++) {
    out += parseInt(h[i], 16) >= 8 ? a[i].toUpperCase() : a[i]
  }
  return out
}
