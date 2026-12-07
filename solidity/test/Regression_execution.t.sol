// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PlatomusKeys} from "../src/PlatomusKeys.sol";
import {MockPosm} from "./KeysHelpers.sol";

/*
 * Execution-safety regressions for PlatomusKeys, written as proofs of concept first.
 *
 * `regression_` tests are former PoCs with their expectations flipped after
 * the fix: they fail if the bug comes back. `hold_` tests are attempted breaks
 * the contract survives; one passing is evidence of safety for that vector.
 * `poc_` tests document a real, accepted behaviour (a passing test means the
 * contract still behaves that way) so a change to it is visible.
 */

/// A receiver whose fallback hands back a very large returndata buffer. If the
/// caller's `call` copies returndata to memory, the caller pays the memory
/// expansion. receive() cannot return data in Solidity, hence raw assembly.
contract BigReturner {
    fallback() external payable {
        assembly {
            // 512 KiB of zeros. Memory expansion is quadratic: this costs the
            // COPYING side about (words^2 / 512) gas on top of the linear part.
            return(0, 0x80000)
        }
    }
}

/// Same memory footprint in ITS OWN frame as BigReturner (so the forwarded-gas
/// burn is identical) but returns one word: the difference between the two
/// is exactly what the CALLER pays to copy the returndata it never reads.
contract BigBurner {
    fallback() external payable {
        assembly {
            // return 32 bytes from the top of a 512 KiB region: the callee
            // pays the expansion, the caller copies only one word. (A bare
            // mstore would be dead-store-eliminated by the optimizer.)
            return(0x7ffe0, 0x20)
        }
    }
}

/// A plain sink for the baseline measurement.
contract Sink {
    receive() external payable {}
}

/// Clan owner that, from inside its own sell() payout, runs every unguarded
/// state-changing function it is allowed to: removeMember, addMember,
/// transferOwnership. Records whether any of them succeeded.
contract OwnerReenterer {
    PlatomusKeys immutable keys;
    uint256 public id;
    address public victim;
    address public fresh;
    bool public removed;
    bool public added;
    bool public transferred;

    constructor(PlatomusKeys k) {
        keys = k;
    }

    function found() external returns (uint256) {
        id = keys.createClan("clan", "");
        return id;
    }

    function add(address m) external {
        keys.addMember(id, m);
    }

    function buy(uint256 amount) external payable {
        keys.buy{value: msg.value}(id, amount);
    }

    function arm(address victim_, address fresh_) external {
        victim = victim_;
        fresh = fresh_;
    }

    function sell(uint256 amount) external {
        keys.sell(id, amount, 0);
    }

    receive() external payable {
        if (victim == address(0)) return;
        (removed,) = address(keys).call(abi.encodeCall(PlatomusKeys.removeMember, (id, victim)));
        (added,) = address(keys).call(abi.encodeCall(PlatomusKeys.addMember, (id, fresh)));
        (transferred,) =
            address(keys).call(abi.encodeCall(PlatomusKeys.transferOwnership, (id, fresh)));
        victim = address(0);
    }
}

