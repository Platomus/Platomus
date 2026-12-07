// radar/radar.js: what builds platomus.com/radar, /ix/radar and /radar.xml. New pools on Elysium as they
// appear, newest first. Run it locally with tools/radar.mjs.
//
// Two logs make every pool on this chain that this terminal can trade:
//   Uniswap v3  factory 0x1707...7a9f   PoolCreated(token0, token1, fee, tickSpacing, pool)
//   Uniswap v4  PoolManager 0xE2e1...23F1 Initialize(id, currency0, currency1, fee, tickSpacing, hooks, sqrtPriceX96, tick)
//
// WHY SERVER SIDE. Elysium opens a v4 pool about every ten seconds (244 in the
// 20,000 blocks to 18,638,936, measured 2026-12-06 17:06 UTC), and each row wants up to five
// reads: the token's name and symbol, the transaction that opened it (sender
// and nonce), the pool's liquidity and, for pools PlatomusLaunch could have
// opened, the launchpad's indexOfCoin. Every visitor asking that of the
// public node is exactly the burst it refuses. One cached answer at the edge
// serves everyone, and a warm instance only reads what is new since last time.
//
// LOG CAPS. rpc.elysium.kinetiq.xyz refuses an answer of more than 10,000 logs
// (not blocks), so the walk asks in windows and halves a window the node
// refuses (logsOver). The first walk pages backwards from head until it holds
// enough rows; after that each build asks only (scannedTo, head].
//
// WHAT THE COLUMNS MEAN, said again on the page:
//   deployer  the account that sent the transaction which opened the pool, and
//             its key exposure by exposure.js's rule (classify). Sending is what
//             exposes a key, so a deployer always reads exposed; the useful part
//             is the count: tx 1 means opening this pool was its first act here.
//   liquidity v3: the pair asset the pool holds (balanceOf), doubled into USD
//             only when the pair is HYPE or USDC; v4: whether any liquidity is
//             in range (StateView.getLiquidity), because a v4 pool's tokens sit
//             in the PoolManager and a hook may keep its own books.
// First liquidity would need a ModifyLiquidity scan per pool: not cheap, not shown.

import { rpcBatch } from './lib/rpc.js'
import { decodeParams, encodeCall } from './lib/abi.js'
import { keccak256Utf8, selector } from './lib/keccak.js'
import { classify } from './lib/exposure.js'
import { ADDR, feePct, hypeUsdFromSqrt, HYPE_USD_CALL, HYPE_USD_SLOT0, DEX_V3, DEX_V4, DEX_MONTRA } from './lib/chain.js'

export const TOPIC = {
  poolCreated: keccak256Utf8('PoolCreated(address,address,uint24,int24,address)'),
  initialize: keccak256Utf8('Initialize(bytes32,address,address,uint24,int24,address,uint160,int24)'),
}

/** Montra's launchpad hook, checked against the PoolManager's Initialize log. */
export const MONTRA_HOOK = '0x6b1216a40b65c83e9c9e18a562c446697b8cf8ec'
export const DYNAMIC_FEE = 0x800000

/** Rows one answer carries, and the most a warm instance keeps. */
export const LIMIT = 30
const KEEP = 240
/** The first backward window, in blocks (about seven minutes at 0.11 s a block). */
const FIRST_WINDOW = 4_000
/** Never walk further back than this in one request (about six days). */
const MAX_WALK = 5_000_000
/** Wall clock one build may spend on reads before it answers with what it has. */
const BUDGET_MS = Number(process.env.RADAR_BUDGET_MS) || 7_000
const LIQ_TTL_MS = 60_000
/** How far back the v3 chip reads: about three days. */
const V3_SPAN = 2_500_000
const RETRY_MS = 60_000

const ZERO = '0x0000000000000000000000000000000000000000'
const lower = (a) => String(a || '').toLowerCase()
const hex = (n) => '0x' + Number(n).toString(16)
const SPAN_ERROR = /logs count limit|narrow down your query|exceeds limit of|narrow the block range|only \d+ are allowed|query returned more than|too many results|response size|log query timed out/i

/** The pair assets this app can name and price, by address only. */
export const QUOTES = new Map([
  [ZERO, { symbol: 'HYPE', decimals: 18, usd: 'hype' }],
  [lower(ADDR.whype), { symbol: 'WHYPE', decimals: 18, usd: 'hype' }],
  [lower(ADDR.usdc), { symbol: 'USDC', decimals: 6, usd: 'par' }],
])

const SEL = {
  name: selector('name()'),
  symbol: selector('symbol()'),
  liquidity: selector('liquidity()'),
  balanceOf: selector('balanceOf(address)'),
  getLiquidity: selector('getLiquidity(bytes32)'),
  getSlot0: selector('getSlot0(bytes32)'),
  slot0: selector('slot0()'),
  decimals: selector('decimals()'),
  totalSupply: selector('totalSupply()'),
  indexOfCoin: selector('indexOfCoin(address)'),
  count: selector('count()'),
  rows: selector('rows(uint256,uint256)'),
}

