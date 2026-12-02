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
The 24-hour pass for acting on the app: 0.0001 HYPE bought back as PLATOMUS and burned, or 10,000 PLATOMUS burned
straight to the dead address. See [notes/the-pass.md](notes/the-pass.md).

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

## In this repository

```
solidity/src/      the six contracts above, plus PlatomusCoin (what PlatomusLaunch deploys)
abi/               their ABIs, as JSON
chain/elysium.json addresses, deploy blocks, explorer and Sourcify links
notes/             the pass, key markets, ladders
tools/             pass-check.mjs: read any wallet's pass from Elysium, no keys needed
```

Build the contracts with [Foundry](https://book.getfoundry.sh):

```bash
cd solidity && forge build
```

Check a pass:

```bash
node tools/pass-check.mjs 0xYourWallet
```

The web app, the chain indexer and the X agent behind [x.com/UsePlatomus](https://x.com/UsePlatomus) are not part of
this repository.

## Before you act

Liquidity can lose value against holding the tokens, a range can go out of range, keys can fall in price, and any coin
launched through PlatomusLaunch can go to zero. Every transaction the app asks you to sign is simulated against live
state first, which catches a revert, not a bad trade. Nothing here is financial advice.

Security reports: [SECURITY.md](SECURITY.md). License: [MIT](LICENSE).

<sub>2026 Elysium Builders Camp</sub>
