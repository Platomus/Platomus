// Minimal ABI codec. Runs unchanged in the browser and in Node.
//
// Covers what this app needs: static value types, address, bool, bytes32,
// dynamic bytes/string, fixed-size and dynamic arrays, and tuples. It is not a
// general-purpose ABI library, but everything it does encode it encodes exactly
// the way solidity does.

const HEX = '0123456789abcdef'

export function toHex(bytes) {
  let s = '0x'
  for (const b of bytes) s += HEX[b >> 4] + HEX[b & 15]
  return s
}

export function fromHex(hex) {
  const s = hex.startsWith('0x') ? hex.slice(2) : hex
  const out = new Uint8Array(s.length >> 1)
  for (let i = 0; i < out.length; i++) out[i] = parseInt(s.substr(i * 2, 2), 16)
  return out
}

export function pad32(hexNo0x) {
  return hexNo0x.padStart(64, '0')
}

/**
 * Two's complement over the FULL 256-bit word.
 *
 * TRAP: the bit width in a signed type is not the encoding width. Solidity
 * sign-extends an int24 to 256 bits on the wire, so masking to 24 bits turns
 * tick -288255 into 16488961 - a valid-looking positive tick that mints the
 * position in completely the wrong place. Every tick below zero would be wrong,
 * which is roughly half of all real pools.
 */
function twos(value) {
  let v = BigInt(value)
  if (v < 0n) v += 1n << 256n
  return v & ((1n << 256n) - 1n)
}

export function encodeUint(value) {
  return pad32(twos(value).toString(16))
}

/** Reject an unsigned value that does not fit its declared width. */
function checkUnsigned(value, bits) {
  const v = BigInt(value)
  if (v < 0n) throw new Error(`uint${bits} cannot be negative: ${v}`)
  if (bits < 256 && v >= 1n << BigInt(bits)) throw new Error(`value overflows uint${bits}: ${v}`)
  return v
}

/** Reject a signed value that does not fit its declared width. */
function checkSigned(value, bits) {
  const v = BigInt(value)
  const half = 1n << BigInt(bits - 1)
  if (v >= half || v < -half) throw new Error(`value overflows int${bits}: ${v}`)
  return v
}

export function encodeAddress(addr) {
  const a = String(addr).toLowerCase().replace(/^0x/, '')
  if (!/^[0-9a-f]{40}$/.test(a)) throw new Error(`bad address: ${addr}`)
  return pad32(a)
}

export function encodeBool(b) {
  return pad32(b ? '1' : '0')
}

export function encodeBytes32(v) {
  const s = String(v).replace(/^0x/, '').toLowerCase()
  if (s.length !== 64) throw new Error(`bad bytes32: ${v}`)
  return s
}

function encodeBytesDynamic(value) {
  const bytes = typeof value === 'string' ? fromHex(value) : value
  const len = encodeUint(bytes.length)
  let body = ''
  for (const b of bytes) body += HEX[b >> 4] + HEX[b & 15]
  const padTo = Math.ceil(body.length / 64) * 64
  return len + body.padEnd(padTo, '0')
}

function isDynamic(type) {
  if (type === 'bytes' || type === 'string') return true
  if (type.endsWith('[]')) return true
  const m = type.match(/^(.+)\[(\d+)\]$/)
  if (m) return isDynamic(m[1])
  if (type.startsWith('(')) return splitTuple(type).some(isDynamic)
  return false
}

/** Split "(a,b,(c,d))" into ["a","b","(c,d)"]. */
export function splitTuple(type) {
  const inner = type.slice(1, -1)
  const parts = []
  let depth = 0
  let cur = ''
  for (const ch of inner) {
    if (ch === '(') depth++
    if (ch === ')') depth--
    if (ch === ',' && depth === 0) {
      parts.push(cur)
      cur = ''
    } else cur += ch
  }
  if (cur) parts.push(cur)
  return parts
}

/** Encode one value as a head+tail pair (tail is '' for static types). */
function encodeValue(type, value) {
  if (type === 'address') return { head: encodeAddress(value), tail: '' }
  if (type === 'bool') return { head: encodeBool(value), tail: '' }
  if (type === 'bytes') return { head: '', tail: encodeBytesDynamic(value) }
  if (type === 'string') {
    return { head: '', tail: encodeBytesDynamic(new TextEncoder().encode(String(value))) }
  }
  if (/^bytes(\d+)$/.test(type)) {
    const n = Number(type.slice(5))
    const s = String(value).replace(/^0x/, '').toLowerCase().padEnd(n * 2, '0')
    return { head: s.padEnd(64, '0'), tail: '' }
  }
  let m = type.match(/^uint(\d*)$/)
  if (m) return { head: encodeUint(checkUnsigned(value, Number(m[1] || 256))), tail: '' }
  m = type.match(/^int(\d*)$/)
  if (m) return { head: encodeUint(checkSigned(value, Number(m[1] || 256))), tail: '' }

  // fixed-size array
  m = type.match(/^(.+)\[(\d+)\]$/)
  if (m) {
    const [, base, nStr] = m
    const n = Number(nStr)
    const parts = Array.from({ length: n }, (_, i) => encodeValue(base, value[i]))
    if (!isDynamic(base)) return { head: parts.map((p) => p.head).join(''), tail: '' }
    return { head: '', tail: packHeadsTails(parts) }
  }
  // dynamic array
  if (type.endsWith('[]')) {
    const base = type.slice(0, -2)
    const parts = value.map((v) => encodeValue(base, v))
    return { head: '', tail: encodeUint(value.length) + packHeadsTails(parts) }
  }
  // tuple
  if (type.startsWith('(')) {
    const types = splitTuple(type)
    const parts = types.map((t, i) => encodeValue(t, Array.isArray(value) ? value[i] : value[t]))
    if (!isDynamic(type)) return { head: parts.map((p) => p.head).join(''), tail: '' }
    return { head: '', tail: packHeadsTails(parts) }
  }
  throw new Error(`unsupported abi type: ${type}`)
}