/** The RPC transport; tests inject a fake. */
let send = (calls) => rpcBatch(calls, { timeoutMs: 8_000, retries: 2 })
export function __setRpcForTests(fn) {
  send = fn || ((calls) => rpcBatch(calls, { timeoutMs: 8_000, retries: 2 }))
  resetForTests()
}

async function one(method, params) {
  const [r] = await send([{ method, params }])
  if (!r || r.error) throw new Error(`${method}: ${r?.error?.message || 'no response'}`)
  return r.result
}

// ------------------------------------------------------------------ decoding

const topicAddr = (t) => lower('0x' + String(t || '').slice(26))
const num = (h) => (h == null ? null : Number(BigInt(h)))

/** One PoolCreated log as a radar row, or null when it is not one. */
export function fromV3Log(log) {
  if (!log || lower(log.topics?.[0]) !== TOPIC.poolCreated || log.topics.length < 4) return null
  const [spacing, pool] = decodeParams(['int24', 'address'], log.data)
  return base(log, {
    version: 'v3',
    id: lower(pool),
    currency0: topicAddr(log.topics[1]),
    currency1: topicAddr(log.topics[2]),
    fee: num(log.topics[3]),
    tickSpacing: Number(spacing),
    hooks: null,
  })
}

/** One Initialize log as a radar row, or null when it is not one. */
export function fromV4Log(log) {
  if (!log || lower(log.topics?.[0]) !== TOPIC.initialize || log.topics.length < 4) return null
  const [fee, spacing, hooks] = decodeParams(['uint24', 'int24', 'address', 'uint160', 'int24'], log.data)
  return base(log, {
    version: 'v4',
    id: lower(log.topics[1]),
    currency0: topicAddr(log.topics[2]),
    currency1: topicAddr(log.topics[3]),
    fee: Number(fee),
    tickSpacing: Number(spacing),
    hooks: lower(hooks) === ZERO ? null : lower(hooks),
  })
}

function base(log, row) {
  const { token, pair } = sides(row.currency0, row.currency1)
  return {
    ...row,
    token,
    pair,
    block: num(log.blockNumber),
    // Kinetiq's node carries blockTimestamp on every log, so no block read is needed for the time.
    ts: num(log.blockTimestamp),
    tx: lower(log.transactionHash),
    logIndex: num(log.logIndex) ?? 0,
  }
}

/**
 * Which side is the new token. A pool against HYPE, WHYPE or USDC is about the
 * other side; between two unknown tokens the newer address is not knowable from
 * the log, so currency1 stands for the pool and currency0 is the pair.
 * Matched by address only: a token that calls itself USDC is still a token.
 */
export function sides(c0, c1) {
  const a = lower(c0)
  const b = lower(c1)
  if (QUOTES.has(a) && !QUOTES.has(b)) return { token: b, pair: a }
  if (QUOTES.has(b) && !QUOTES.has(a)) return { token: a, pair: b }
  if (QUOTES.has(a) && QUOTES.has(b)) return { token: a === ZERO ? b : a, pair: a === ZERO ? a : b }
  return { token: b, pair: a }
}

/** Newest first: block, then position in the block. */
export const newestFirst = (x, y) => y.block - x.block || y.logIndex - x.logIndex

/** What a venue is, in words: fee tier for v3, fee plus hook for v4. */
export function venueOf(row) {
  // The same words as every other venue label on the site (lib/chain.js feePct); a v4 fee of 0 is a real 0%.
  const fee = row.fee === 0 ? '0%' : feePct(row.fee)
  if (row.version === 'v3') return { label: `v3 ${fee}`, hooked: false, hook: null }
  if (!row.hooks) return { label: `v4 ${fee}`, hooked: false, hook: null }
  return { label: `v4 ${fee}`, hooked: true, hook: row.hooks === MONTRA_HOOK ? 'Montra hook' : 'custom hook' }
}

// ------------------------------------------------------------------ logs

async function logsOver(filter, from, to, depth = 0) {
  try {
    const logs = await one('eth_getLogs', [{ ...filter, fromBlock: hex(from), toBlock: hex(to) }])
    return Array.isArray(logs) ? logs : []
  } catch (err) {
    if (depth > 16 || to <= from || !SPAN_ERROR.test(String(err?.message || err))) throw err
    const mid = Math.floor((from + to) / 2)
    return [...(await logsOver(filter, from, mid, depth + 1)), ...(await logsOver(filter, mid + 1, to, depth + 1))]
  }
}

const V3_FILTER = { address: ADDR.uniV3Factory, topics: [TOPIC.poolCreated] }
const V4_FILTER = { address: ADDR.v4PoolManager, topics: [TOPIC.initialize] }

