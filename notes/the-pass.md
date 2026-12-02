# The 24-hour pass

Every page of [platomus.com](https://platomus.com) reads without a wallet. Acting is what costs: a ladder, a market
order, a key trade, a coin launch, founding a clan or posting a note asks the wallet for a pass first.

## Two ways to pay

| Path | Price | Where it goes |
|---|---|---|
| `payWithHype()` | 0.0001 HYPE | Collects in PlatomusPass. `sweep()` sends it to the buyback wallet, which buys PLATOMUS and burns it. |
| `payWithBurn()` | 10,000 PLATOMUS | Sent from your wallet to `0x000000000000000000000000000000000000dEaD` in the same transaction. Live: the token is set on the pass. |

Either way `passUntil[wallet]` moves to `max(now, passUntil) + 24 hours`, so buying again adds a day on top.

## What the owner can and cannot do

- Can set the PLATOMUS token **once**; it can never change afterwards.
- Can change the HYPE price, but never above 0.01 HYPE; can change the pass length between 1 hour and 30 days
  (passes already bought keep their end time); can pause new passes; can point the sweep at another buyback wallet.
- Cannot take anything from a wallet: the burn path only moves the burn amount, only to the dead address, inside the
  buyer's own transaction. Ownership is two-step and cannot be renounced by accident.

## Check a wallet

```bash
node tools/pass-check.mjs 0xYourWallet
```
