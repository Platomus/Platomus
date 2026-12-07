// The Elysium addresses and small helpers the radar reads with. Chain id 99901, gas in HYPE.
// The same values the platomus.com app uses; chain/elysium.json holds the Platomus contracts.

import { encodeCall } from './abi.js'
import { selector } from './keccak.js'

export const CHAIN_ID = 99901

export const ADDR = {
  whype: '0xbA876237B0F021A6c6D852d6c26E107997cC5E81', // wrapped HYPE, 18 decimals
  usdc: '0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65', // 6 decimals

  // Uniswap v3, the canonical Elysium deployment
  uniV3Factory: '0x1707327F626496A7b5b3872e7E4d2879Df7d7a9f',

  // Uniswap v4 (developers.uniswap.org v4 deployments, Elysium table)
  v4PoolManager: '0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1',
  v4StateView: '0x27eD73aE0652fdCf71d6793412A7525f32bE9dfE',

  // PlatomusLaunch (solidity/src/PlatomusLaunch.sol). deployBlock is where a launch log walk starts.
  launch: { address: '0xBe9e24095e97E3278679f40f9A7b0d5e14eaB6b2', deployBlock: 15199768 },

  // The one HYPE/USD reference: the deepest WHYPE/USDC pool on Elysium, a Uniswap v4 pool read
  // through StateView.getSlot0(id). currency0 USDC (6dp), currency1 WHYPE (18dp).
  hypeUsdPoolId: '0x7bc032d75b742560db1a08dad3599623e39beae42856b592e132c0b498a62752',
}

// Market venue ids, as the app's market rows name them.
export const DEX_V3 = 'uniswap-v3-elysium'
export const DEX_V4 = 'uniswap-v4-elysium'
/** Montra's launchpad pools: Uniswap v4 pools in the canonical PoolManager with Montra's hook. */
export const DEX_MONTRA = 'montra'

export const NA = 'n/a'
/** v4's LPFeeLibrary.DYNAMIC_FEE_FLAG: the pool's hook sets the fee per swap. */
export const DYNAMIC_FEE_FLAG = 0x800000

/**
 * Fee tier in words: 3000 -> "0.3%", 100 -> "0.01%".
 *
 * A v4 pool whose fee field is 0x800000 has no fee tier at all: the flag says its hook decides the
 * fee on every swap. A static fee can never exceed 1,000,000 (100%), so anything at or past the
 * flag is the flag.
 */
export function feePct(feePpm) {
  if (!feePpm) return NA
  if (Number(feePpm) >= DYNAMIC_FEE_FLAG) return 'dynamic fee'
  const v = feePpm / 10_000
  return `${Number(v.toFixed(4))}%`
}

/**
 * HYPE/USD from the reference pool's sqrtPriceX96. sqrtPriceX96^2 / 2^192 is WHYPE wei per USDC
 * unit, so HYPE/USD = 1e12 * 2^192 / sqrtPriceX96^2. Integer until the last step, with a 6-decimal
 * scale folded in before the divide.
 */
export function hypeUsdFromSqrt(sqrtPriceX96) {
  const s = BigInt(sqrtPriceX96)
  if (s <= 0n) return null
  const scaled = ((1n << 192n) * 10n ** 12n * 10n ** 6n) / (s * s)
  const usd = Number(scaled) / 1e6
  // A pool that has been drained or mispriced must not price the whole board.
  return usd > 0.5 && usd < 10_000 ? usd : null
}

/** The one eth_call that reads the HYPE/USD reference, and how to decode it. */
export const HYPE_USD_CALL = { to: ADDR.v4StateView, data: encodeCall(selector('getSlot0(bytes32)'), ['bytes32'], [ADDR.hypeUsdPoolId]) }
export const HYPE_USD_SLOT0 = ['uint160', 'int24', 'uint24', 'uint24']