/** Both venues' new pools in [from, to], decoded, newest first. */
export async function poolsBetween(from, to) {
  if (to < from) return []
  const v3 = await logsOver(V3_FILTER, from, to)
  const v4 = await logsOver(V4_FILTER, from, to)
  return [...v3.map(fromV3Log), ...v4.map(fromV4Log)].filter(Boolean).sort(newestFirst)
}

/**
 * Page backwards from `to` until `want` rows are held or MAX_WALK blocks are
 * walked. A quiet window doubles the next one, so a slow stretch costs a few
 * calls, not hundreds.
 */
export async function walkBack(to, want, { floor = 1 } = {}) {
  const out = []
  let window = FIRST_WINDOW
  let cursor = to
  while (out.length < want && cursor >= floor && to - cursor < MAX_WALK) {
    const from = Math.max(floor, cursor - window + 1)
    out.push(...(await poolsBetween(from, cursor)))
    cursor = from - 1
    if (out.length < want / 2) window = Math.min(window * 2, 1_000_000)
  }
  out.sort(newestFirst)
  return { rows: out.slice(0, want), reachedBlock: cursor + 1, hasMore: cursor >= floor }
}

// ------------------------------------------------------------------ memo

const memo = {
  meta: new Map(), // token -> { name, symbol, decimals } | { failedAt }
  from: new Map(), // tx -> { from, nonce }
  liq: new Map(), // id -> { value, at }
  launch: new Map(), // token -> true | false (a coin launched later is a new address, so neither changes)
  hypeUsd: { value: null, at: 0 },
}
const feed = { rows: [], scannedTo: 0, floorBlock: 0, hasMore: true, pending: null }

function resetForTests() {
  for (const m of [memo.meta, memo.from, memo.liq, memo.launch]) m.clear()
  memo.hypeUsd = { value: null, at: 0 }
  feed.rows = []
  feed.scannedTo = 0
  feed.floorBlock = 0
  feed.hasMore = true
  feed.pending = null
}

const launchDeployed = () => /^0x[0-9a-fA-F]{40}$/.test(ADDR.launch?.address || '') && !/^0x0+$/.test(ADDR.launch.address)
const call = (to, data) => ({ method: 'eth_call', params: [{ to, data }, 'latest'] })

/** The reads a row still needs, cheapest information first; each knows how to store its answer. */
function needsFor(rows, now) {
  const jobs = []
  const seen = new Set()
  const once = (key, fn) => {
    if (seen.has(key)) return
    seen.add(key)
    fn()
  }
  for (const r of rows) {
    once('meta:' + r.token, () => {
      const m = memo.meta.get(r.token)
      if (m && !(m.failedAt && now - m.failedAt > RETRY_MS)) return
      if (QUOTES.has(r.token)) return
      jobs.push({
        calls: [call(r.token, SEL.name), call(r.token, SEL.symbol)],
        store: ([n, s]) => {
          const name = stringish(n)
          const symbol = stringish(s)
          memo.meta.set(r.token, name || symbol ? { name, symbol } : { failedAt: now })
        },
      })
    })
    once('pair:' + r.pair, () => {
      if (QUOTES.has(r.pair) || memo.meta.has(r.pair)) return
      jobs.push({
        calls: [call(r.pair, SEL.symbol)],
        store: ([s]) => {
          const symbol = stringish(s)
          memo.meta.set(r.pair, symbol ? { name: null, symbol } : { failedAt: now })
        },
      })
    })
    once('tx:' + r.tx, () => {
      if (memo.from.has(r.tx)) return
      jobs.push({
        calls: [{ method: 'eth_getTransactionByHash', params: [r.tx] }],
        store: ([t]) => {
          // The nonce the sender signed this transaction with: the exposure tag and its count come from it.
          if (t?.result?.from) memo.from.set(r.tx, { from: lower(t.result.from), nonce: num(t.result.nonce) })
        },
      })
    })
    once('launch:' + r.token, () => {
      if (!launchDeployed() || memo.launch.has(r.token) || QUOTES.has(r.token)) return
      // Montra's hook pools are opened by Montra's launchpad in the transaction that deploys the coin, and
      // PlatomusLaunch opens only v3 pools, so such a coin cannot be one of ours: no read spent on it.
      if (r.hooks === MONTRA_HOOK) return
      jobs.push({
        calls: [call(ADDR.launch.address, encodeCall(SEL.indexOfCoin, ['address'], [r.token]))],
        store: ([x]) => {
          if (x?.result && x.result !== '0x') memo.launch.set(r.token, BigInt(x.result) !== 0n)
        },
      })
    })
    once('liq:' + r.id, () => {
      const l = memo.liq.get(r.id)
      if (l && now - l.at < LIQ_TTL_MS) return
      if (r.version === 'v4') {
        jobs.push({
          calls: [call(ADDR.v4StateView, encodeCall(SEL.getLiquidity, ['bytes32'], [r.id]))],
          store: ([x]) => {
            if (x?.result) memo.liq.set(r.id, { value: { inRange: BigInt(x.result) > 0n, held: null }, at: now })
          },
        })
      } else {
        // The pair's balance is only worth reading when we can name and price the pair.
        const priced = QUOTES.has(r.pair) && r.pair !== ZERO
        jobs.push({
          calls: priced
            ? [call(r.id, SEL.liquidity), call(r.pair, encodeCall(SEL.balanceOf, ['address'], [r.id]))]
            : [call(r.id, SEL.liquidity)],
          store: ([l, b]) => {
            if (!l?.result || l.result === '0x') return
            const held = priced && b?.result && b.result !== '0x' ? BigInt(b.result).toString() : null
            memo.liq.set(r.id, { value: { inRange: BigInt(l.result) > 0n, held }, at: now })
          },
        })
      }
    })
  }
  return jobs
}

