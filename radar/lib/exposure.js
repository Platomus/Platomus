// Key exposure on Elysium: is an address's secp256k1 public key already on this chain?
// The rule platomus.com/quantum and tools/exposure-check.mjs use, from two reads:
//
//   exposed   eth_getTransactionCount > 0: it has sent at least one transaction here
//   hidden    nonce 0 and no code: it has never sent a transaction here
//   contract  eth_getCode is not empty: a contract has no key of its own
//
// EIP-7702: an EOA that delegated to code reads as 0xef0100 followed by the delegate's 20 bytes.
// It is still an account with a key, so it is classed by its nonce, not as a contract.

export const STATES = Object.freeze(['exposed', 'hidden', 'contract'])

const DELEGATION = /^0xef0100[0-9a-f]{40}$/i

/**
 * { state, nonce, delegated } from the two raw reads, or null when either is
 * missing or malformed. Never guesses: an unreadable nonce is not a zero.
 */
export function classify({ nonce, code }) {
  if (typeof code !== 'string' || !/^0x[0-9a-fA-F]*$/.test(code)) return null
  let n
  try {
    n = Number(BigInt(nonce))
  } catch {
    return null
  }
  if (!Number.isSafeInteger(n) || n < 0) return null
  const bytes = code.length > 2
  const delegated = DELEGATION.test(code)
  if (bytes && !delegated) return { state: 'contract', nonce: n, delegated: false }
  return { state: n > 0 ? 'exposed' : 'hidden', nonce: n, delegated }
}
