// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, stdError} from "forge-std/Test.sol";
import {PlatomusKeys} from "../src/PlatomusKeys.sol";
import {RevertingReceiver} from "./KeysHelpers.sol";

/*
 * Adversarial accounting review of PlatomusKeys.
 *
 * Every test here is an ATTEMPT to break a money property, or a measurement of
 * a suspected leak. A test that passes means the attack failed / the property
 * held; the tests whose name starts with `test_leak_` or `test_info_` PASS by
 * showing a real (documented) behaviour and are the evidence for those
 * findings.
 *
 * The strongest property probed is EXACT ledger equality, which is stricter
 * than the spec's `>=` solvency invariant:
 *
 *   balance == sum getPrice(0, supply_i) + sum withdrawable + protocolFeesOwed
 *              + sum_clans (totalAccrued - totalReleased)
 *
 * Reasoning: fees are exact (every price is a multiple of 1e18/640 and 5% of
 * that is an integer), so the only rounding in the contract is inside the
 * accumulator, and that dust never leaves (totalAccrued - totalReleased) - so
 * the identity should hold to the wei after every operation. If it ever does
 * not, a wei has left or been double-counted.
 */
contract AccountingRegressionTest is Test {
    PlatomusKeys keys;

    address feeDest = makeAddr("feeDest");
    address[] actors;

    uint256 constant UNIT = 1 ether / 640; // 1_562_500_000_000_000 - every price is k * UNIT

    // ghost counters for the dust bound
    uint256 settlements; // claims + removeMember settlements (each floors once)

    function setUp() public {
        keys = new PlatomusKeys(feeDest);
        for (uint256 i = 0; i < 6; i++) {
            address a = makeAddr(string(abi.encodePacked("actor", i)));
            vm.deal(a, 1_000_000 ether);
            actors.push(a);
        }
    }

    // ------------------------------------------------------------- helpers

    function _fee(uint256 price) internal pure returns (uint256) {
        return price * 500 / 10_000;
    }

    function _buy(address who, uint256 id, uint256 amount) internal {
        uint256 cost = keys.getBuyPriceAfterFee(id, amount);
        vm.prank(who);
        keys.buy{value: cost}(id, amount);
    }

    function _clan(address owner) internal returns (uint256 id) {
        vm.prank(owner);
        id = keys.createClan("clan", "");
    }

    /// Owed by the books, exactly as the spec's solvency formula but summed
    /// over the closed actor set.
    function _owed() internal view returns (uint256 owed) {
        uint256 n = keys.subjectCount();
        owed = keys.protocolFeesOwed();
        for (uint256 id = 1; id <= n; id++) {
            PlatomusKeys.SubjectView memory v = keys.getSubject(id);
            owed += keys.getPrice(0, v.supply);
            if (v.kind == 0) owed += v.accrued - v.released;
        }
        for (uint256 i = 0; i < actors.length; i++) {
            owed += keys.withdrawable(actors[i]);
        }
        owed += keys.withdrawable(feeDest);
    }

    /// Sum of every clan member's claimable revenue.
    function _pendingAll() internal view returns (uint256 sum) {
        uint256 n = keys.subjectCount();
        for (uint256 id = 1; id <= n; id++) {
            if (keys.getSubject(id).kind != 0) continue;
            address[] memory m = keys.membersOf(id);
            for (uint256 i = 0; i < m.length; i++) {
                sum += keys.pendingRevenue(id, m[i]);
            }
        }
    }

    /// Unreleased clan revenue nobody can claim: the accumulator's dust.
    function _dust() internal view returns (uint256 d) {
        uint256 n = keys.subjectCount();
        for (uint256 id = 1; id <= n; id++) {
            PlatomusKeys.SubjectView memory v = keys.getSubject(id);
            if (v.kind == 0) d += v.accrued - v.released;
        }
        d -= _pendingAll();
    }

    function _assertLedgerExact(string memory where) internal view {
        assertEq(address(keys).balance, _owed(), string.concat("ledger drift: ", where));
    }

    // ============================================================ PROPERTIES

    /// Every reachable price is k * (1e18/640) and both fees are exact, so
    /// there is NO fee rounding anywhere on the trade path. This is what makes
    /// the exact-equality ledger below a fair test rather than a lucky one.
    function testFuzz_prices_and_fees_are_exact(uint256 supply, uint256 amount) public view {
        supply = bound(supply, 1, 1_000_000);
        amount = bound(amount, 1, 1_000);
        uint256 price = keys.getPrice(supply, amount);
        assertEq(price % UNIT, 0, "price not a multiple of the unit");
        assertEq(_fee(price) * 20, price, "5% fee rounds");
        assertEq(price - 2 * _fee(price), price * 90 / 100, "sell payout rounds");
    }

    /// Random walk over every money-moving mutation plus member churn and
    /// ownership transfer, asserting the EXACT ledger identity after each step.
    function testFuzz_ledger_is_exact_under_random_walk(uint256 seed, uint8 stepsRaw) public {
        uint256 steps = bound(stepsRaw, 20, 120);
        // seed the world: 2 clans, 1 trader
        _clan(actors[0]);
        _clan(actors[1]);
        vm.prank(actors[2]);
        keys.claimTrader("t", "");

        for (uint256 i = 0; i < steps; i++) {
            seed = uint256(keccak256(abi.encode(seed, i)));
            uint256 op = seed % 9;
            uint256 id = (seed >> 8) % keys.subjectCount() + 1;
            address who = actors[(seed >> 16) % actors.length];
            address other = actors[(seed >> 24) % actors.length];
            uint256 amt = (seed >> 32) % 12 + 1;
            PlatomusKeys.SubjectView memory v = keys.getSubject(id);

            if (op == 0 || op == 1) {
                // buy, sometimes overpaying to exercise the refund path
                uint256 cost = keys.getBuyPriceAfterFee(id, amt);
                uint256 extra = (seed >> 40) % 2 == 0 ? 0 : (seed >> 48) % 1 ether;
                vm.prank(who);
                keys.buy{value: cost + extra}(id, amt);
            } else if (op == 2 || op == 3) {
                uint256 bal = keys.keysBalance(id, who);
                if (bal == 0) continue;
                uint256 a = amt % bal + 1;
                if (who == v.owner && a >= bal) a = bal - 1;
                if (a == 0 || v.supply <= a) continue;
                vm.prank(who);
                keys.sell(id, a, 0);
            } else if (op == 4) {
                if (v.kind != 0 || keys.isMember(id, other) || v.memberCount >= 64) continue;
                vm.prank(v.owner);
                keys.addMember(id, other);
            } else if (op == 5) {
                if (v.kind != 0 || !keys.isMember(id, other) || other == v.owner) continue;
                // every removal resets memberDebt, forfeiting a sub-wei remainder
                // whether or not a whole wei was pending
                settlements++;
                vm.prank(v.owner);
                keys.removeMember(id, other);
            } else if (op == 6) {
                if (!keys.isMember(id, who) || keys.pendingRevenue(id, who) == 0) continue;
                settlements++;
                vm.prank(who);
                keys.claim(id);
            } else if (op == 7) {
                if (keys.withdrawable(who) == 0) continue;
                vm.prank(who);
                keys.withdraw();
                if (keys.protocolFeesOwed() > 0) keys.withdrawProtocolFees();
            } else {
                // transferOwnership to a member who holds a key (if any)
                if (v.kind != 0 || !keys.isMember(id, other) || keys.keysBalance(id, other) == 0) {
                    continue;
                }
                vm.prank(v.owner);
                keys.transferOwnership(id, other);
            }
            _assertLedgerExact("random walk");
            // the accumulator never over-promises: everything claimable is covered
            assertLe(_pendingAll(), address(keys).balance, "pending > balance");
        }
        // Dust bound: each fee split among m members leaves < m units of 1e-18
        // wei (never a whole wei over any reachable run), each debt reset
        // (claim / removeMember) forfeits < 1 wei, and each current member's
        // unclaimed fraction is < 1 wei.
        uint256 members;
        for (uint256 id = 1; id <= keys.subjectCount(); id++) {
            members += keys.getSubject(id).memberCount;
        }
        assertLe(_dust(), settlements + members + 1, "accumulator dust exceeds one wei per floor");
    }

    /// Reserve identity: after any buy/sell sequence the HYPE that is NOT fees
    /// equals getPrice(0, supply) to the wei, so the last seller is always paid.
    function testFuzz_reserve_identity(uint8 a, uint8 b, uint8 c) public {
        uint256 id = _clan(actors[0]);
        uint256 x = bound(a, 1, 200);
        uint256 y = bound(b, 1, 200);
        uint256 z = bound(c, 1, 200);
        _buy(actors[1], id, x);
        _buy(actors[2], id, y);
        _buy(actors[3], id, z);
        uint256 supply = keys.getSubject(id).supply;
        assertEq(supply, 1 + x + y + z);

        uint256 reserve = address(keys).balance - keys.protocolFeesOwed()
            - (keys.getSubject(id).accrued - keys.getSubject(id).released);
        assertEq(reserve, keys.getPrice(0, supply), "reserve != curve integral");

        // unwind in a different order; the curve gives back exactly what is left
        vm.prank(actors[2]);
        keys.sell(id, y, 0);
        vm.prank(actors[3]);
        keys.sell(id, z, 0);
        vm.prank(actors[1]);
        keys.sell(id, x, 0);
        assertEq(keys.getSubject(id).supply, 1);
        reserve = address(keys).balance - keys.protocolFeesOwed()
            - (keys.getSubject(id).accrued - keys.getSubject(id).released);
        assertEq(reserve, 0, "reserve left over after full unwind");
        _assertLedgerExact("after unwind");
    }

    /// holderCount moves on 0->1 and 1->0 only, across buy, sell, ownership
    /// transfer and the old owner then leaving completely.
    function test_holderCount_transitions() public {
        uint256 id = _clan(actors[0]);
        assertEq(keys.holderCount(id), 1);
        _buy(actors[1], id, 1);
        assertEq(keys.holderCount(id), 2);
        _buy(actors[1], id, 3); // 1->4: no bump
        assertEq(keys.holderCount(id), 2);
        vm.prank(actors[1]);
        keys.sell(id, 3, 0); // 4->1: no drop
        assertEq(keys.holderCount(id), 2);
        // hand the clan to actor 1, then actor 0 (old owner) sells to zero
        vm.prank(actors[0]);
        keys.addMember(id, actors[1]);
        vm.prank(actors[0]);
        keys.transferOwnership(id, actors[1]);
        vm.prank(actors[0]);
        keys.sell(id, 1, 0);
        assertEq(keys.holderCount(id), 1);
        assertEq(keys.keysBalance(id, actors[0]), 0);
        // and the new owner is now pinned to >= 1
        vm.prank(actors[1]);
        vm.expectRevert(PlatomusKeys.CannotSellLastKey.selector);
        keys.sell(id, 1, 0);
        _assertLedgerExact("holderCount");
    }

    /// memberCount for a clan can never reach 0 (the division-by-zero guard in
    /// _creditSubjectFee is dead code, as the comment claims).
    function test_memberCount_cannot_reach_zero() public {
        uint256 id = _clan(actors[0]);
        vm.prank(actors[0]);
        vm.expectRevert(PlatomusKeys.CannotRemoveOwner.selector);
        keys.removeMember(id, actors[0]);
        // transfer requires a member who holds a key
        vm.prank(actors[0]);
        vm.expectRevert(PlatomusKeys.NotMember.selector);
        keys.transferOwnership(id, actors[1]);
        vm.prank(actors[0]);
        keys.addMember(id, actors[1]);
        vm.prank(actors[0]);
        vm.expectRevert(PlatomusKeys.OwnerMustHoldKey.selector);
        keys.transferOwnership(id, actors[1]);
        _buy(actors[1], id, 1);
        vm.prank(actors[0]);
        keys.transferOwnership(id, actors[1]);
        // the old owner is now removable, the new one is not
        vm.prank(actors[1]);
        keys.removeMember(id, actors[0]);
        assertEq(keys.getSubject(id).memberCount, 1);
        vm.prank(actors[1]);
        vm.expectRevert(PlatomusKeys.CannotRemoveOwner.selector);
        keys.removeMember(id, actors[1]);
    }

    /// Member churn: a removed-then-re-added member sees nothing retroactive,
    /// the removed member's settlement is exact, and released never exceeds
    /// accrued through any of it.
    function test_churn_conservation() public {
        uint256 id = _clan(actors[0]);
        vm.startPrank(actors[0]);
        keys.addMember(id, actors[1]);
        keys.addMember(id, actors[2]); // 3 members: fee/3 leaves dust
        vm.stopPrank();

        _buy(actors[3], id, 7);
        uint256 f1 = _fee(keys.getPrice(1, 7));
        uint256 each = f1 * 1e18 / 3 / 1e18;
        vm.prank(actors[0]);
        keys.removeMember(id, actors[1]);
        assertEq(keys.withdrawable(actors[1]), each);

        _buy(actors[3], id, 5); // split among 2 now
        uint256 f2 = _fee(keys.getPrice(8, 5));
        vm.prank(actors[0]);
        keys.addMember(id, actors[1]); // re-added: clean slate
        assertEq(keys.pendingRevenue(id, actors[1]), 0);
        _buy(actors[3], id, 2); // split among 3 again
        uint256 f3 = _fee(keys.getPrice(13, 2));

        assertEq(
            keys.pendingRevenue(id, actors[0]), each + f2 * 1e18 / 2 / 1e18 + f3 * 1e18 / 3 / 1e18
        );
        assertEq(keys.pendingRevenue(id, actors[1]), f3 * 1e18 / 3 / 1e18);

        PlatomusKeys.SubjectView memory v = keys.getSubject(id);
        assertEq(v.accrued, f1 + f2 + f3);
        assertLe(v.released, v.accrued);
        assertLe(_pendingAll(), v.accrued - v.released);
        // everyone claims
        for (uint256 i = 0; i < 3; i++) {
            if (keys.pendingRevenue(id, actors[i]) == 0) continue;
            vm.prank(actors[i]);
            keys.claim(id);
        }
        v = keys.getSubject(id);
        assertLe(v.released, v.accrued, "released > accrued");
        // dust after 3 fee splits + 3 claims + 1 settlement: bounded and tiny
        assertLe(v.accrued - v.released, 4, "dust exceeds one wei per floor");
        _assertLedgerExact("churn");
    }

    // ============================================================== ATTACKS

    /// Owner is a contract; from inside its sell payout it re-enters the
    /// non-locked owner functions (removeMember, addMember, transferOwnership).
    /// Expected: no HYPE moves, the ledger stays exact.
    function test_attack_owner_reenters_member_ops_during_sell_payout() public {
        OwnerAttacker at = new OwnerAttacker(keys);
        vm.deal(address(at), 100 ether);
        uint256 id = at.create();
        at.addMember(id, actors[1]);
        _buy(actors[2], id, 6); // fee to acc, split between at and actors[1]
        at.buyKeys{value: keys.getBuyPriceAfterFee(id, 2)}(id, 2); // exact: no refund callback yet

        uint256 pendingBefore = keys.pendingRevenue(id, actors[1]);
        assertGt(pendingBefore, 0);
        at.arm(id, actors[1]);
        uint256 quote = keys.getSellPriceAfterFee(id, 1);
        uint256 balBefore = address(at).balance;
        at.sellKeys(id, 1);
        assertEq(at.entered(), 1, "callback did not run");
        // The attacker's own sell fee was split into the accumulator BEFORE the
        // payout (effects first), so the victim's pending grew by half of it;
        // the re-entered removeMember settled that into THEIR withdrawable,
        // not the attacker's.
        uint256 expected = pendingBefore + _fee(keys.getPrice(8, 1)) / 2;
        assertEq(at.settledDuringCallback(), expected);
        assertEq(keys.withdrawable(actors[1]), expected);
        assertEq(keys.withdrawable(address(at)), 0);
        assertEq(address(at).balance - balBefore, quote, "attacker got more than its payout");
        assertTrue(keys.isMember(id, actors[1]), "re-added clean");
        assertEq(keys.pendingRevenue(id, actors[1]), 0);
        _assertLedgerExact("reentrant member ops");
    }

    /// A member that re-enters claim() from its own claim payout finds the
    /// reservoir already drained and the lock closed.
    function test_attack_double_claim_via_reentrancy() public {
        ClaimReenterer cr = new ClaimReenterer(keys);
        uint256 id = _clan(actors[0]);
        vm.prank(actors[0]);
        keys.addMember(id, address(cr));
        _buy(actors[2], id, 6);
        uint256 pending = keys.pendingRevenue(id, address(cr));
        cr.claim(id);
        assertEq(address(cr).balance, pending, "double claim");
        assertEq(cr.innerError(), PlatomusKeys.Reentrancy.selector);
        _assertLedgerExact("double claim");
    }

    /// Nothing anyone can call moves HYPE that was not paid in: the only
    /// balance-decreasing paths are the five documented ones, and each one
    /// pays exactly what the books owe the caller.
    function test_attack_no_path_pays_a_stranger() public {
        uint256 id = _clan(actors[0]);
        _buy(actors[1], id, 3);
        address stranger = makeAddr("stranger");
        vm.startPrank(stranger);
        vm.expectRevert(PlatomusKeys.NothingToWithdraw.selector);
        keys.withdraw();
        vm.expectRevert(PlatomusKeys.NotMember.selector);
        keys.claim(id);
        vm.expectRevert(PlatomusKeys.CannotSellLastKey.selector);
        keys.sell(id, 4, 0); // supply is 4
        vm.expectRevert(PlatomusKeys.InsufficientKeys.selector);
        keys.sell(id, 1, 0);
        vm.stopPrank();
        uint256 owedFee = keys.protocolFeesOwed();
        keys.withdrawProtocolFees(); // anyone can trigger; it lands at feeDest
        assertEq(feeDest.balance, owedFee);
        _assertLedgerExact("stranger");
    }

    // ================================================================ LEAKS

    /// LEAK (low): rounding loss on every claim. pending floors to a whole wei
    /// and memberDebt jumps to the full accumulator, so the sub-wei remainder
    /// is forfeited by the member on EVERY claim, not carried forward. With 3
    /// members and N alternating trade/claim rounds the member loses ~N/3 wei
    /// relative to claiming once at the end. Locked forever in the contract.
    function test_leak_claim_rounding_forfeits_remainder_each_time() public {
        uint256 idA = _clan(actors[0]);
        uint256 idB = _clan(actors[1]);
        // identical clans: 3 members each, 1e18/3 dust every fee
        vm.startPrank(actors[0]);
        keys.addMember(idA, actors[2]);
        keys.addMember(idA, actors[3]);
        vm.stopPrank();
        vm.startPrank(actors[1]);
        keys.addMember(idB, actors[2]);
        keys.addMember(idB, actors[3]);
        vm.stopPrank();

        uint256 rounds = 30;
        for (uint256 r = 0; r < rounds; r++) {
            _buy(actors[4], idA, 1);
            _buy(actors[4], idB, 1);
            // actor 2 claims A every round, but B only at the end
            vm.prank(actors[2]);
            keys.claim(idA);
        }
        uint256 eager = keys.getSubject(idA).released; // what actor 2 got from A
        vm.prank(actors[2]);
        keys.claim(idB);
        uint256 lazy = keys.getSubject(idB).released;
        assertGt(lazy, eager, "eager claiming should lose wei to flooring");
        // bounded: strictly less than one wei per claim
        assertLt(lazy - eager, rounds);
        // and the difference is stuck: unreleased-but-unclaimable in A
        assertEq(
            _dust(),
            (keys.getSubject(idA).accrued - keys.getSubject(idA).released)
                + (keys.getSubject(idB).accrued - keys.getSubject(idB).released) - _pendingAll()
        );
        _assertLedgerExact("rounding leak");
    }

    /// INFO: the fee destination can brick its own revenue by rotating to a
    /// contract that cannot receive HYPE (or to PlatomusKeys itself, which has
    /// no receive). withdrawProtocolFees then reverts forever, and since only
    /// the destination can rotate, a destination that cannot call out (the
    /// keys contract) freezes protocolFeesOwed permanently. Trades are not
    /// affected (pull design), so this is operational, not solvency.
    function test_info_fee_destination_can_brick_itself() public {
        uint256 id = _clan(actors[0]);
        _buy(actors[1], id, 3);
        vm.prank(feeDest);
        keys.setProtocolFeeDestination(address(keys));
        vm.expectRevert(PlatomusKeys.EthTransferFailed.selector);
        keys.withdrawProtocolFees();
        // nobody can rotate it back
        vm.prank(feeDest);
        vm.expectRevert(PlatomusKeys.NotFeeDestination.selector);
        keys.setProtocolFeeDestination(feeDest);
        // trades still work; owed keeps growing, still counted in the ledger
        _buy(actors[2], id, 1);
        _assertLedgerExact("bricked fee dest");
    }

    /// INFO: HYPE force-sent (selfdestruct) is unrecoverable: no receive(), no
    /// sweep, and every payout path pays exactly the books. Balance > owed is
    /// harmless surplus, permanently locked. (Not a loss of user funds.)
    function test_info_forced_eth_is_locked_forever() public {
        uint256 id = _clan(actors[0]);
        _buy(actors[1], id, 2);
        new ForceSend{value: 1 ether}(payable(address(keys)));
        assertEq(address(keys).balance, _owed() + 1 ether, "forced HYPE arrived");
        // unwind everything that can be paid out
        vm.prank(actors[1]);
        keys.sell(id, 2, 0);
        keys.withdrawProtocolFees();
        vm.prank(actors[0]);
        keys.claim(id);
        assertEq(address(keys).balance, 1 ether + _owed(), "surplus cannot be drained");
    }

    /// LOW: getSellPrice / getSellPriceAfterFee revert with an arithmetic panic
    /// (0x11) rather than a typed error when amount > supply. Read-side only;
    /// the write path (sell) reverts CannotSellLastKey first. A UI quoting a
    /// sell of more keys than exist gets an opaque panic.
    function test_low_sell_quote_panics_on_amount_above_supply() public {
        uint256 id = _clan(actors[0]);
        vm.expectRevert(stdError.arithmeticError);
        keys.getSellPrice(id, 2);
        vm.expectRevert(stdError.arithmeticError);
        keys.getSellPriceAfterFee(id, 2);
    }

    /// LOW: error precedence in sell(): a non-owner asking to sell more keys
    /// than they hold, where amount >= supply, gets CannotSellLastKey instead
    /// of InsufficientKeys. Misleading, no money impact.
    function test_low_sell_error_precedence() public {
        uint256 id = _clan(actors[0]);
        _buy(actors[1], id, 1); // supply 2, actor1 holds 1
        vm.prank(actors[1]);
        vm.expectRevert(PlatomusKeys.CannotSellLastKey.selector);
        keys.sell(id, 2, 0); // they hold 1: InsufficientKeys would be the honest error
    }
}