/** Run jobs four calls a request, oldest job first, until the budget is spent. True when every job ran. */
async function runJobs(jobs, deadline) {
  let i = 0
  while (i < jobs.length) {
    if (Date.now() > deadline) return false
    const batch = []
    let n = 0
    while (i < jobs.length && (n === 0 || n + jobs[i].calls.length <= 4)) {
      batch.push(jobs[i])
      n += jobs[i].calls.length
      i++
    }
    let raw
    try {
      raw = await send(batch.flatMap((j) => j.calls))
    } catch {
      return false
    }
    let k = 0
    for (const j of batch) {
      const part = raw.slice(k, k + j.calls.length)
      k += j.calls.length
      try {
        j.store(part)
      } catch {
        /* one malformed answer leaves that cell n/a, nothing else */
      }
    }
  }
  return true
}

function stringish(r) {
  const data = r?.result
  if (!data || data === '0x' || r.error) return null
  try {
    const s = decodeParams(['string'], data)[0]
    if (s) return String(s).slice(0, 64)
  } catch {
    /* bytes32 below */
  }
  const h = String(data).replace(/^0x/, '').slice(0, 64).replace(/(00)+$/, '')
  let out = ''
  for (let i = 0; i < h.length; i += 2) {
    const c = parseInt(h.substr(i, 2), 16)
    if (c >= 32 && c < 127) out += String.fromCharCode(c)
  }
  return out || null
}

async function hypeUsd(now) {
  if (memo.hypeUsd.at && now - memo.hypeUsd.at < 60_000) return memo.hypeUsd.value
  try {
    const [r] = await send([{ method: 'eth_call', params: [HYPE_USD_CALL, 'latest'] }])
    memo.hypeUsd = { value: r?.result ? hypeUsdFromSqrt(decodeParams(HYPE_USD_SLOT0, r.result)[0]) : null, at: now }
  } catch {
    memo.hypeUsd = { value: null, at: now }
  }
  return memo.hypeUsd.value
}

// ------------------------------------------------------------------ shaping

function metaOf(addr) {
  const q = QUOTES.get(addr)
  if (q) return { address: addr, name: q.symbol === 'USDC' ? 'USD Coin' : 'Hyperliquid', symbol: q.symbol }
  const m = memo.meta.get(addr)
  return { address: addr, name: m?.name ?? null, symbol: m?.symbol ?? null }
}

/**
 * The deployer's key exposure, by exposure.js's own rule, from the transaction itself.
 *
 * The deployer SENT the transaction that opened the pool, so its nonce was at
 * least that transaction's nonce plus one, and an account that sends has no
 * code of its own (EIP-3607; a 7702 delegation still classes by its nonce).
 * That is classify({ nonce, code: '0x' }) with no further read, and it is
 * exactly what eth_getTransactionCount would say, give or take the later
 * transactions. `nonce` is reported as the deploy transaction's position:
 * 1 means opening this pool was the first thing the account ever sent here.
 */
export function exposureOfSender(sent) {
  if (!sent || !Number.isSafeInteger(sent.nonce)) return null
  const r = classify({ nonce: hex(sent.nonce + 1), code: '0x' })
  return r ? { state: r.state, nonce: r.nonce } : null
}

/** One row as the page gets it. Anything unread is null, and the page prints n/a. */
export function shape(r, usd) {
  const sent = memo.from.get(r.tx) || null
  const deployer = sent?.from || null
  const l = memo.liq.get(r.id)?.value || null
  const q = QUOTES.get(r.pair)
  let pairHeld = null
  let liquidityUsd = null
  if (l?.held && q) {
    pairHeld = Number(BigInt(l.held)) / 10 ** q.decimals
    const per = q.usd === 'par' ? 1 : usd
    // Both sides of a pool are worth the same at its own price, so the side we can price, doubled.
    liquidityUsd = per ? pairHeld * 2 * per : null
  }
  return {
    id: r.id,
    version: r.version,
    block: r.block,
    ts: r.ts,
    tx: r.tx,
    token: metaOf(r.token),
    pair: metaOf(r.pair),
    fee: r.fee,
    tickSpacing: r.tickSpacing,
    hooks: r.hooks,
    venue: venueOf(r),
    deployer,
    exposure: exposureOfSender(sent),
    liquidity: l ? { inRange: l.inRange, pairHeld, usd: liquidityUsd } : null,
    platomus: memo.launch.has(r.token) ? memo.launch.get(r.token) : launchDeployed() ? null : false,
  }
}

