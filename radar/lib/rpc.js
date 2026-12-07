// A small JSON-RPC batch client for the public Elysium node. Zero dependencies (Node 20+ fetch).
// Set ELYSIUM_RPC to use another node. No keys: everything the radar reads is public.

export const RPC_URL = process.env.ELYSIUM_RPC || 'https://rpc.elysium.kinetiq.xyz'

let nextId = 1
const RATE_LIMITED = /rate limit|too many requests/i

/**
 * Send calls ([{ method, params }]) as one batch. Answers come back in the order asked, each
 * { result } or { error }. A failed request (network, HTTP status, malformed body) is retried
 * `retries` times with a short pause, then thrown.
 */
export async function rpcBatch(calls, { timeoutMs = 8_000, retries = 2 } = {}) {
  if (!calls.length) return []
  const ids = calls.map(() => nextId++)
  const body = JSON.stringify(calls.map((c, i) => ({ jsonrpc: '2.0', id: ids[i], method: c.method, params: c.params || [] })))
  let last
  for (let attempt = 0; attempt <= retries; attempt++) {
    try {
      const res = await fetch(RPC_URL, {
        method: 'POST',
        headers: { 'content-type': 'application/json' },
        body,
        signal: AbortSignal.timeout(timeoutMs),
      })
      if (!res.ok) throw new Error(`HTTP ${res.status}`)
      const json = await res.json()
      const list = Array.isArray(json) ? json : [json]
      const byId = new Map(list.map((r) => [r.id, r]))
      const out = ids.map((id) => byId.get(id) || { error: { message: 'no answer for this call' } })
      // A busy public node answers "rate limit" per call: wait and ask again rather than report it as data.
      if (out.some((r) => RATE_LIMITED.test(String(r.error?.message || '')))) throw new Error('rate limited by the node')
      return out
    } catch (err) {
      last = err
      if (attempt < retries) await new Promise((r) => setTimeout(r, 800 * (attempt + 1)))
    }
  }
  throw last
}
