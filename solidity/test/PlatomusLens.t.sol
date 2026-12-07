// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {PlatomusLens, PoolKey, IV3PositionManager, IV4PositionManager, IV3Pool} from "../src/PlatomusLens.sol";

/*
 * These run against a fork of Elysium mainnet (chain 99901), not against mocks.
 *
 * A lens is only useful if it agrees with the chain, so every test compares the
 * lens output against the same value read directly. A mock would happily agree
 * with itself and prove nothing.
 *
 *   forge test --match-contract PlatomusLensTest --fork-url $ELYSIUM_RPC_URL -vv
 */
interface IEnumerable {
    function totalSupply() external view returns (uint256);
    function tokenByIndex(uint256 index) external view returns (uint256);
}

contract PlatomusLensTest is Test {
    PlatomusLens lens;

    IV3PositionManager constant V3_POSM =
        IV3PositionManager(0xF025e0Fe9E331A0eF05c2ad3C4E9C64b625cda6f);
    IV4PositionManager constant V4_POSM =
        IV4PositionManager(0x1d1C51b9d07fD27d36412A2b66CC23D19Eb3E518);

    function setUp() public {
        lens = new PlatomusLens();
    }

    function _skipIfNoFork() internal returns (bool) {
        // block.chainid is 31337 when no fork url was supplied.
        if (block.chainid != 99901) {
            console.log("not forked onto Elysium (chainid %s); skipping", block.chainid);
            return true;
        }
        return false;
    }

    // ------------------------------------------------------------------ v3

    /// Find any address that currently holds a v3 position with liquidity, by
    /// walking the newest ids. Elysium's manager has minted under two thousand
    /// positions, so the walk goes through the enumerable index (newest last)
    /// instead of guessing an id range that would go stale.
    function _someV3Holder() internal view returns (address holder, uint256 tokenId) {
        uint256 total = IEnumerable(address(V3_POSM)).totalSupply();
        for (uint256 i = total; i > 0 && i + 200 > total; i--) {
            uint256 id = IEnumerable(address(V3_POSM)).tokenByIndex(i - 1);
            try V3_POSM.positions(id) returns (
                uint96,
                address,
                address token0,
                address,
                uint24,
                int24,
                int24,
                uint128 liquidity,
                uint256,
                uint256,
                uint128,
                uint128
            ) {
                if (token0 == address(0) || liquidity == 0) continue;
            } catch {
                continue;
            }
            // positions() succeeding means the id exists; find who holds it.
            (bool ok, bytes memory data) =
                address(V3_POSM).staticcall(abi.encodeWithSignature("ownerOf(uint256)", id));
            if (!ok || data.length < 32) continue;
            address owner = abi.decode(data, (address));
            if (owner != address(0) && V3_POSM.balanceOf(owner) > 0) return (owner, id);
        }
        return (address(0), 0);
    }

    function test_v3Positions_matchDirectReads() public {
        if (_skipIfNoFork()) return;
        (address holder, uint256 sampleId) = _someV3Holder();
        assertTrue(holder != address(0), "found a v3 position holder on chain");

        uint256 total = lens.v3Count(holder);
        assertGt(total, 0, "holder has positions");

        (PlatomusLens.V3Position[] memory page, uint256 reportedTotal) =
            lens.v3Positions(holder, 0, 5);
        assertEq(reportedTotal, total, "total matches balanceOf");
        assertGt(page.length, 0, "page is not empty");

        for (uint256 i = 0; i < page.length; i++) {
            PlatomusLens.V3Position memory p = page[i];
            if (!p.ok) continue;

            // Same position, read directly.
            (
                ,
                ,
                address token0,
                address token1,
                uint24 fee,
                int24 tickLower,
                int24 tickUpper,
                uint128 liquidity,
                ,
                ,
                uint128 owed0,
                uint128 owed1
            ) = V3_POSM.positions(p.tokenId);

            assertEq(p.token0, token0, "token0");
            assertEq(p.token1, token1, "token1");
            assertEq(p.fee, fee, "fee");
            assertEq(p.tickLower, tickLower, "tickLower");
            assertEq(p.tickUpper, tickUpper, "tickUpper");
            assertEq(p.liquidity, liquidity, "liquidity");
            assertEq(p.owed0, owed0, "owed0");
            assertEq(p.owed1, owed1, "owed1");

            // And the pool it resolved really is that pool.
            assertTrue(p.pool != address(0), "pool resolved");
            (uint160 sqrtPriceX96, int24 tick,,,,,) = IV3Pool(p.pool).slot0();
            assertEq(p.sqrtPriceX96, sqrtPriceX96, "sqrtPriceX96");
            assertEq(p.currentTick, tick, "currentTick");
            assertTrue(p.tickUpper > p.tickLower, "range is ordered");
        }
        console.log("checked %s v3 positions for %s", page.length, holder);
        sampleId; // silence unused
    }

    function test_v3Positions_offsetPastEndIsEmptyNotReverting() public {
        if (_skipIfNoFork()) return;
        (address holder,) = _someV3Holder();
        if (holder == address(0)) return;
        uint256 total = lens.v3Count(holder);
        (PlatomusLens.V3Position[] memory page, uint256 reported) =
            lens.v3Positions(holder, total + 10, 5);
        assertEq(page.length, 0, "past the end returns empty");
        assertEq(reported, total, "and still reports the true total");
    }

    function test_v3Positions_batchIsCapped() public {
        if (_skipIfNoFork()) return;
        (address holder,) = _someV3Holder();
        if (holder == address(0)) return;
        (PlatomusLens.V3Position[] memory page,) = lens.v3Positions(holder, 0, 10_000);
        assertLe(page.length, lens.MAX_BATCH(), "never exceeds MAX_BATCH");
    }

    function test_v3PositionsOwnedByIds_confirmsOwnership() public {
        if (_skipIfNoFork()) return;
        (address holder, uint256 tokenId) = _someV3Holder();
        assertTrue(holder != address(0), "found a v3 position holder on chain");

        uint256[] memory ids = new uint256[](2);
        ids[0] = tokenId;
        ids[1] = type(uint256).max; // cannot exist

        // the holder's own id reads fully; the impossible id is flagged
        PlatomusLens.V3Position[] memory out = lens.v3PositionsOwnedByIds(holder, ids);
        assertEq(out.length, 2, "one entry per id");
        assertTrue(out[0].ok, "own position reads");
        assertEq(out[0].tokenId, tokenId);
        assertFalse(out[1].ok, "unknown id flagged, not dropped");
        assertEq(out[1].tokenId, type(uint256).max, "and identified");

        // someone else asking about the same id gets ok=false: the pledge
        // board relies on exactly this to drop a pledge whose NFT moved
        out = lens.v3PositionsOwnedByIds(address(0xdeadbeef), ids);
        assertFalse(out[0].ok, "not this owner's");
        assertEq(out[0].tokenId, tokenId, "but still says which id");

        // address(0) means no filter and must agree with v3PositionsByIds
        PlatomusLens.V3Position[] memory unfiltered = lens.v3PositionsOwnedByIds(address(0), ids);
        PlatomusLens.V3Position[] memory direct = lens.v3PositionsByIds(ids);
        assertEq(unfiltered[0].ok, direct[0].ok);
        assertEq(unfiltered[0].liquidity, direct[0].liquidity);
        assertEq(unfiltered[0].pool, direct[0].pool);
    }

    function test_v3_unknownIdIsMarkedNotOk() public {
        if (_skipIfNoFork()) return;
        uint256[] memory ids = new uint256[](1);
        ids[0] = type(uint256).max; // cannot exist
        PlatomusLens.V3Position[] memory out = lens.v3PositionsByIds(ids);
        assertEq(out.length, 1, "still returns an entry");
        assertFalse(out[0].ok, "flagged as unreadable rather than dropped");
        assertEq(out[0].tokenId, type(uint256).max, "and says which id failed");
    }

    // ------------------------------------------------------------------ v4

    function test_v4_poolIdDerivationMatchesTheChain() public {
        if (_skipIfNoFork()) return;
        uint256 next = lens.v4NextTokenId();
        assertGt(next, 1, "v4 has minted positions");

        uint256 checked;
        for (uint256 id = next - 1; id > next - 40 && checked < 3; id--) {
            try V4_POSM.getPoolAndPositionInfo(id) returns (PoolKey memory key, uint256) {
                if (key.currency0 == address(0) && key.currency1 == address(0)) continue;
                // The lens must derive the same id the PositionManager indexes by.
                bytes32 derived = lens.poolId(key);
                // StateView answering with a live price proves the id is real.
                PlatomusLens.V4PoolState[] memory st;
                bytes32[] memory oneId = new bytes32[](1);
                oneId[0] = derived;
                st = lens.v4PoolStates(oneId);
                assertTrue(st[0].ok, "derived pool id resolves in StateView");
                assertGt(st[0].sqrtPriceX96, 0, "and has a real price");
                checked++;
            } catch {
                continue;
            }
        }
        assertGt(checked, 0, "checked at least one v4 pool");
        console.log("verified %s v4 pool ids", checked);
    }

    function test_v4Positions_matchDirectReads() public {
        if (_skipIfNoFork()) return;
        uint256 next = lens.v4NextTokenId();

        uint256[] memory ids = new uint256[](5);
        uint256 n;
        for (uint256 id = next - 1; id > next - 60 && n < 5; id--) {
            try V4_POSM.ownerOf(id) returns (address holder) {
                if (holder != address(0)) {
                    ids[n] = id;
                    n++;
                }
            } catch {
                continue;
            }
        }
        assertGt(n, 0, "found live v4 positions");

        uint256[] memory take = new uint256[](n);
        for (uint256 i = 0; i < n; i++) take[i] = ids[i];

        // address(0) means "do not filter by owner".
        PlatomusLens.V4Position[] memory out = lens.v4PositionsByIds(address(0), take);
        assertEq(out.length, n, "one entry per id");

        for (uint256 i = 0; i < n; i++) {
            PlatomusLens.V4Position memory p = out[i];
            if (!p.ok) continue;

            (PoolKey memory key, uint256 info) = V4_POSM.getPoolAndPositionInfo(p.tokenId);
            assertEq(p.currency0, key.currency0, "currency0");
            assertEq(p.currency1, key.currency1, "currency1");
            assertEq(p.fee, key.fee, "fee");
            assertEq(p.tickSpacing, key.tickSpacing, "tickSpacing");
            assertEq(p.hooks, key.hooks, "hooks");
            assertEq(p.liquidity, V4_POSM.getPositionLiquidity(p.tokenId), "liquidity");

            // The unpacked ticks must be ordered and on the pool's grid. That is
            // what would break first if the PositionInfo layout were wrong.
            assertTrue(p.tickUpper > p.tickLower, "range is ordered");
            assertEq(int256(p.tickLower) % int256(p.tickSpacing), 0, "lower is on the tick grid");
            assertEq(int256(p.tickUpper) % int256(p.tickSpacing), 0, "upper is on the tick grid");
            assertEq(p.poolId, keccak256(abi.encode(key)), "poolId derivation");
            info; // referenced for clarity
        }
        console.log("checked %s v4 positions", n);
    }

    function test_v4_ownerFilterRejectsSomeoneElsesPosition() public {
        if (_skipIfNoFork()) return;
        uint256 next = lens.v4NextTokenId();
        uint256 id;
        for (uint256 candidate = next - 1; candidate > next - 40; candidate--) {
            try V4_POSM.ownerOf(candidate) returns (address holder) {
                if (holder != address(0)) {
                    id = candidate;
                    break;
                }
            } catch {
                continue;
            }
        }
        assertGt(id, 0, "found a live position");

        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        PlatomusLens.V4Position[] memory out =
            lens.v4PositionsByIds(address(0xdeadbeef), ids); // definitely not the holder
        assertEq(out.length, 1, "entry is returned, not dropped");
        assertFalse(out[0].ok, "and marked as not this owner's");
    }

    function test_v4OwnedInRange_findsWhatOwnerOfConfirms() public {
        if (_skipIfNoFork()) return;
        uint256 next = lens.v4NextTokenId();
        address holder;
        for (uint256 candidate = next - 1; candidate > next - 40; candidate--) {
            try V4_POSM.ownerOf(candidate) returns (address h) {
                if (h != address(0)) {
                    holder = h;
                    break;
                }
            } catch {
                continue;
            }
        }
        assertTrue(holder != address(0), "found a holder");

        (uint256[] memory ids, uint256 scanned) = lens.v4OwnedInRange(holder, next - 40, next - 1);
        assertGt(scanned, 0, "scanned the range");
        assertGt(ids.length, 0, "found at least one position");
        for (uint256 i = 0; i < ids.length; i++) {
            assertEq(V4_POSM.ownerOf(ids[i]), holder, "every id really belongs to the holder");
        }
        console.log("found %s of the holder's positions in %s ids", ids.length, scanned);
    }

    // ---------------------------------------------------------------- pools

    function test_v3PoolStates_matchDirectSlot0() public {
        if (_skipIfNoFork()) return;
        address[] memory pools = new address[](2);
        pools[0] = 0x9aA0A3838d942545Ed46c154cE1244D0E8418792; // WHYPE/BUGCAT 0.01%
        pools[1] = address(0xdead); // not a pool

        PlatomusLens.PoolState[] memory out = lens.v3PoolStates(pools);
        assertTrue(out[0].ok, "real pool reads");
        (uint160 sqrtPriceX96, int24 tick,,,,,) = IV3Pool(pools[0]).slot0();
        assertEq(out[0].sqrtPriceX96, sqrtPriceX96, "sqrtPriceX96");
        assertEq(out[0].currentTick, tick, "tick");
        assertEq(out[0].liquidity, IV3Pool(pools[0]).liquidity(), "liquidity");

        // A bad address must not take the whole batch down with it.
        assertFalse(out[1].ok, "non-pool is flagged, not fatal");
        assertEq(out[1].pool, address(0xdead), "and is identified");
    }

    function test_lensHoldsNothingAndCannotReceiveValue() public {
        assertEq(address(lens).balance, 0, "holds no HYPE");
        (bool sent,) = address(lens).call{value: 1 ether}("");
        assertFalse(sent, "cannot be sent HYPE: no receive or fallback");
    }
}