// ------------------------------------------------------------------ builds

/** The live head feed: extend from scannedTo, or walk back on a cold instance. */
async function refreshHead() {
  const head = num(await one('eth_blockNumber', []))
  if (!feed.scannedTo) {
    const w = await walkBack(head, LIMIT)
    feed.rows = w.rows
    feed.floorBlock = w.reachedBlock
    feed.hasMore = w.hasMore
  } else if (head > feed.scannedTo) {
    // A long sleep can leave a gap wider than is worth reading; start over from head then.
    if (head - feed.scannedTo > 200_000) {
      feed.scannedTo = 0
      return refreshHead()
    }
    const fresh = await poolsBetween(feed.scannedTo + 1, head)
    const ids = new Set(feed.rows.map((r) => r.id))
    feed.rows = [...fresh.filter((r) => !ids.has(r.id)), ...feed.rows].sort(newestFirst).slice(0, KEEP)
  }
  feed.scannedTo = Math.max(feed.scannedTo, head)
  return head
}

async function enrich(rows, deadline) {
  const now = Date.now()
  return runJobs(needsFor(rows, now), deadline)
}

/** Platomus launches: the launchpad's own rows name each pool, PoolCreated gives its block and transaction. */
async function launchRows(want) {
  if (!launchDeployed()) return { rows: [], total: 0 }
  const [c] = await send([call(ADDR.launch.address, SEL.count)])
  const total = c?.result && c.result !== '0x' ? Number(BigInt(c.result)) : 0
  if (!total) return { rows: [], total: 0 }
  const head = num(await one('eth_blockNumber', []))
  const logs = await logsOver(V3_FILTER, ADDR.launch.deployBlock, head)
  const rows = logs.map(fromV3Log).filter(Boolean).sort(newestFirst)
  const kept = []
  for (const r of rows) {
    if (kept.length >= want) break
    if (!memo.launch.has(r.token)) {
      const [x] = await send([call(ADDR.launch.address, encodeCall(SEL.indexOfCoin, ['address'], [r.token]))])
      if (x?.result && x.result !== '0x') memo.launch.set(r.token, BigInt(x.result) !== 0n)
    }
    if (memo.launch.get(r.token)) kept.push(r)
  }
  return { rows: kept, total, head }
}

/**
 * The answer for one request.
 *   mode 'all'       the live feed, newest LIMIT rows
 *   before=<block>   older rows, strictly below that block (Older on the page)
 *   only=platomus    pools opened by PlatomusLaunch
 *   only=v3          Uniswap v3 pools only, over about three days
 */
export async function build({ before = null, only = null } = {}) {
  const deadline = Date.now() + BUDGET_MS
  const t0 = Date.now()
  let head
  let rows
  let hasMore = false
  let launches = null

  if (only === 'v3') {
    // v3 pools are rare here (25 in the million blocks to 18,638,936), so the v3 chip gets its own
    // address-filtered read over a long window instead of paging through a few hundred v4 pools.
    head = num(await one('eth_blockNumber', []))
    const logs = await logsOver(V3_FILTER, Math.max(1, head - V3_SPAN), head)
    rows = logs.map(fromV3Log).filter(Boolean).sort(newestFirst).slice(0, LIMIT)
  } else if (only === 'platomus') {
    const l = await launchRows(LIMIT)
    head = l.head ?? num(await one('eth_blockNumber', []))
    rows = l.rows
    launches = l.total
  } else if (before) {
    head = num(await one('eth_blockNumber', []))
    const w = await walkBack(Math.min(before - 1, head), LIMIT)
    rows = w.rows
    hasMore = w.hasMore
  } else {
    if (!feed.pending) feed.pending = refreshHead().finally(() => (feed.pending = null))
    head = await feed.pending
    rows = feed.rows.slice(0, LIMIT)
    hasMore = feed.hasMore || feed.rows.length > LIMIT
  }

  const complete = await enrich(rows, deadline)
  const usd = await hypeUsd(Date.now())
  return {
    ok: true,
    mode: only || (before ? 'older' : 'live'),
    head,
    generatedAt: Math.floor(Date.now() / 1000),
    tookMs: Date.now() - t0,
    complete,
    hypeUsd: usd,
    launches,
    launchDeployed: launchDeployed(),
    oldestBlock: rows.length ? rows[rows.length - 1].block : null,
    hasMore,
    rows: rows.map((r) => shape(r, usd)),
  }
}

