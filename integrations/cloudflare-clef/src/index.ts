// Platomus Radar, read by Clef on Workers AI. Work in progress.
// GET /  ->  the newest pools from platomus.com/radar.xml, each with Clef's answers.
// Calls go through AI Gateway so every request is logged and can sit under a spend limit.

export interface Env {
  AI: Ai
  GATEWAY_ID: string
  RADAR_URL: string
}

type Pool = { title: string; link: string; text: string }

const QUESTIONS = {
  in_range: { type: 'noul', instructions: 'Does the feed say this pool has liquidity in range?' },
  first_tx: { type: 'noul', instructions: "Was opening this pool the deployer's first transaction on Elysium?" },
  pair: {
    type: 'choice',
    instructions: 'What is the token paired against?',
    criteria: { hype: 'HYPE or WHYPE', usd: 'USDC or another dollar token', other: 'any other token' },
  },
}

const unxml = (s: string) =>
  s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&amp;/g, '&')

const tag = (item: string, name: string) => unxml(item.match(new RegExp(`<${name}>([\\s\\S]*?)</${name}>`))?.[1] ?? '')

/** The first `n` items of the Radar RSS feed. */
export function parseRadar(xml: string, n: number): Pool[] {
  const items = xml.match(/<item>[\s\S]*?<\/item>/g) ?? []
  return items.slice(0, n).map((it) => ({ title: tag(it, 'title'), link: tag(it, 'link'), text: tag(it, 'description') }))
}

async function readPool(env: Env, pool: Pool) {
  const out = await env.AI.run(
    '@cf/cloudflare/clef' as any,
    { model: 'clef', state: `${pool.title}. ${pool.text}`, questions: QUESTIONS } as any,
    { gateway: { id: env.GATEWAY_ID, metadata: { app: 'platomus-radar', pool: pool.link } } },
  )
  return { ...pool, answers: (out as any).answers }
}

export default {
  async fetch(req: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(req.url)
    const n = Math.min(Math.max(Number(url.searchParams.get('n')) || 5, 1), 10)
    const cache = caches.default
    const key = new Request(`${url.origin}/radar?n=${n}`)
    const hit = await cache.match(key)
    if (hit) return hit

    const feed = await fetch(env.RADAR_URL, { headers: { accept: 'application/rss+xml' } })
    if (!feed.ok) return new Response('The radar did not answer.', { status: 503 })
    const pools = parseRadar(await feed.text(), n)
    const rows = await Promise.all(pools.map((p) => readPool(env, p)))

    const res = Response.json(
      { source: env.RADAR_URL, model: 'clef', pools: rows },
      { headers: { 'cache-control': 'public, max-age=30' } },
    )
    ctx.waitUntil(cache.put(key, res.clone()))
    return res
  },
} satisfies ExportedHandler<Env>
