// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Test.sol";
import {PlatomusPass} from "../src/PlatomusPass.sol";

/// @dev A token whose transferFrom can misbehave: return false, return nothing (USDT style) or call back in first.
contract PassToken {
    enum Mode {
        Normal,
        ReturnsFalse,
        NoReturn,
        Reenter
    }

    uint8 public decimals;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    Mode public mode;
    address public target;
    bytes public data;
    bool public reenterOk;
    bytes public reenterRet;

    constructor(uint8 d) {
        decimals = d;
    }

    function setMode(Mode m) external {
        mode = m;
    }

    function setReenter(address t, bytes calldata d) external {
        target = t;
        data = d;
    }

    function mint(address to, uint256 a) external {
        balanceOf[to] += a;
    }

    function approve(address s, uint256 a) external returns (bool) {
        allowance[msg.sender][s] = a;
        return true;
    }

    function transferFrom(address from, address to, uint256 a) external returns (bool) {
        if (mode == Mode.ReturnsFalse) return false;
        if (mode == Mode.Reenter) (reenterOk, reenterRet) = target.call(data);
        require(allowance[from][msg.sender] >= a, "allowance");
        require(balanceOf[from] >= a, "balance");
        allowance[from][msg.sender] -= a;
        balanceOf[from] -= a;
        balanceOf[to] += a;
        if (mode == Mode.NoReturn) {
            assembly ("memory-safe") {
                return(0, 0)
            }
        }
        return true;
    }
}

/// @dev A buyback wallet that refuses HYPE, to prove a failed sweep reverts and keeps the HYPE.
contract RefusingBuyback {
    receive() external payable {
        revert("no");
    }
}