export async function serve(req, res, url, json) {
  if (req.method !== 'GET' && req.method !== 'HEAD') return json(res, 405, { error: 'GET only' })
  const beforeRaw = url.searchParams.get('before')
  const only = url.searchParams.get('only')
  if (beforeRaw !== null && !/^\d{1,12}$/.test(beforeRaw)) return json(res, 400, { error: 'before must be a block number' })
  if (only !== null && only !== 'platomus' && only !== 'v3') return json(res, 400, { error: 'only takes platomus or v3' })
  try {
    const out = await build({ before: beforeRaw ? Number(beforeRaw) : null, only })
    // Older pages change only in their liquidity and exposure cells; the live feed moves every few seconds.
    const seconds = out.mode === 'older' ? 60 : out.mode === 'live' ? 4 : 15
    const headers = out.complete
      ? { 'cache-control': `public, max-age=0, s-maxage=${seconds}, stale-while-revalidate=${seconds * 8}` }
      : { 'cache-control': 'public, max-age=0, s-maxage=2' }
    return json(res, 200, out, headers)
  } catch (err) {
    // Never cache a failure as though it were a quiet chain.
    return json(res, 200, { ok: false, error: String(err?.message || err).slice(0, 200), rows: [] }, { 'cache-control': 'no-store' })
  }
}

// ------------------------------------------------------------ token page

/** How far back the token page fallback looks for a pool: about fifteen hours. */
const TOKEN_SPAN = 500_000
const word = (a) => '0x' + lower(a).replace(/^0x/, '').padStart(64, '0')
const Q192 = 2 ** 192

/**
 * Price of currency0 in currency1 units from a sqrt price, decimals applied.
 * Floating point on purpose: this is a display price, never an amount signed.
 */
export function price0In1(sqrtPriceX96, d0, d1) {
  const s = Number(BigInt(sqrtPriceX96))
  if (!(s > 0)) return null
  const p = ((s * s) / Q192) * 10 ** (d0 - d1)
  return Number.isFinite(p) && p > 0 ? p : null
}

/**
 * The token page's last fallback, after both aggregators, the universe cache
 * and the launchpad came back empty: a pool the radar shows minutes after it
 * opened is not in GeckoTerminal yet, and "no market" was what a click from
 * /radar landed on. Four single topic, address filtered eth_getLogs (an OR of
 * topics is capped at 100,000 blocks on this node) find the token's v3 and v4
 * pools of the last ~15 hours; each is read live and shaped like a market row,
 * priced from its own sqrt price against HYPE or USDC only. No volume, no
 * change: there is no history here, and the rows say zero rather than guess.
 */