contract RegressionExecutionTest is Test {
    PlatomusKeys keys;
    MockPosm posm;

    address feeDest = makeAddr("feeDest");
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");
    address carol = makeAddr("carol");
    address stranger = makeAddr("stranger");

    function setUp() public {
        keys = new PlatomusKeys(feeDest);
        // etch a minimal ERC721 at the canonical v3 position manager address
        MockPosm impl = new MockPosm();
        vm.etch(keys.V3_POSM(), address(impl).code);
        posm = MockPosm(keys.V3_POSM());
        vm.deal(alice, 1_000 ether);
        vm.deal(bob, 1_000 ether);
        vm.deal(carol, 1_000 ether);
        vm.deal(stranger, 1_000 ether);
    }

    function _cost(uint256 id, uint256 amount) internal view returns (uint256) {
        return keys.getBuyPriceAfterFee(id, amount);
    }

    // ------------------------------------------------------------------
    // FINDING 1 (low, confirmed, FIXED): removeMember used to leave the
    // member's pledges on the books, so a clan kept ranking on a non-member's
    // liquidity until the clan owner or the ex-member acted. removeMember now
    // detaches every pledge of the member it removes. This is the PoC with its
    // expectations flipped; it fails if the detachment ever regresses.
    // ------------------------------------------------------------------

    function test_regression_removedMemberPledgeIsDetached() public {
        vm.prank(alice);
        uint256 id = keys.createClan("clan", "");
        vm.prank(alice);
        keys.addMember(id, bob);

        posm.setOwner(77, bob);
        vm.prank(bob);
        keys.pledgePosition(id, 3, 77);

        vm.prank(alice);
        keys.removeMember(id, bob);
        assertFalse(keys.isMember(id, bob), "bob is out");

        // the pledge left with him
        PlatomusKeys.Pledge[] memory list = keys.pledges(id);
        assertEq(list.length, 0, "ex-member's pledge is gone");
        assertEq(keys.pledgedTo(3, 77), 0, "no longer pledged to the clan");
        assertEq(keys.getSubject(id).positionCount, 0, "positionCount back to 0");

        // nothing for a third party to clean
        vm.prank(stranger);
        vm.expectRevert(PlatomusKeys.NotPledged.selector);
        keys.unpledgePosition(id, 3, 77);

        // and bob CAN pledge that liquidity to a clan he is in
        vm.prank(bob);
        uint256 other = keys.createClan("bobs", "");
        vm.prank(bob);
        keys.pledgePosition(other, 3, 77);
        assertEq(keys.pledgedTo(3, 77), other);
    }

    // ------------------------------------------------------------------
    // FINDING 2 (low): _send copies the receiver's returndata into memory.
    // The receiver of the HYPE decides how much memory the SENDER's frame
    // expands. In buy/sell/claim/withdraw the receiver is msg.sender (self-
    // grief only). In withdrawProtocolFees the receiver is the fee destination
    // and the payer of the gas is whoever volunteered to call it.
    // ------------------------------------------------------------------

    function test_poc_sendCopiesReturndata_gasGrief() public {
        // baseline: a plain sink as the fee destination
        Sink sink = new Sink();
        PlatomusKeys k1 = new PlatomusKeys(address(sink));
        vm.prank(alice);
        uint256 id1 = k1.createClan("a", "");
        uint256 cost1 = k1.getBuyPriceAfterFee(id1, 10);
        vm.prank(bob);
        k1.buy{value: cost1}(id1, 10);
        uint256 g0 = gasleft();
        vm.prank(stranger);
        k1.withdrawProtocolFees();
        uint256 baseline = g0 - gasleft();

        // same flow with a destination that returns 512 KiB
        BigReturner big = new BigReturner();
        PlatomusKeys k2 = new PlatomusKeys(address(big));
        vm.prank(alice);
        uint256 id2 = k2.createClan("a", "");
        uint256 cost2 = k2.getBuyPriceAfterFee(id2, 10);
        vm.prank(bob);
        k2.buy{value: cost2}(id2, 10);
        uint256 g1 = gasleft();
        vm.prank(stranger);
        k2.withdrawProtocolFees();
        uint256 griefed = g1 - gasleft();

        // control: the destination burns the same memory itself but returns nothing
        BigBurner burner = new BigBurner();
        PlatomusKeys k3 = new PlatomusKeys(address(burner));
        vm.prank(alice);
        uint256 id3 = k3.createClan("a", "");
        uint256 cost3 = k3.getBuyPriceAfterFee(id3, 10);
        vm.prank(bob);
        k3.buy{value: cost3}(id3, 10);
        uint256 g2 = gasleft();
        vm.prank(stranger);
        k3.withdrawProtocolFees();
        uint256 burnedOnly = g2 - gasleft();

        emit log_named_uint("withdrawProtocolFees gas, plain destination", baseline);
        emit log_named_uint(
            "withdrawProtocolFees gas, destination burns 512KiB, returns 32 bytes", burnedOnly
        );
        emit log_named_uint("withdrawProtocolFees gas, destination returns 512KiB", griefed);
        emit log_named_uint(
            "caller-side returndatacopy cost (griefed - burnedOnly)", griefed - burnedOnly
        );
        // Memory expansion to 512 KiB costs the copier roughly
        // 16384^2/512 + 3*16384 = 573k gas. If the compiler did not copy the
        // returndata, griefed and burnedOnly would be within a few hundred gas.
        assertGt(griefed, burnedOnly + 400_000, "returndata is copied and paid for by the caller");
        assertGt(burnedOnly, baseline + 400_000, "a receiver can always burn forwarded gas anyway");
    }

    // ------------------------------------------------------------------
    // ATTEMPTED BREAK (holds): starve the ownerOf staticcall of gas so that
    // `_ownerOf` returns ok=false and a stranger can unpledge a LIVE pledge.
    // The 63/64 rule protects it: if the inner call runs out of gas, the outer
    // frame keeps only 1/64 of what it had, which is nowhere near the ~15k the
    // swap-remove + SSTOREs + event need. Sweep the gas limit to prove it.
    // ------------------------------------------------------------------

    function test_hold_thirdPartyUnpledge_cannotStarveOwnerOf() public {
        vm.prank(alice);
        uint256 id = keys.createClan("clan", "");
        posm.setOwner(5, alice);
        vm.prank(alice);
        keys.pledgePosition(id, 3, 5);

        bytes memory data = abi.encodeCall(PlatomusKeys.unpledgePosition, (id, 3, 5));
        uint256 succeeded;
        for (uint256 g = 21_000; g <= 400_000; g += 250) {
            vm.prank(stranger);
            (bool ok,) = address(keys).call{gas: g}(data);
            if (ok) {
                succeeded++;
                // if it ever succeeds, the pledge must still be intact
                assertEq(keys.pledgedTo(3, 5), id, "a stranger removed a live pledge");
            }
        }
        // the honest revert (NotPositionOwner) is the only way the call ends
        assertEq(succeeded, 0, "no gas limit lets a stranger unpledge a live pledge");
        assertEq(keys.pledges(id).length, 1);
    }

    // ------------------------------------------------------------------
    // ATTEMPTED BREAK (holds): cross-function reentrancy from the sell payout
    // into the unguarded member/ownership functions. Everything the owner can
    // do from inside the callback is what it could do a block later; the
    // books stay consistent and the solvency inequality holds.
    // ------------------------------------------------------------------

    function test_hold_crossFunctionReentrancyFromSellPayout() public {
        OwnerReenterer o = new OwnerReenterer(keys);
        vm.deal(address(o), 100 ether);
        uint256 id = o.found();
        o.add(bob);
        o.add(carol);

        // outside volume so the clan has accumulated revenue for bob
        uint256 twenty = _cost(id, 20);
        vm.prank(alice);
        keys.buy{value: twenty}(id, 20);

        // the incoming owner must hold a key (transferOwnership enforces it).
        // TRAP: compute the cost BEFORE vm.prank - a view call in the argument
        // list would consume the prank.
        uint256 oneKey = _cost(id, 1);
        vm.prank(stranger);
        keys.buy{value: oneKey}(id, 1);

        // the owner buys some keys, then sells them and re-enters on the payout
        o.buy{value: _cost(id, 5)}(5);
        // snapshot right before the sell: CEI means the sell's own subject fee
        // is credited to the accumulator BEFORE the payout callback removes bob
        uint256 bobPendingBefore = keys.pendingRevenue(id, bob);
        assertGt(bobPendingBefore, 0);
        uint256 sellFee = keys.getSellPrice(id, 5) * 500 / 10_000;
        o.arm(bob, stranger);
        o.sell(5);

        assertTrue(o.removed(), "removeMember ran inside the payout");
        assertTrue(o.added(), "addMember ran inside the payout");
        assertTrue(o.transferred(), "transferOwnership ran inside the payout");

        // consequences are exactly the sequential ones
        assertFalse(keys.isMember(id, bob));
        // settled = pending before the sell + bob's third of the sell's fee (floored)
        uint256 settled = keys.withdrawable(bob);
        assertGe(settled, bobPendingBefore, "bob was settled, not confiscated");
        assertLe(settled, bobPendingBefore + sellFee / 3 + 1, "and not over-credited");
        assertGt(settled, bobPendingBefore, "the sell's fee was booked before the callback (CEI)");
        assertTrue(keys.isMember(id, stranger));
        assertEq(keys.pendingRevenue(id, stranger), 0, "fresh member starts at zero");
        assertEq(keys.getSubject(id).owner, stranger);
        assertEq(keys.getSubject(id).memberCount, 3);

        _assertBooks(id, address(o));
    }

    /// Solvency and supply == sum of balances, for the actors in this file.
    function _assertBooks(uint256 id, address o) internal view {
        PlatomusKeys.SubjectView memory v = keys.getSubject(id);
        uint256 owed = keys.getPrice(0, v.supply) + keys.protocolFeesOwed() + keys.withdrawable(bob)
            + keys.withdrawable(o) + (v.accrued - v.released);
        assertGe(address(keys).balance, owed, "solvent after the reentrant sequence");
        uint256 sum = keys.keysBalance(id, o) + keys.keysBalance(id, alice)
            + keys.keysBalance(id, bob) + keys.keysBalance(id, carol)
            + keys.keysBalance(id, stranger);
        assertEq(v.supply, sum, "supply == sum of balances");
    }

    // ------------------------------------------------------------------
    // ATTEMPTED BREAK (holds): MAX_TRADE arithmetic. At the largest supply a
    // buyer could conceivably reach, the cubic term stays far below 2^256, and
    // the curve is exactly additive so buy/sell reserve accounting never
    // rounds. Also pins the closed form against the loop at the trade cap.
    // ------------------------------------------------------------------

    function test_hold_priceArithmeticAtMaxTrade(uint64 supply) public view {
        // supply as a uint64: at 1.8e19 keys a single key costs ~5e35 HYPE,
        // so nothing beyond this range is reachable by paying for it
        uint256 s = uint256(supply) == 0 ? 1 : uint256(supply);
        uint256 a = keys.MAX_TRADE();
        uint256 whole = keys.getPrice(s, a);
        uint256 split = keys.getPrice(s, a / 2) + keys.getPrice(s + a / 2, a - a / 2);
        assertEq(whole, split, "additive: reserve accounting is exact");
        // exactness of the divide: sum * 1e18 is always a multiple of 640
        uint256 sum = ((s + a - 1) * (s + a) * (2 * (s + a) - 1) - (s - 1) * s * (2 * s - 1)) / 6;
        assertEq(whole, sum * 1 ether / 640);
    }

    // ------------------------------------------------------------------
    // Size gate: runtime bytecode under the EIP-170 limit with headroom.
    // ------------------------------------------------------------------

    function test_hold_bytecodeSize() public view {
        assertLt(address(keys).code.length, 24_576);
    }
}