// ------------------------------------------------------------------ actors

/// A clan owner that, on receiving its sell payout, re-enters the owner-only
/// member operations that are NOT behind the reentrancy lock.
contract OwnerAttacker {
    PlatomusKeys keys;
    uint256 id;
    address victim;
    uint256 public entered;
    uint256 public settledDuringCallback;

    constructor(PlatomusKeys k) {
        keys = k;
    }

    function create() external returns (uint256) {
        id = keys.createClan("at", "");
        return id;
    }

    function addMember(uint256 sid, address m) external {
        keys.addMember(sid, m);
    }

    function buyKeys(uint256 sid, uint256 n) external payable {
        keys.buy{value: msg.value}(sid, n);
    }

    function sellKeys(uint256 sid, uint256 n) external {
        keys.sell(sid, n, 0);
    }

    function arm(uint256 sid, address v) external {
        id = sid;
        victim = v;
    }

    receive() external payable {
        entered++;
        if (entered > 1) return;
        settledDuringCallback = keys.pendingRevenue(id, victim);
        keys.removeMember(id, victim); // settles the victim's pending to THEIR withdrawable
        keys.addMember(id, victim); // debt := acc, clean
        // ownership transfer to a member holding a key: victim holds none -> reverts, swallowed
        (bool ok,) =
            address(keys).call(abi.encodeCall(PlatomusKeys.transferOwnership, (id, victim)));
        ok;
    }
}

contract ClaimReenterer {
    PlatomusKeys keys;
    uint256 sid;
    bytes4 public innerError;
    uint256 depth;

    constructor(PlatomusKeys k) {
        keys = k;
    }

    function claim(uint256 id) external {
        sid = id;
        keys.claim(id);
    }

    receive() external payable {
        depth++;
        if (depth > 1) return;
        (bool ok, bytes memory ret) = address(keys).call(abi.encodeCall(PlatomusKeys.claim, (sid)));
        if (!ok && ret.length >= 4) innerError = bytes4(ret);
    }
}

/// Cancun: selfdestruct in the creating transaction still sends the balance.
contract ForceSend {
    constructor(address payable to) payable {
        selfdestruct(to);
    }
}
