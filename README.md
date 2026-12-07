<img src="assets/banner.png" alt="Platomus: the golden mean of liquidity" width="100%">

<table>
<tr>
<td width="96"><img src="assets/platomus.png" width="88" alt="Platomus"></td>
<td>
<b>Platomus</b> is a liquidity terminal and a home for liquidity clans on Elysium.<br>
<i>Not too wide, not too narrow.</i>
</td>
</tr>
</table>

**Website** · [platomus.com](https://platomus.com)<br>
**Launch app** · [platomus.com/pools](https://platomus.com/pools)<br>
**Docs** · [platomus.com/docs](https://platomus.com/docs)<br>
**X** · [x.com/UsePlatomus](https://x.com/UsePlatomus)

> **PLATOMUS token**
>
> **CA:** [`0x21c03e66152bcc2e9216F8334E20F30EC7aa8cDe`](https://elysium.kinetiq.xyz/explorer/address/0x21c03e66152bcc2e9216F8334E20F30EC7aa8cDe)
>
> Elysium, chain id 99901. Buy on [platomus.com](https://montramarkets.xyz/token/0x21c03e66152bcc2e9216f8334e20f30ec7aa8cde). This is the only Platomus token: the same address is on
> [platomus.com](https://platomus.com) and [x.com/UsePlatomus](https://x.com/UsePlatomus). Anything else is not it.

## The idea

Concentrated liquidity is a question of the mean. Too wide and your capital sleeps; too narrow and price walks out of
your range. Platomus lays a range out as a ladder of tick-aligned bins and mints the whole ladder in one transaction,
straight to Uniswap, in your name. Around that liquidity it builds clans: key markets, member revenue, on-chain notes,
and a world map where territory is pledged liquidity, not profit.

Every number on screen is read from the chain. Where a number cannot be derived, the page says n/a and why.

## On chain

Elysium, chain id `99901`, gas in HYPE. All six contracts are verified on Sourcify with an exact match.

**PlatomusKeys** · [`0xD53FB845FB102ccA4A436F6c2c46DE6E3E8e3789`](https://elysium.kinetiq.xyz/explorer/address/0xD53FB845FB102ccA4A436F6c2c46DE6E3E8e3789)<br>
Key markets for clans and traders, member revenue, notes and pledges. See [notes/key-markets.md](notes/key-markets.md).

**PlatomusPass** · [`0xb61a09a850b4B7a01203ffb8d0e2799314aFf1E0`](https://elysium.kinetiq.xyz/explorer/address/0xb61a09a850b4B7a01203ffb8d0e2799314aFf1E0)<br>
The 24-hour pass for acting on the app: 10,000 PLATOMUS burned straight to the dead address, the only way in since
6 December 2026 (the 0.0001 HYPE path is closed). See [notes/the-pass.md](notes/the-pass.md).

**PlatomusLaunch** · [`0xBe9e24095e97E3278679f40f9A7b0d5e14eaB6b2`](https://elysium.kinetiq.xyz/explorer/address/0xBe9e24095e97E3278679f40f9A7b0d5e14eaB6b2)<br>
A fixed-supply coin and its Uniswap v3 pool in one transaction, paired against any token on Elysium. At least half the
supply goes into the pool; the coin has no owner and no mint function.

**PlatomusRouter** · [`0x03a0c5d77db47EaB7411467c71A7489aa05dF6eE`](https://elysium.kinetiq.xyz/explorer/address/0x03a0c5d77db47EaB7411467c71A7489aa05dF6eE)<br>
**PlatomusV4Router** · [`0xC074ecAD0d07f8D4112E96E7c147f66434D7f5B9`](https://elysium.kinetiq.xyz/explorer/address/0xC074ecAD0d07f8D4112E96E7c147f66434D7f5B9)<br>
Single-hop market orders through Uniswap v3 and v4. The app quotes every venue first and sends the order to the one
that pays most.

**PlatomusLens** · [`0x75fd014bc80685Bc5E93473e8a7D40CC496a55e5`](https://elysium.kinetiq.xyz/explorer/address/0x75fd014bc80685Bc5E93473e8a7D40CC496a55e5)<br>
Read-only batch reads. Every function is view.

Deploy blocks, explorer and Sourcify links: [chain/elysium.json](chain/elysium.json). ABIs: [abi/](abi).

## Post quantum

TLS 1.3 to platomus.com and to the Elysium RPC negotiates **X25519MLKEM768**, the hybrid of ML-KEM-768 (NIST FIPS 203)
and X25519. On [platomus.com/quantum](https://platomus.com/quantum) a wallet can publish an RFC 10024 reader key and
receive **sealed notes**: sealed in the sender's browser, carried by Elysium only as sealed bytes, opened only by the
recipient's reader key. The same page checks whether any address's public key is on chain yet.

Wallet signatures on Elysium stay secp256k1. The chain sets that, and Platomus says so plainly. The model, the envelope
and what stays public: [notes/post-quantum.md](notes/post-quantum.md). The code the site runs: [pq/](pq).

## Radar

[platomus.com/radar](https://platomus.com/radar) lists every Uniswap v3 and v4 pool as it opens on Elysium, newest first,
read from the chain itself: `PoolCreated` on the v3 factory and `Initialize` on the v4 PoolManager. Each row names the
token and its pair, the venue (fee tier, and for v4 whether a hook sits on the pool), the block and UTC time, a cheap
liquidity reading, and the deployer with its key exposure: tx 1 means opening the pool was the account's first act on
Elysium. Unread cells say n/a. The same answer is JSON at [platomus.com/ix/radar](https://platomus.com/ix/radar) and
RSS 2.0 at [platomus.com/radar.xml](https://platomus.com/radar.xml) (both take `?only=v3` or `?only=platomus`).

The public node refuses an answer of more than 10,000 logs, so the walk pages backwards in windows and halves any
window the node refuses; after the first walk it reads only new blocks. The code is [radar/radar.js](radar/radar.js)
with its small helpers in [radar/lib/](radar/lib), and [test/radar.test.mjs](test/radar.test.mjs) checks it against a
fake node. A new pool is a fact on chain, not a recommendation.

## In this repository

```
solidity/src/      the six contracts above, plus PlatomusCoin (what PlatomusLaunch deploys)
solidity/test/     197 Foundry tests: 175 unit, fuzz, invariant and regression, 22 fork
abi/               their ABIs, as JSON
chain/elysium.json addresses, deploy blocks, explorer and Sourcify links
notes/             the pass, key markets, ladders, post quantum
pq/                sealed notes: the X25519MLKEM768 group, the envelope, reader keys
radar/             the radar: new Uniswap v3 and v4 pools on Elysium, the code behind /radar and radar.xml
vendor/            the noble post quantum, curves, hashes, ciphers bundle (MIT)
test/              Node tests for pq/ and radar/ (node --test, no network)
tools/             pass-check.mjs: read any wallet's pass from Elysium, no keys needed
                   exposure-check.mjs: is an address's public key on chain yet
                   seal-roundtrip.mjs: seal a note and open it again, locally
                   radar.mjs: the newest pools on Elysium, or the same answer as RSS
CHANGELOG.md       what shipped, by day
```

Build and test the contracts with [Foundry](https://book.getfoundry.sh). forge-std is a submodule:

```bash
git submodule update --init
cd solidity && forge build && forge test
```

The fork tests (`*.fork.t.sol`) skip without a fork. Run them against live Elysium with:

```bash
forge test --match-path "test/*.fork.t.sol" --fork-url https://rpc.elysium.kinetiq.xyz
```

Run the Node tests (Node 20 or later, no dependencies, no network):

```bash
node --test
```

Check a pass:

```bash
node tools/pass-check.mjs 0xYourWallet
```

Check whether an address has exposed its public key, and seal a note locally:

```bash
node tools/exposure-check.mjs 0xYourWallet
node tools/seal-roundtrip.mjs "any text"
```

Follow new pools on Elysium from a terminal, or as RSS:

```bash
node tools/radar.mjs
node tools/radar.mjs --only=v3
node tools/radar.mjs --rss > radar.xml
```

The web app, the chain indexer and the X agent behind [x.com/UsePlatomus](https://x.com/UsePlatomus) are not part of
this repository.

## Before you act

Liquidity can lose value against holding the tokens, a range can go out of range, keys can fall in price, and any coin
launched through PlatomusLaunch can go to zero. Every transaction the app asks you to sign is simulated against live
state first, which catches a revert, not a bad trade. Nothing here is financial advice.

Security reports: [SECURITY.md](SECURITY.md). License: [MIT](LICENSE).

<sub>2026 Elysium Builders Camp</sub>