function packHeadsTails(parts) {
  let headLen = 0
  for (const p of parts) headLen += p.head ? p.head.length / 2 : 32
  let heads = ''
  let tails = ''
  let offset = headLen
  for (const p of parts) {
    if (p.head) heads += p.head
    else {
      heads += encodeUint(offset)
      tails += p.tail
      offset += p.tail.length / 2
    }
  }
  return heads + tails
}

/** ABI-encode a parameter list. Returns hex without the 0x prefix. */
export function encodeParams(types, values) {
  return packHeadsTails(types.map((t, i) => encodeValue(t, values[i])))
}

/** Build calldata: 4-byte selector (given as hex) + encoded params. */
export function encodeCall(selector, types = [], values = []) {
  const sel = selector.replace(/^0x/, '')
  return '0x' + sel + encodeParams(types, values)
}

// ---------------------------------------------------------------- decoding

function word(hex, i) {
  return hex.slice(i * 64, (i + 1) * 64)
}

function decodeValue(type, hex, base, wordIdx) {
  if (type === 'address') return '0x' + word(hex, wordIdx).slice(24)
  if (type === 'bool') return BigInt('0x' + word(hex, wordIdx)) !== 0n
  if (/^bytes(\d+)$/.test(type)) {
    const n = Number(type.slice(5))
    return '0x' + word(hex, wordIdx).slice(0, n * 2)
  }
  let m = type.match(/^uint(\d*)$/)
  if (m) return BigInt('0x' + word(hex, wordIdx))
  m = type.match(/^int(\d*)$/)
  if (m) {
    // Signed values are sign-extended to the full 256-bit word on the wire, so
    // the width in the type is irrelevant here: always read it as an int256.
    // (Reading it as intN would leave the extension bits in place and turn every
    // negative tick into a ~1e77 positive.)
    let v = BigInt('0x' + word(hex, wordIdx))
    if (v >= 1n << 255n) v -= 1n << 256n
    return v
  }
  if (type === 'bytes' || type === 'string') {
    const off = Number(BigInt('0x' + word(hex, wordIdx)))
    const start = (base + off) * 2
    const len = Number(BigInt('0x' + hex.slice(start, start + 64)))
    const body = hex.slice(start + 64, start + 64 + len * 2)
    if (type === 'bytes') return '0x' + body
    return new TextDecoder().decode(fromHex(body))
  }
  m = type.match(/^(.+)\[(\d+)\]$/)
  if (m) {
    const [, elem, nStr] = m
    const n = Number(nStr)
    if (!isDynamic(elem)) {
      const size = tupleWordCount(elem)
      return Array.from({ length: n }, (_, i) => decodeValue(elem, hex, base, wordIdx + i * size))
    }
    const off = Number(BigInt('0x' + word(hex, wordIdx)))
    const nb = base + off
    return Array.from({ length: n }, (_, i) => decodeValue(elem, hex, nb, nb / 32 + i))
  }
  if (type.endsWith('[]')) {
    const elem = type.slice(0, -2)
    const off = Number(BigInt('0x' + word(hex, wordIdx)))
    const start = base + off
    const n = Number(BigInt('0x' + hex.slice(start * 2, start * 2 + 64)))
    const nb = start + 32
    const size = isDynamic(elem) ? 1 : tupleWordCount(elem)
    return Array.from({ length: n }, (_, i) => decodeValue(elem, hex, nb, nb / 32 + i * size))
  }
  if (type.startsWith('(')) {
    const types = splitTuple(type)
    if (!isDynamic(type)) {
      const out = []
      let w = wordIdx
      for (const t of types) {
        out.push(decodeValue(t, hex, base, w))
        w += tupleWordCount(t)
      }
      return out
    }
    const off = Number(BigInt('0x' + word(hex, wordIdx)))
    const nb = base + off
    return decodeParamsAt(types, hex, nb)
  }
  throw new Error(`unsupported abi type: ${type}`)
}

function tupleWordCount(type) {
  if (type.startsWith('(')) return splitTuple(type).reduce((a, t) => a + tupleWordCount(t), 0)
  const m = type.match(/^(.+)\[(\d+)\]$/)
  if (m && !isDynamic(m[1])) return tupleWordCount(m[1]) * Number(m[2])
  return 1
}

function decodeParamsAt(types, hex, base) {
  const out = []
  let w = base / 32
  for (const t of types) {
    out.push(decodeValue(t, hex, base, w))
    w += isDynamic(t) ? 1 : tupleWordCount(t)
  }
  return out
}

/** Decode return data. `data` may include the 0x prefix. */
export function decodeParams(types, data) {
  const hex = String(data || '').replace(/^0x/, '')
  if (!hex) return types.map(() => null)
  return decodeParamsAt(types, hex, 0)
}

/** Decode a single-value return. */
export function decodeOne(type, data) {
  return decodeParams([type], data)[0]
}