export async function marketsForToken(address) {
  const addr = lower(address)
  if (!/^0x[0-9a-f]{40}$/.test(addr) || QUOTES.has(addr)) return []
  const head = num(await one('eth_blockNumber', []))
  const from = Math.max(1, head - TOKEN_SPAN)
  const t = word(addr)
  const logs = [
    ...(await logsOver({ address: ADDR.v4PoolManager, topics: [TOPIC.initialize, null, t] }, from, head)),
    ...(await logsOver({ address: ADDR.v4PoolManager, topics: [TOPIC.initialize, null, null, t] }, from, head)),
    ...(await logsOver({ address: ADDR.uniV3Factory, topics: [TOPIC.poolCreated, t] }, from, head)),
    ...(await logsOver({ address: ADDR.uniV3Factory, topics: [TOPIC.poolCreated, null, t] }, from, head)),
  ]
  const pools = logs
    .map((l) => (lower(l.address) === lower(ADDR.v4PoolManager) ? fromV4Log(l) : fromV3Log(l)))
    .filter(Boolean)
    .sort(newestFirst)
    .slice(0, 6)
  if (!pools.length) return []

  const other = (p) => (p.currency0 === addr ? p.currency1 : p.currency0)
  const others = [...new Set(pools.map(other))]
  const metaCalls = [call(addr, SEL.name), call(addr, SEL.symbol), call(addr, SEL.decimals), call(addr, SEL.totalSupply)]
  for (const o of others) metaCalls.push(call(o, SEL.symbol), call(o, SEL.decimals))
  const stateCalls = pools.flatMap((p) =>
    p.version === 'v4'
      ? [
          call(ADDR.v4StateView, encodeCall(SEL.getSlot0, ['bytes32'], [p.id])),
          call(ADDR.v4StateView, encodeCall(SEL.getLiquidity, ['bytes32'], [p.id])),
        ]
      : [call(p.id, SEL.slot0), QUOTES.has(other(p)) ? call(other(p), encodeCall(SEL.balanceOf, ['address'], [p.id])) : call(p.id, SEL.liquidity)],
  )
  const raw = await send([...metaCalls, ...stateCalls])
  const usd = await hypeUsd(Date.now())
  const ok = (r) => (r?.result && r.result !== '0x' ? r.result : null)

  const name = stringish(raw[0])
  const symbol = stringish(raw[1]) || '?'
  const decimals = ok(raw[2]) ? Number(decodeParams(['uint8'], raw[2].result)[0]) : 18
  const supply = ok(raw[3]) ? Number(BigInt(raw[3].result)) / 10 ** decimals : null
  const om = new Map()
  others.forEach((o, i) => {
    const q = QUOTES.get(o)
    const sym = q?.symbol || stringish(raw[4 + 2 * i]) || '?'
    const dec = q?.decimals ?? (ok(raw[5 + 2 * i]) ? Number(decodeParams(['uint8'], raw[5 + 2 * i].result)[0]) : 18)
    om.set(o, { symbol: sym, decimals: dec })
  })

  const base = 4 + 2 * others.length
  const out = []
  pools.forEach((p, i) => {
    const s0 = raw[base + 2 * i]
    const extra = raw[base + 2 * i + 1]
    if (!ok(s0)) return
    const sqrt = decodeParams(['uint160'], s0.result.slice(0, 66))[0]
    const o = other(p)
    const meta = om.get(o)
    const tokenIs0 = p.currency0 === addr
    const p01 = price0In1(sqrt, tokenIs0 ? decimals : meta.decimals, tokenIs0 ? meta.decimals : decimals)
    const priceInQuote = p01 === null ? null : tokenIs0 ? p01 : 1 / p01
    const q = QUOTES.get(o)
    const per = q ? (q.usd === 'par' ? 1 : usd) : null
    const priceUsd = priceInQuote !== null && per ? priceInQuote * per : null
    let liquidityUsd = null
    if (p.version === 'v3' && q && per && ok(extra)) liquidityUsd = (Number(BigInt(extra.result)) / 10 ** q.decimals) * 2 * per
    const venue = venueOf(p)
    out.push({
      id: p.id,
      kind: p.version,
      dex: p.version === 'v3' ? DEX_V3 : p.hooks === MONTRA_HOOK ? DEX_MONTRA : DEX_V4,
      name: `${symbol} / ${meta.symbol}`,
      fee: p.fee === DYNAMIC_FEE ? null : p.fee,
      createdAt: p.ts ? p.ts * 1000 : null,
      ageDays: p.ts ? Math.max(0, Math.floor((Date.now() / 1000 - p.ts) / 86_400)) : null,
      base: { address: addr, symbol, name: name || symbol, img: null },
      quote: { address: o, symbol: meta.symbol, name: meta.symbol, img: null },
      priceUsd,
      priceNative: null,
      priceInQuote,
      quotePriceUsd: per,
      fdvUsd: priceUsd !== null && supply !== null ? priceUsd * supply : null,
      marketCapUsd: priceUsd !== null && supply !== null ? priceUsd * supply : null,
      liquidityUsd,
      change: { m5: 0, h1: 0, h6: 0, h24: 0 },
      volume: { m5: 0, h1: 0, h6: 0, h24: 0 },
      trades: { h1: 0, h6: 0, h24: 0 },
      // Where this row came from, so nothing implies an aggregator agreed with it.
      radar: { block: p.block, tx: p.tx, venue: venue.label, hook: venue.hook },
    })
  })
  return out
}

// ------------------------------------------------------------------ RSS feed
//
// /radar.xml - the same answer as /ix/radar as RSS 2.0, so a feed reader or an
// agent can follow new pools without polling JSON. ?only=platomus and ?only=v3
// work as they do on /ix/radar. One item per pool, keyed by the pool id, linked
// to its token page. Every figure is the row's own; an unread one is n/a.

const xmlEsc = (s) =>
  String(s ?? '')
    // Characters XML 1.0 refuses outright: a token name is whatever its deployer typed.
    .replace(/[\u0000-\u0008\u000B\u000C\u000E-\u001F￾￿]/g, '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;')

const shortAddr = (a) => (a ? `${a.slice(0, 6)}...${a.slice(-4)}` : 'n/a')
const nameOf = (m) => (m?.symbol ? m.symbol : shortAddr(m?.address))
const utc = (ts) => new Date(ts * 1000).toISOString().replace('T', ' ').slice(0, 19) + ' UTC'