contract PlatomusPassTest is Test {
    uint256 internal constant FEE = 0.0001 ether;
    uint256 internal constant DAY = 1 days;
    address internal constant DEAD = 0x000000000000000000000000000000000000dEaD;

    address internal OWNER = makeAddr("owner");
    address internal BUYBACK = makeAddr("buyback");
    address internal USER = makeAddr("user");
    address internal OTHER = makeAddr("other");

    PlatomusPass internal pass;
    PassToken internal plat;

    function setUp() public {
        vm.warp(1_800_000_000);
        pass = new PlatomusPass(OWNER, BUYBACK, FEE, DAY);
        plat = new PassToken(18);
        plat.mint(USER, 100_000e18);
        vm.deal(USER, 1 ether);
        vm.deal(OTHER, 1 ether);
    }

    function _setToken() internal {
        vm.prank(OWNER);
        pass.setToken(address(plat), 10_000);
    }

    // ------------------------------------------------------------- constructor

    function test_constructor_sets_everything() public view {
        assertEq(pass.owner(), OWNER);
        assertEq(pass.buyback(), BUYBACK);
        assertEq(pass.hypeFee(), FEE);
        assertEq(pass.passLength(), DAY);
        assertTrue(pass.hypeOpen());
        assertFalse(pass.paused());
        assertEq(pass.token(), address(0));
        assertEq(pass.burnAmount(), 0);
        (address t, uint256 b, uint256 f, bool open, bool p, uint256 len, uint256 c) = pass.state();
        assertEq(t, address(0));
        assertEq(b, 0);
        assertEq(f, FEE);
        assertTrue(open);
        assertFalse(p);
        assertEq(len, DAY);
        assertEq(c, 0);
    }

    function test_constructor_rejects_bad_arguments() public {
        vm.expectRevert(PlatomusPass.ZeroAddress.selector);
        new PlatomusPass(address(0), BUYBACK, FEE, DAY);
        vm.expectRevert(PlatomusPass.ZeroAddress.selector);
        new PlatomusPass(OWNER, address(0), FEE, DAY);
        vm.expectRevert(PlatomusPass.ZeroAmount.selector);
        new PlatomusPass(OWNER, BUYBACK, 0, DAY);
        vm.expectRevert(PlatomusPass.FeeTooHigh.selector);
        new PlatomusPass(OWNER, BUYBACK, 0.01 ether + 1, DAY);
        vm.expectRevert(abi.encodeWithSelector(PlatomusPass.BadPassLength.selector, 1 hours - 1));
        new PlatomusPass(OWNER, BUYBACK, FEE, 1 hours - 1);
        vm.expectRevert(abi.encodeWithSelector(PlatomusPass.BadPassLength.selector, 30 days + 1));
        new PlatomusPass(OWNER, BUYBACK, FEE, 30 days + 1);
        // the bounds themselves are fine
        new PlatomusPass(OWNER, BUYBACK, 0.01 ether, 1 hours);
        new PlatomusPass(OWNER, BUYBACK, 1, 30 days);
    }

    // ---------------------------------------------------------------- HYPE path

    function test_hype_pass_starts_now() public {
        assertFalse(pass.hasPass(USER));
        vm.expectEmit(true, false, false, true, address(pass));
        emit PlatomusPass.PaidHype(USER, FEE, block.timestamp + DAY);
        vm.prank(USER);
        uint256 until = pass.payWithHype{value: FEE}();
        assertEq(until, block.timestamp + DAY);
        assertEq(pass.passUntil(USER), until);
        assertTrue(pass.hasPass(USER));
        assertEq(address(pass).balance, FEE, "the toll waits here until swept");
        assertEq(pass.passesPaidHype(), 1);
        assertFalse(pass.hasPass(OTHER), "a pass is per wallet");
    }

    function test_hype_fee_must_be_exact() public {
        vm.startPrank(USER);
        vm.expectRevert(abi.encodeWithSelector(PlatomusPass.WrongFee.selector, FEE - 1, FEE));
        pass.payWithHype{value: FEE - 1}();
        vm.expectRevert(abi.encodeWithSelector(PlatomusPass.WrongFee.selector, FEE + 1, FEE));
        pass.payWithHype{value: FEE + 1}();
        vm.expectRevert(abi.encodeWithSelector(PlatomusPass.WrongFee.selector, 0, FEE));
        pass.payWithHype();
        vm.stopPrank();
        assertEq(pass.passUntil(USER), 0);
        assertEq(address(pass).balance, 0);
    }

    function test_pass_runs_out_after_its_length() public {
        vm.prank(USER);
        uint256 until = pass.payWithHype{value: FEE}();
        vm.warp(until - 1);
        assertTrue(pass.hasPass(USER));
        vm.warp(until);
        assertFalse(pass.hasPass(USER), "ends exactly at passUntil");
    }

    function test_paying_during_a_pass_adds_on_top() public {
        vm.prank(USER);
        uint256 first = pass.payWithHype{value: FEE}();
        vm.warp(block.timestamp + 6 hours);
        vm.prank(USER);
        uint256 second = pass.payWithHype{value: FEE}();
        assertEq(second, first + DAY, "the time left is kept");
    }

    function test_paying_after_a_pass_ended_starts_from_now() public {
        vm.prank(USER);
        uint256 first = pass.payWithHype{value: FEE}();
        vm.warp(first + 3 days);
        vm.prank(USER);
        uint256 second = pass.payWithHype{value: FEE}();
        assertEq(second, block.timestamp + DAY, "an ended pass does not bank time");
    }

    function test_hype_path_can_be_closed_and_reopened() public {
        vm.prank(OWNER);
        pass.setHypeOpen(false);
        vm.prank(USER);
        vm.expectRevert(PlatomusPass.HypeClosed.selector);
        pass.payWithHype{value: FEE}();
        vm.prank(OWNER);
        pass.setHypeOpen(true);
        vm.prank(USER);
        pass.payWithHype{value: FEE}();
        assertTrue(pass.hasPass(USER));
    }

    function test_new_fee_applies_to_the_next_payment() public {
        vm.prank(OWNER);
        pass.setHypeFee(0.0005 ether);
        vm.prank(USER);
        vm.expectRevert(abi.encodeWithSelector(PlatomusPass.WrongFee.selector, FEE, 0.0005 ether));
        pass.payWithHype{value: FEE}();
        vm.prank(USER);
        pass.payWithHype{value: 0.0005 ether}();
    }

    function test_direct_hype_is_refused() public {
        vm.prank(USER);
        (bool ok,) = address(pass).call{value: FEE}("");
        assertFalse(ok, "receive reverts");
        assertEq(address(pass).balance, 0);
        assertFalse(pass.hasPass(USER));
    }

    // ---------------------------------------------------------------- burn path

    function test_burn_path_needs_the_token() public {
        vm.prank(USER);
        vm.expectRevert(PlatomusPass.NoToken.selector);
        pass.payWithBurn();
    }

    function test_burn_path_burns_ten_thousand_to_dead() public {
        _setToken();
        assertEq(pass.burnAmount(), 10_000e18);
        vm.startPrank(USER);
        plat.approve(address(pass), 10_000e18);
        vm.expectEmit(true, false, false, true, address(pass));
        emit PlatomusPass.PaidBurn(USER, 10_000e18, block.timestamp + DAY);
        uint256 until = pass.payWithBurn();
        vm.stopPrank();
        assertEq(until, block.timestamp + DAY);
        assertTrue(pass.hasPass(USER));
        assertEq(plat.balanceOf(DEAD), 10_000e18, "burned to the dead address");
        assertEq(plat.balanceOf(USER), 90_000e18);
        assertEq(plat.balanceOf(address(pass)), 0, "the pass contract never holds the tokens");
        assertEq(pass.totalBurned(), 10_000e18);
        assertEq(pass.passesPaidBurn(), 1);
    }

    function test_burn_path_respects_decimals() public {
        PassToken six = new PassToken(6);
        vm.prank(OWNER);
        pass.setToken(address(six), 10_000);
        assertEq(pass.burnAmount(), 10_000e6);
    }

    function test_burn_path_needs_the_approval_and_the_balance() public {
        _setToken();
        // the token's own reason is not passed through: any failed transferFrom is BurnFailed
        vm.prank(USER);
        vm.expectRevert(PlatomusPass.BurnFailed.selector);
        pass.payWithBurn();
        vm.startPrank(OTHER); // holds no tokens
        plat.approve(address(pass), 10_000e18);
        vm.expectRevert(PlatomusPass.BurnFailed.selector);
        pass.payWithBurn();
        vm.stopPrank();
        assertFalse(pass.hasPass(OTHER));
    }

    function test_burn_path_accepts_a_token_that_returns_nothing() public {
        _setToken();
        plat.setMode(PassToken.Mode.NoReturn);
        vm.startPrank(USER);
        plat.approve(address(pass), 10_000e18);
        pass.payWithBurn();
        vm.stopPrank();
        assertEq(plat.balanceOf(DEAD), 10_000e18);
        assertTrue(pass.hasPass(USER));
    }

    function test_burn_path_rejects_a_token_that_returns_false() public {
        _setToken();
        plat.setMode(PassToken.Mode.ReturnsFalse);
        vm.startPrank(USER);
        plat.approve(address(pass), 10_000e18);
        vm.expectRevert(PlatomusPass.BurnFailed.selector);
        pass.payWithBurn();
        vm.stopPrank();
        assertFalse(pass.hasPass(USER), "a failed burn buys nothing");
        assertEq(pass.totalBurned(), 0);
    }

    function test_burn_path_cannot_be_reentered() public {
        _setToken();
        plat.setMode(PassToken.Mode.Reenter);
        plat.setReenter(address(pass), abi.encodeCall(PlatomusPass.payWithBurn, ()));
        vm.startPrank(USER);
        plat.approve(address(pass), 10_000e18);
        pass.payWithBurn();
        vm.stopPrank();
        assertFalse(plat.reenterOk(), "the inner call was refused");
        assertEq(bytes4(plat.reenterRet()), PlatomusPass.Reentrancy.selector);
        assertEq(pass.passesPaidBurn(), 1, "only the outer payment counted");
        assertEq(pass.passUntil(USER), block.timestamp + DAY);
    }

    function test_both_paths_stack_on_one_pass() public {
        _setToken();
        vm.startPrank(USER);
        plat.approve(address(pass), 10_000e18);
        uint256 a = pass.payWithHype{value: FEE}();
        uint256 b = pass.payWithBurn();
        vm.stopPrank();
        assertEq(b, a + DAY);
    }

    // ---------------------------------------------------------------- set token

    function test_set_token_once_only() public {
        _setToken();
        PassToken other = new PassToken(18);
        vm.prank(OWNER);
        vm.expectRevert(PlatomusPass.TokenAlreadySet.selector);
        pass.setToken(address(other), 1);
        assertEq(pass.token(), address(plat));
        assertEq(pass.burnAmount(), 10_000e18);
    }

    function test_set_token_rejects_bad_input() public {
        vm.startPrank(OWNER);
        vm.expectRevert(PlatomusPass.ZeroAddress.selector);
        pass.setToken(address(0), 10_000);
        vm.expectRevert(PlatomusPass.ZeroAddress.selector);
        pass.setToken(makeAddr("eoa"), 10_000); // no code
        vm.expectRevert(PlatomusPass.ZeroAmount.selector);
        pass.setToken(address(plat), 0);
        vm.stopPrank();
        vm.prank(USER);
        vm.expectRevert(PlatomusPass.NotOwner.selector);
        pass.setToken(address(plat), 10_000);
    }

    // -------------------------------------------------------------- pass length

    function test_pass_length_bounds() public {
        vm.startPrank(OWNER);
        vm.expectRevert(abi.encodeWithSelector(PlatomusPass.BadPassLength.selector, 1 hours - 1));
        pass.setPassLength(1 hours - 1);
        vm.expectRevert(abi.encodeWithSelector(PlatomusPass.BadPassLength.selector, 30 days + 1));
        pass.setPassLength(30 days + 1);
        pass.setPassLength(1 hours);
        assertEq(pass.passLength(), 1 hours);
        pass.setPassLength(30 days);
        assertEq(pass.passLength(), 30 days);
        vm.stopPrank();
    }

    function test_shorter_length_never_shortens_a_pass_already_bought() public {
        vm.prank(USER);
        uint256 until = pass.payWithHype{value: FEE}();
        vm.prank(OWNER);
        pass.setPassLength(1 hours);
        assertEq(pass.passUntil(USER), until, "the end time stands");
        assertTrue(pass.hasPass(USER));
        vm.warp(block.timestamp + 2 hours);
        assertTrue(pass.hasPass(USER), "still the full day");
        vm.prank(USER);
        assertEq(pass.payWithHype{value: FEE}(), until + 1 hours, "the next payment uses the new length");
    }

    // -------------------------------------------------------------------- pause

    function test_pause_stops_new_passes_but_not_running_ones() public {
        _setToken();
        vm.prank(USER);
        pass.payWithHype{value: FEE}();
        vm.prank(OWNER);
        pass.setPaused(true);
        assertTrue(pass.hasPass(USER), "a running pass keeps running");
        vm.startPrank(USER);
        vm.expectRevert(PlatomusPass.IsPaused.selector);
        pass.payWithHype{value: FEE}();
        plat.approve(address(pass), 10_000e18);
        vm.expectRevert(PlatomusPass.IsPaused.selector);
        pass.payWithBurn();
        vm.stopPrank();
        // sweep still works while paused
        pass.sweep();
        assertEq(BUYBACK.balance, FEE);
        vm.prank(OWNER);
        pass.setPaused(false);
        vm.prank(USER);
        pass.payWithHype{value: FEE}();
    }

    // -------------------------------------------------------------------- sweep

    function test_anyone_can_sweep_to_the_buyback_wallet() public {
        vm.prank(USER);
        pass.payWithHype{value: FEE}();
        vm.prank(OTHER);
        pass.payWithHype{value: FEE}();
        vm.expectEmit(true, false, false, true, address(pass));
        emit PlatomusPass.Swept(BUYBACK, 2 * FEE);
        vm.prank(makeAddr("stranger"));
        uint256 amount = pass.sweep();
        assertEq(amount, 2 * FEE);
        assertEq(BUYBACK.balance, 2 * FEE);
        assertEq(address(pass).balance, 0);
        assertEq(pass.totalSwept(), 2 * FEE);
        assertEq(pass.sweep(), 0, "nothing left to sweep");
    }

    function test_sweep_follows_the_buyback_wallet() public {
        vm.prank(USER);
        pass.payWithHype{value: FEE}();
        address keeper = makeAddr("keeper");
        vm.prank(OWNER);
        pass.setBuyback(keeper);
        pass.sweep();
        assertEq(keeper.balance, FEE);
        assertEq(BUYBACK.balance, 0);
    }

    function test_a_refused_sweep_keeps_the_hype() public {
        vm.prank(USER);
        pass.payWithHype{value: FEE}();
        RefusingBuyback bad = new RefusingBuyback();
        vm.prank(OWNER);
        pass.setBuyback(address(bad));
        vm.expectRevert(PlatomusPass.SweepFailed.selector);
        pass.sweep();
        assertEq(address(pass).balance, FEE);
        assertEq(pass.totalSwept(), 0);
    }

    // -------------------------------------------------------------- owner powers

    function test_only_the_owner_sets_things() public {
        vm.startPrank(USER);
        vm.expectRevert(PlatomusPass.NotOwner.selector);
        pass.setHypeFee(1);
        vm.expectRevert(PlatomusPass.NotOwner.selector);
        pass.setHypeOpen(false);
        vm.expectRevert(PlatomusPass.NotOwner.selector);
        pass.setPassLength(2 days);
        vm.expectRevert(PlatomusPass.NotOwner.selector);
        pass.setBuyback(USER);
        vm.expectRevert(PlatomusPass.NotOwner.selector);
        pass.setPaused(true);
        vm.expectRevert(PlatomusPass.NotOwner.selector);
        pass.transferOwnership(USER);
        vm.stopPrank();
    }

    function test_owner_setters_check_their_input() public {
        vm.startPrank(OWNER);
        vm.expectRevert(PlatomusPass.ZeroAmount.selector);
        pass.setHypeFee(0);
        vm.expectRevert(PlatomusPass.FeeTooHigh.selector);
        pass.setHypeFee(0.01 ether + 1);
        vm.expectRevert(PlatomusPass.ZeroAddress.selector);
        pass.setBuyback(address(0));
        pass.setHypeFee(0.01 ether);
        assertEq(pass.hypeFee(), 0.01 ether);
        vm.stopPrank();
    }

    function test_two_step_ownership() public {
        vm.prank(OWNER);
        pass.transferOwnership(USER);
        assertEq(pass.owner(), OWNER, "nothing changes until accepted");
        assertEq(pass.pendingOwner(), USER);
        vm.prank(OTHER);
        vm.expectRevert(PlatomusPass.NotPendingOwner.selector);
        pass.acceptOwnership();
        vm.prank(USER);
        pass.acceptOwnership();
        assertEq(pass.owner(), USER);
        assertEq(pass.pendingOwner(), address(0));
        vm.prank(OWNER);
        vm.expectRevert(PlatomusPass.NotOwner.selector);
        pass.setPaused(true);
        vm.prank(USER);
        pass.setPaused(true);
        assertTrue(pass.paused());
    }

    function test_renounce_is_disabled() public {
        vm.prank(OWNER);
        vm.expectRevert(PlatomusPass.RenounceDisabled.selector);
        pass.renounceOwnership();
    }

    // --------------------------------------------------------------------- fuzz

    /// Any fee but the exact one is refused, and refused payments leave nothing behind.
    function testFuzz_only_the_exact_fee_buys_a_pass(uint256 sent) public {
        sent = bound(sent, 0, 1 ether);
        vm.deal(USER, 2 ether);
        vm.prank(USER);
        if (sent == FEE) {
            pass.payWithHype{value: sent}();
            assertTrue(pass.hasPass(USER));
        } else {
            vm.expectRevert(abi.encodeWithSelector(PlatomusPass.WrongFee.selector, sent, FEE));
            pass.payWithHype{value: sent}();
            assertFalse(pass.hasPass(USER));
            assertEq(address(pass).balance, 0);
        }
    }

    /// A payment at any moment ends at max(now, previous end) + length.
    function testFuzz_extension_rule(uint32 gap, uint32 length) public {
        uint256 len = bound(length, 1 hours, 30 days);
        vm.prank(OWNER);
        pass.setPassLength(len);
        vm.prank(USER);
        uint256 first = pass.payWithHype{value: FEE}();
        vm.warp(block.timestamp + uint256(gap));
        vm.prank(USER);
        uint256 second = pass.payWithHype{value: FEE}();
        uint256 start = first > block.timestamp ? first : block.timestamp;
        assertEq(second, start + len);
        assertGe(second, block.timestamp + len, "never less than one full period from now");
    }

    /// n payments in a row add n periods, and every toll is swept to the buyback wallet.
    function testFuzz_n_payments_add_n_periods_and_all_tolls_sweep(uint8 n) public {
        uint256 count = bound(n, 1, 50);
        uint256 t0 = block.timestamp;
        vm.deal(USER, 1 ether);
        for (uint256 i; i < count; ++i) {
            vm.prank(USER);
            pass.payWithHype{value: FEE}();
        }
        assertEq(pass.passUntil(USER), t0 + count * DAY);
        assertEq(address(pass).balance, count * FEE);
        pass.sweep();
        assertEq(BUYBACK.balance, count * FEE);
        assertEq(pass.passesPaidHype(), count);
    }

    /// Any whole-token burn amount and decimals combination is scaled exactly.
    function testFuzz_set_token_scales_by_decimals(uint8 dec, uint32 whole) public {
        uint256 d = bound(dec, 0, 30);
        uint256 w = bound(whole, 1, type(uint32).max);
        // forge-lint: disable-next-line(unsafe-typecast)
        PassToken t = new PassToken(uint8(d));
        vm.prank(OWNER);
        pass.setToken(address(t), w);
        assertEq(pass.burnAmount(), w * 10 ** d);
    }
}
