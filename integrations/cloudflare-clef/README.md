# Platomus Radar x Cloudflare Clef

**Work in progress.** Not deployed. Nothing here is live on platomus.com yet.

A small Cloudflare Worker that reads the [Platomus Radar](https://platomus.com/radar) feed
(`https://platomus.com/radar.xml`, every new Uniswap v3 and v4 pool on Elysium) and asks
[Clef](https://developers.cloudflare.com/workers-ai/models/clef/), Cloudflare's open-weight decision
model on Workers AI, a few fixed questions about each pool. The answers come back as probabilities,
not prose, so they can sort or filter the feed without a chat model in the loop.

Every Clef call goes through [AI Gateway](https://developers.cloudflare.com/ai-gateway/) with a
gateway id and request metadata, so usage is logged per app and per pool and can be capped with a
gateway spend rule.

## What it asks

| id         | type   | question                                                        |
| ---------- | ------ | --------------------------------------------------------------- |
| `in_range` | noul   | Does the feed say this pool has liquidity in range?             |
| `first_tx` | noul   | Was opening this pool the deployer's first transaction?         |
| `pair`     | choice | Is the token paired against HYPE, a dollar token, or something else? |

The feed itself stays the source of truth: every sentence Clef reads is one the Radar already
published from chain logs. Clef only turns those sentences into numbers.

## Files

- `src/index.ts`: the Worker. Fetches the feed, parses the newest items, calls
  `env.AI.run("@cf/cloudflare/clef", { model, state, questions }, { gateway })` per pool, caches the
  JSON answer for 30 seconds with the Cache API.
- `wrangler.jsonc`: the `AI` binding and two vars (`GATEWAY_ID`, `RADAR_URL`).

## Run it

```bash
npm install
npm run check   # tsc --noEmit against @cloudflare/workers-types
npm run dev     # wrangler dev --remote (needs your own Cloudflare account and an AI Gateway named in GATEWAY_ID)
```

`GET /?n=5` returns the newest five pools, each with `answers` keyed by the ids above.

## Status

- Typechecks.
- Ran locally with a stubbed `AI` binding against the live feed: parsing, caching and the
  gateway options are exercised; Clef's own answers are not, until it runs on Workers AI.
- Next: run it on Workers AI, show the answers on /radar, add a spend rule on the gateway.