/** One radar row as its plain feed sentences. */
export function feedLines(row) {
  const lines = []
  const v = row.venue || {}
  const hook = v.hook ? `, ${v.hook}` : row.version === 'v4' && v.hooked === false ? ', no hook' : ''
  lines.push(`Uniswap ${row.version} pool, ${v.label || 'n/a'}${hook}.`)
  lines.push(`Token ${row.token?.name ? `${row.token.name} ` : ''}(${row.token?.address || 'n/a'}) against ${nameOf(row.pair)}.`)
  lines.push(`Opened in block ${Number(row.block).toLocaleString('en-US')}${row.ts ? ` at ${utc(row.ts)}` : ''}, transaction ${row.tx}.`)
  if (row.deployer && row.exposure) {
    const n = row.exposure.nonce
    lines.push(
      n === 1
        ? `Deployer ${row.deployer}: opening this pool was its first transaction on Elysium, and its public key went on chain with it.`
        : `Deployer ${row.deployer}: this was its transaction number ${n.toLocaleString('en-US')} on Elysium, so its public key was already on chain.`,
    )
  } else {
    lines.push('Deployer: n/a (not read yet).')
  }
  const l = row.liquidity
  if (!l) lines.push('Liquidity: n/a (not read yet).')
  else if (row.version === 'v3') {
    const held = l.pairHeld === null ? 'n/a' : `${l.pairHeld.toLocaleString('en-US', { maximumFractionDigits: 4 })} ${nameOf(row.pair)} held`
    const usd = l.usd === null ? '' : `, about $${Math.round(l.usd).toLocaleString('en-US')} counting both sides`
    lines.push(`Liquidity: ${held}${usd}.`)
  } else lines.push(`Liquidity in range: ${l.inRange === true ? 'yes' : l.inRange === false ? 'no' : 'n/a'}.`)
  if (row.platomus === true) lines.push('Opened by PlatomusLaunch.')
  return lines
}

export const FEED_TITLES = Object.freeze({
  all: 'Platomus Radar: new pools on Elysium',
  platomus: 'Platomus Radar: Platomus launches',
  v3: 'Platomus Radar: Uniswap v3 pools on Elysium',
})

/** A /ix/radar answer as an RSS 2.0 document. `origin` is the site, without a trailing slash. */
export function feedXml(out, { origin = 'https://platomus.com', only = null } = {}) {
  const self = `${origin}/radar.xml${only ? `?only=${only}` : ''}`
  const built = new Date((out.generatedAt || Math.floor(Date.now() / 1000)) * 1000).toUTCString()
  const items = (out.rows || []).map(
    (r) => `    <item>
      <title>${xmlEsc(`${nameOf(r.token)} / ${nameOf(r.pair)} opened, ${r.venue?.label || r.version}${r.venue?.hook ? `, ${r.venue.hook}` : ''}`)}</title>
      <link>${xmlEsc(`${origin}/pools/${r.token?.address}`)}</link>
      <guid isPermaLink="false">${xmlEsc(`elysium-pool-${r.id}`)}</guid>${r.ts ? `\n      <pubDate>${new Date(r.ts * 1000).toUTCString()}</pubDate>` : ''}
      <category>${xmlEsc(r.version)}</category>
      <description>${xmlEsc(feedLines(r).join(' '))}</description>
    </item>`,
  )
  return `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">
  <channel>
    <title>${xmlEsc(FEED_TITLES[only || 'all'])}</title>
    <link>${xmlEsc(`${origin}/radar`)}</link>
    <atom:link href="${xmlEsc(self)}" rel="self" type="application/rss+xml"/>
    <description>Every Uniswap v3 and v4 pool as it opens on Elysium, read from the chain (PoolCreated and Initialize logs), newest first. Head block ${Number(out.head || 0)}. A new pool is a fact on chain, not a recommendation.</description>
    <language>en</language>
    <lastBuildDate>${built}</lastBuildDate>
    <ttl>1</ttl>
${items.join('\n')}
  </channel>
</rss>
`
}

export async function serveFeed(req, res, url, send) {
  const text = { 'content-type': 'text/plain; charset=utf-8', 'cache-control': 'no-store' }
  if (req.method !== 'GET' && req.method !== 'HEAD') return send(res, 405, 'GET only', text)
  const only = url.searchParams.get('only')
  if (only !== null && only !== 'platomus' && only !== 'v3') return send(res, 400, 'only takes platomus or v3', text)
  let out = null
  try {
    out = await build({ only })
  } catch {
    out = null
  }
  // Never cache a failure as though it were a quiet chain.
  if (!out?.ok) return send(res, 503, 'The radar did not answer. Try again in a moment.', text)
  const host = String(req.headers['x-forwarded-host'] || req.headers.host || '')
  const local = /^(localhost|127\.0\.0\.1)(:\d+)?$/.test(host)
  const origin = local ? `http://${host}` : /^[a-z0-9.-]+$/i.test(host) ? `https://${host}` : 'https://platomus.com'
  const seconds = out.complete ? 30 : 5
  return send(res, 200, feedXml(out, { origin, only }), {
    'content-type': 'application/rss+xml; charset=utf-8',
    'cache-control': `public, max-age=0, s-maxage=${seconds}, stale-while-revalidate=${seconds * 8}`,
  })
}
