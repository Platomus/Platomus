# Changelog

Dates in UTC.

## 7 Dec 2026
- **Radar RSS feed:** [platomus.com/radar.xml](https://platomus.com/radar.xml), the radar as RSS 2.0, one item per pool
  keyed by its pool id. `?only=v3` and `?only=platomus` work as on the JSON answer.
- This repository: the radar code ([radar/](radar)) with [tools/radar.mjs](tools/radar.mjs), the contract tests
  ([solidity/test/](solidity/test), 197 Foundry tests with forge-std as a submodule) and Node tests for pq/ and
  radar/ ([test/](test)).
- Fork tests: the router and launch fork tests traded through BOZO/USDC 0.01% and WHYPE/BUGCAT 0.01%, both emptied by
  7 Dec (no liquidity in range), and failed with the router's `ZeroAmount()`. They now use the first of a few live
  Uniswap v3 pools with liquidity in range at the fork block and say which one they used. Against live Elysium at
  block 19,348,731 (7 Dec, 15:28 UTC): 22 of 22 fork tests pass.

## 6 Dec 2026
- **Radar:** [platomus.com/radar](https://platomus.com/radar) lists new Uniswap v3 and v4 pools on Elysium as they open,
  with the venue, the hook, a liquidity reading and the deployer's key exposure. JSON at `/ix/radar`. Token pages fall
  back to the chain's own logs for pools no market data source has listed yet.
- **The pass is burn only:** every 24-hour pass now burns 10,000 PLATOMUS, sent from the buyer's wallet to the dead
  address. The owner closed the 0.0001 HYPE path on PlatomusPass (`setHypeOpen(false)`). Passes already bought keep
  their end time. [notes/the-pass.md](notes/the-pass.md), [tools/pass-check.mjs](tools/pass-check.mjs).

## 4 Dec 2026
- **Key exposure check** on [platomus.com/quantum](https://platomus.com/quantum): any address classed as exposed, hidden or
  contract from two reads (nonce and code). The same rule is in [tools/exposure-check.mjs](tools/exposure-check.mjs).
- **Elysium exposure board:** every PLATOMUS holder classed the same way, rebuilt from the token's Transfer logs and matched
  to its total supply.
- **Clan exposure** and **sealed clan memos** on clan profiles.
- This repository: [pq/](pq) (the sealing code the site runs), [notes/post-quantum.md](notes/post-quantum.md),
  [tools/seal-roundtrip.mjs](tools/seal-roundtrip.mjs) and [tools/exposure-check.mjs](tools/exposure-check.mjs).

## 3 Dec 2026
- **Sealed notes:** RFC 10024 reader keys and notes sealed with X25519MLKEM768, on the Rfc10024 directory on Elysium.
  Clan profiles show which members hold a reader key.
- **Hybrid TLS:** platomus.com and the Elysium RPC negotiate X25519MLKEM768 in TLS 1.3.
- **TOKOS and PLATOMUS markets** show and quote on the terminal.
- **PLATOMUS trading fee on Montra** lowered from 5% to 4%: 3.6% to the creator wallet and 0.4% to Montra. It can fall to
  1.8% and never rises. Creator fees are not the pass buyback.

## 2 Dec 2026
- **Contracts deployed** to Elysium and verified on Sourcify with an exact match: Keys, Lens, Router, V4Router and Launch,
  then PlatomusPass.
- **PlatomusPass live:** a 24 hour pass per wallet, paid with 0.0001 HYPE or by burning 10,000 PLATOMUS. Viewing is free.
- **PLATOMUS token:** [`0x21c03e66152bcc2e9216F8334E20F30EC7aa8cDe`](https://elysium.kinetiq.xyz/explorer/address/0x21c03e66152bcc2e9216F8334E20F30EC7aa8cDe),
  launched on Montra.
- **Clan #1**, the Platomus clan, founded at block 15,496,641.
- **Order routing:** a Uniswap v4 venue counts only when its other side is the token being bought.
- **Token logos** matched by address, never by symbol, so a copycat token named HYPE cannot borrow the real logo.
