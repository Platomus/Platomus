# Ladders

The terminal half of Platomus does not need a contract of its own to provide liquidity.

1. Pick a Uniswap v3 or v4 market on Elysium, a price range and a shape: **Spot** spreads the amount evenly,
   **Curve** puts the most near the current price, **Bid-Ask** puts the most furthest from it.
2. The app splits the range into tick-aligned bins and mints them all in **one transaction**, straight to Uniswap's own
   position managers, with **your address** as the recipient.
3. The positions land in your wallet. Platomus takes no cut of them and never holds them.

Every mint is simulated against live chain state first; only a transaction that passes asks for a signature.
