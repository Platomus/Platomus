// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test} from "forge-std/Test.sol";
import {PlatomusKeys} from "../src/PlatomusKeys.sol";
import {MockPosm, RevertingReceiver} from "./KeysHelpers.sol";

/*
 * Access-control and griefing regressions for PlatomusKeys, written as proofs of concept first.
 *
 * R2 and R3 were confirmed findings: removeMember left the ex-member's
 * pledges on the books, so one member with 256 dust positions locked the clan
 * until the owner unpledged 256 times, and a clan could "borrow" a whale (add,
 * pledge, remove). removeMember now detaches every pledge of the member it
 * removes; these tests fail if that ever regresses.
 *
 * The rest document behaviour that is real and deliberate (a passing test
 * means the contract still behaves this way), so a change shows up here:
 *
 *   A1  owner captures a trade's whole subject fee by removing members around it
 *   A4  fee destination rotates itself into a contract that cannot receive
 *   A5  post rate limit is per author only: N fresh wallets = N posts / block
 *   R6  the contract accepts a pledge from ANY pool; the valuation side prices
 *       only the WHYPE/USDC leg at the canonical HYPE/USD (the app side, not in this repository)
 */
contract RegressionAccessTest is Test {
    PlatomusKeys keys;

    address feeDest = makeAddr("feeDest");
    address alice = makeAddr("alice"); // clan owner
    address bob = makeAddr("bob"); // honest member
    address carol = makeAddr("carol"); // honest member
    address mallory = makeAddr("mallory"); // malicious member
    address whale = makeAddr("whale"); // big buyer

    function setUp() public {
        keys = new PlatomusKeys(feeDest);
        vm.deal(alice, 1_000_000 ether);
        vm.deal(bob, 1_000_000 ether);
        vm.deal(carol, 1_000_000 ether);
        vm.deal(mallory, 1_000_000 ether);
        vm.deal(whale, 1_000_000 ether);
    }

    function _etchPosm() internal returns (MockPosm posm) {
        MockPosm impl = new MockPosm();
        vm.etch(keys.V3_POSM(), address(impl).code);
        posm = MockPosm(keys.V3_POSM());
    }

    function _cost(uint256 id, uint256 amount) internal view returns (uint256) {
        return keys.getBuyPriceAfterFee(id, amount);
    }

    // ------------------------------------------------------------------ A1

    /// The owner sees a large buy in the mempool, removes every other member,
    /// lets the buy land, then re-adds them. The members' share of that trade
    /// is zero and the owner's is 100%. removeMember settles PAST revenue, so
    /// this is not confiscation of earned money; it is capture of the next
    /// trade's fee, which membership controls by design. Documented as an
    /// owner power the UI must disclose (or a cooldown must blunt).
    function test_A1_ownerCapturesTradeFeeByCyclingMembers() public {
        vm.startPrank(alice);
        uint256 id = keys.createClan("clan", "");
        keys.addMember(id, bob);
        keys.addMember(id, carol);
        vm.stopPrank();

        // control: with 3 members the whale's fee splits three ways
        uint256 amount = 100;
        uint256 fee = keys.getBuyPrice(id, amount) * 500 / 10_000;
        assertGt(fee, 0);

        // attack: front-run the whale by removing bob and carol
        vm.startPrank(alice);
        keys.removeMember(id, bob);
        keys.removeMember(id, carol);
        vm.stopPrank();

        vm.prank(whale);
        keys.buy{value: _cost(id, amount)}(id, amount);

        // back-run: re-add them; their debt is set to the new accumulator
        vm.startPrank(alice);
        keys.addMember(id, bob);
        keys.addMember(id, carol);
        vm.stopPrank();

        assertEq(keys.pendingRevenue(id, bob), 0, "bob got nothing from the trade");
        assertEq(keys.pendingRevenue(id, carol), 0, "carol got nothing from the trade");
        assertEq(keys.pendingRevenue(id, alice), fee, "owner took the entire subject fee");
        assertEq(keys.withdrawable(bob), 0, "and nothing was settled to bob (he had none)");
    }

    // ------------------------------------------------------------------ R2

    /// One member fills every pledge slot with dust positions. Before the fix
    /// the owner's remedy was removeMember PLUS 256 unpledge transactions (and
    /// a stranger could not help while the griefer still owned the NFTs). Now
    /// removeMember detaches all 256 in the same transaction, the ex-member
    /// cannot re-pledge, and an honest member can pledge immediately.
    function test_R2_removeMemberFreesEveryPledgeSlotInOneTx() public {
        MockPosm posm = _etchPosm();
        vm.startPrank(alice);
        uint256 id = keys.createClan("clan", "");
        keys.addMember(id, mallory);
        keys.addMember(id, bob);
        vm.stopPrank();

        for (uint256 t = 1; t <= 256; t++) {
            posm.setOwner(t, mallory);
            vm.prank(mallory);
            keys.pledgePosition(id, 3, t);
        }
        assertEq(keys.pledges(id).length, 256);

        // bob, an honest member with real liquidity, is locked out for now
        posm.setOwner(1000, bob);
        vm.prank(bob);
        vm.expectRevert(PlatomusKeys.TooManyPositions.selector);
        keys.pledgePosition(id, 3, 1000);

        // a stranger still cannot clear a live pledge (mallory owns the NFTs)
        vm.prank(whale);
        vm.expectRevert(PlatomusKeys.NotPositionOwner.selector);
        keys.unpledgePosition(id, 3, 1);

        // the owner removes the griefer: one transaction frees every slot
        vm.expectEmit(true, true, true, true);
        emit PlatomusKeys.MemberRemoved(id, mallory, 0);
        vm.expectEmit(true, true, true, true);
        emit PlatomusKeys.PositionUnpledged(id, mallory, 3, 256); // walked backwards
        vm.prank(alice);
        uint256 g0 = gasleft();
        keys.removeMember(id, mallory);
        uint256 gasUsed = g0 - gasleft();
        emit log_named_uint("owner gas to remove a member with 256 pledges", gasUsed);
        // ~1.13M in practice; the old remedy was ~13.5M over 256 transactions
        assertLt(gasUsed, 3_000_000, "bounded by MAX_POSITIONS_PER_SUBJECT, fits one block");

        assertEq(keys.pledges(id).length, 0, "removeMember detached every pledge");
        assertEq(keys.getSubject(id).positionCount, 0);
        for (uint256 t = 1; t <= 256; t++) {
            assertEq(keys.pledgedTo(3, t), 0, "back-reference cleared");
        }

        // the ex-member cannot re-pledge
        vm.prank(mallory);
        vm.expectRevert(PlatomusKeys.NotMember.selector);
        keys.pledgePosition(id, 3, 1);

        // and the honest member pledges immediately
        vm.prank(bob);
        keys.pledgePosition(id, 3, 1000);
        assertEq(keys.pledgedTo(3, 1000), id);
        assertEq(keys.pledges(id).length, 1);
    }

    /// Removal only detaches the removed member's pledges: everyone else's
    /// stay, in any interleaving, and the swap-remove keeps the list exact.
    function test_R2_removeMemberLeavesOtherMembersPledgesIntact() public {
        MockPosm posm = _etchPosm();
        vm.startPrank(alice);
        uint256 id = keys.createClan("clan", "");
        keys.addMember(id, mallory);
        keys.addMember(id, bob);
        vm.stopPrank();

        // interleaved: bob 1, mallory 2, bob 3, mallory 4, alice 5, mallory 6
        address[6] memory who = [bob, mallory, bob, mallory, alice, mallory];
        for (uint256 t = 1; t <= 6; t++) {
            posm.setOwner(t, who[t - 1]);
            vm.prank(who[t - 1]);
            keys.pledgePosition(id, 3, t);
        }

        vm.prank(alice);
        keys.removeMember(id, mallory);

        PlatomusKeys.Pledge[] memory ps = keys.pledges(id);
        assertEq(ps.length, 3, "three pledges left");
        bool[7] memory seen;
        for (uint256 i = 0; i < ps.length; i++) {
            assertTrue(ps[i].owner != mallory, "no pledge of the removed member survives");
            assertEq(keys.pledgedTo(3, ps[i].tokenId), id, "survivors still back-reference");
            seen[ps[i].tokenId] = true;
        }
        assertTrue(seen[1] && seen[3] && seen[5], "exactly bob's and alice's tokens survive");
        assertTrue(!seen[2] && !seen[4] && !seen[6], "none of mallory's do");
        assertEq(keys.pledgedTo(3, 2), 0);
        assertEq(keys.pledgedTo(3, 4), 0);
        assertEq(keys.pledgedTo(3, 6), 0);

        // mallory's freed positions can go to a clan mallory is in
        vm.prank(mallory);
        uint256 own = keys.createClan("mal", "");
        vm.prank(mallory);
        keys.pledgePosition(own, 3, 2);
        assertEq(keys.pledgedTo(3, 2), own);
    }

    /// A removed member with no pledges costs the old, cheap removal.
    function test_R2_removeMemberWithoutPledgesIsCheap() public {
        vm.startPrank(alice);
        uint256 id = keys.createClan("clan", "");
        keys.addMember(id, bob);
        uint256 g0 = gasleft();
        keys.removeMember(id, bob);
        uint256 used = g0 - gasleft();
        vm.stopPrank();
        emit log_named_uint("gas to remove a member with no pledges", used);
        assertLt(used, 60_000);
    }

    // ------------------------------------------------------------------ R3

    /// Rank is the liquidity of MEMBERS. An ex-member's pledges no longer
    /// count after removal: pledgedTo is cleared, positionCount drops, the
    /// events say so, and the whale can pledge the position elsewhere at once.
    /// A clan cannot "borrow" a whale by add-pledge-remove.
    function test_R3_exMemberPledgesStopCountingOnRemoval() public {
        MockPosm posm = _etchPosm();
        vm.startPrank(alice);
        uint256 id = keys.createClan("clan", "");
        keys.addMember(id, whale);
        vm.stopPrank();

        posm.setOwner(7, whale);
        vm.prank(whale);
        keys.pledgePosition(id, 3, 7);
        assertEq(keys.getSubject(id).positionCount, 1);

        vm.expectEmit(true, true, true, true);
        emit PlatomusKeys.PositionUnpledged(id, whale, 3, 7);
        vm.prank(alice);
        keys.removeMember(id, whale);

        assertFalse(keys.isMember(id, whale));
        assertEq(keys.pledgedTo(3, 7), 0, "no longer pledged to the clan");
        assertEq(keys.getSubject(id).positionCount, 0, "no longer counted");
        assertEq(keys.pledges(id).length, 0);

        // nothing left for anyone to unpledge
        vm.prank(bob);
        vm.expectRevert(PlatomusKeys.NotPledged.selector);
        keys.unpledgePosition(id, 3, 7);

        // the whale's liquidity is free to rank a clan the whale IS in
        vm.prank(whale);
        uint256 own = keys.createClan("whale", "");
        vm.prank(whale);
        keys.pledgePosition(own, 3, 7);
        assertEq(keys.pledgedTo(3, 7), own);
    }

    // ------------------------------------------------------------------ A4

    /// setProtocolFeeDestination is single-step. Rotating to a contract that
    /// cannot receive HYPE (or an address nobody controls) bricks
    /// withdrawProtocolFees forever: the send reverts, and only the (dead)
    /// destination could rotate again. Fees keep accruing into
    /// protocolFeesOwed with no path out. Self-harm only, but permanent.
    function test_A4_feeDestinationRotationIsOneWayAndCanBrickFees() public {
        RevertingReceiver dead = new RevertingReceiver();
        vm.prank(feeDest);
        keys.setProtocolFeeDestination(address(dead));

        vm.prank(alice);
        uint256 id = keys.createClan("clan", "");
        vm.prank(whale);
        keys.buy{value: _cost(id, 10)}(id, 10);
        assertGt(keys.protocolFeesOwed(), 0);

        // nobody can move the fees
        vm.expectRevert(PlatomusKeys.EthTransferFailed.selector);
        keys.withdrawProtocolFees();

        // the old destination is locked out of rotating it back
        vm.prank(feeDest);
        vm.expectRevert(PlatomusKeys.NotFeeDestination.selector);
        keys.setProtocolFeeDestination(feeDest);

        // the new destination can still call (it is a contract that can exec)
        // but as an EOA-with-lost-key it could not; and its receive() still
        // reverts, so even a self-rotation to a good address is the only exit.
        // Trades are unaffected (pull fees): the market is not bricked.
        vm.prank(whale);
        keys.buy{value: _cost(id, 1)}(id, 1);
    }

    // ------------------------------------------------------------------ A5

    /// The per-block post limit keys on msg.sender. N wallets each holding one
    /// key (cheapest at low supply) post N times in the same block into the
    /// same chat. Spec-mandated design; recorded as the spam floor.
    function test_A5_postRateLimitIsPerAuthorOnly_sybilFloods() public {
        vm.prank(alice);
        uint256 id = keys.createClan("clan", "");

        uint256 n = 20;
        uint256 spent;
        for (uint256 i = 0; i < n; i++) {
            address w = address(uint160(0xBEEF00 + i));
            uint256 c = _cost(id, 1);
            vm.deal(w, c);
            vm.prank(w);
            keys.buy{value: c}(id, 1);
            spent += c;
        }
        // all in one block
        for (uint256 i = 0; i < n; i++) {
            address w = address(uint160(0xBEEF00 + i));
            vm.prank(w);
            keys.post(id, "spam");
        }
        emit log_named_uint("wei to buy 20 posts/block into a fresh clan", spent);
        // 4.93 HYPE at CURVE_DIVISOR 640: about $330 at $67 a HYPE, the same
        // dollar floor the ETH-priced curve set.
        assertLt(spent, 5 ether, "twenty posts per block cost under 5 HYPE of keys");
    }

    // ------------------------------------------------------------------ R6

    /// The contract vets the pledger (member + NFT owner) but not the position:
    /// any pool, any pair, any liquidity is accepted. That is deliberate - the
    /// docs promise that positions in pairs with no WHYPE/USDC side are COUNTED,
    /// not valued, so an on-chain allowlist would break a documented feature
    /// and make the contract carry Uniswap decoding it does not need.
    ///
    /// The attack under review (a FAKE/USDC pool initialised at an
    /// absurd price, a single-sided FAKE position, one wallet takes the board)
    /// lived in the VALUATION: the app's valuation code priced a position at its own
    /// pool's sqrtPrice. It now prices only the WHYPE/USDC leg, at the canonical
    /// HYPE/USD, never at the position's own pool; the app's own test suite (not in
    /// this repository) holds the regression for that half. This test
    /// pins the contract half so the two stay in agreement.
    function test_R6_pledgeAcceptsAnyPool_valuationPricesOnlyTheQuoteLeg() public {
        MockPosm posm = _etchPosm();
        vm.prank(mallory);
        uint256 id = keys.createClan("solo", "");
        // a position the mock manager says mallory owns; the contract never
        // asks which pool it is in, what its liquidity is, or if it is in range
        posm.setOwner(31337, mallory);
        vm.prank(mallory);
        keys.pledgePosition(id, 3, 31337);
        assertEq(keys.pledgedTo(3, 31337), id);
        assertEq(keys.getSubject(id).positionCount, 1, "counted on chain; valued off chain");
    }
}
