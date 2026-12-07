// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Test.sol";
import {PlatomusV4Router, PoolKey} from "../src/PlatomusV4Router.sol";

/*
 * The v4 router against the real chain.
 *
 * This one had to be a fork test more than any other contract here. v4 swaps
 * happen inside a callback from a singleton, through a hook that belongs to
 * somebody else. On Elysium the native HYPE/USDC pool is hooked with a zero LP
 * fee, which means the hook sets the price of trading, and the deepest
 * WHYPE/USDC pool (the app's HYPE/USD reference) is hooked with a dynamic fee.
 * A mock would be a mock of my guess about those hooks.
 *
 *   forge test --match-contract PlatomusV4RouterForkTest --fork-url $ELYSIUM_RPC_URL
 */

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
}

contract PlatomusV4RouterForkTest is Test {
    PlatomusV4Router router;

    address constant USDC = 0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65; // 6 decimals
    address constant WHYPE = 0xbA876237B0F021A6c6D852d6c26E107997cC5E81;
    /// Hook of the native HYPE/USDC pool 0xf3ac4f8e...6573 (fee 0, tickSpacing 400).
    address constant HOOK = 0x506F3dFBa030AbD60f1e5c9ac0815d67Aff614C0;
    /// Hook of the WHYPE/USDC pool 0x7bc032d7...2752 (dynamic fee, tickSpacing 10).
    address constant DYNAMIC_HOOK = 0xBA9D1F542E82289aA658049Aaa8C575340D43DE3;
    address constant MANAGER = 0xE2e105d3F7209A9DA11f83cCf3E7398a753823F1;

    address alice = makeAddr("alice");

    function setUp() public {
        router = new PlatomusV4Router();
    }

    function _skipIfNoFork() internal view returns (bool) {
        if (block.chainid != 99901) {
            console.log("not forked onto Elysium (chainid %s); skipping", block.chainid);
            return true;
        }
        return false;
    }

    /// The live native HYPE/USDC pool: native HYPE is currency0, and it has a hook.
    function _hypeUsdc() internal pure returns (PoolKey memory) {
        return PoolKey({
            currency0: address(0),
            currency1: USDC,
            fee: 0,
            tickSpacing: 400,
            hooks: HOOK
        });
    }

    /// The deepest WHYPE/USDC pool: USDC is currency0, WHYPE currency1, and the
    /// hook sets a dynamic fee per swap (the 0x800000 flag).
    function _usdcWhype() internal pure returns (PoolKey memory) {
        return PoolKey({
            currency0: USDC,
            currency1: WHYPE,
            fee: 0x800000,
            tickSpacing: 10,
            hooks: DYNAMIC_HOOK
        });
    }

    /// Native HYPE in, through a hooked pool with no LP fee of its own.
    function test_buys_usdc_with_native_hype() public {
        if (_skipIfNoFork()) return;

        vm.deal(alice, 1 ether);
        uint256 before = IERC20(USDC).balanceOf(alice);

        vm.prank(alice);
        uint256 out = router.exactInputSingle{value: 0.01 ether}(
            PlatomusV4Router.ExactInputSingleParams({
                key: _hypeUsdc(),
                zeroForOne: true, // selling currency0, which is native HYPE
                amountIn: 0.01 ether,
                amountOutMinimum: 1,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );

        assertGt(out, 0, "the swap returned nothing");
        assertEq(IERC20(USDC).balanceOf(alice) - before, out, "what arrived is not what was reported");
        // The router is a pipe: nothing may stay in it.
        assertEq(address(router).balance, 0, "the router kept HYPE");
        assertEq(IERC20(USDC).balanceOf(address(router)), 0, "the router kept tokens");
        // At most the amount asked for, and any remainder came home.
        assertGe(alice.balance, 1 ether - 0.01 ether, "more HYPE left the wallet than was offered");
        console.log("bought %s USDC wei for 0.01 HYPE through a hooked pool", out);
    }

    /// Selling it back, which is the other half of a Buy/Sell panel.
    function test_sells_usdc_back_for_hype() public {
        if (_skipIfNoFork()) return;

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        uint256 bought = router.exactInputSingle{value: 0.02 ether}(
            PlatomusV4Router.ExactInputSingleParams({
                key: _hypeUsdc(),
                zeroForOne: true,
                amountIn: 0.02 ether,
                amountOutMinimum: 1,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        assertGt(bought, 0, "nothing to sell back");

        uint256 hypeBefore = alice.balance;
        vm.startPrank(alice);
        IERC20(USDC).approve(address(router), bought);
        uint256 back = router.exactInputSingle(
            PlatomusV4Router.ExactInputSingleParams({
                key: _hypeUsdc(),
                zeroForOne: false, // selling currency1, which is USDC
                amountIn: bought,
                amountOutMinimum: 1,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        vm.stopPrank();

        assertGt(back, 0, "the sale returned nothing");
        assertEq(alice.balance - hypeBefore, back, "the HYPE did not arrive");
        assertEq(IERC20(USDC).balanceOf(alice), 0, "the tokens were not fully sold");
        assertEq(address(router).balance, 0, "the router kept HYPE");
        console.log("sold %s USDC wei back for %s wei", bought, back);
    }

    /// The app's HYPE/USD reference pool: an ERC-20 in (USDC, pulled through
    /// sync/transfer/settle) and an ERC-20 out (WHYPE), with the hook choosing
    /// the fee for this swap.
    function test_swaps_through_the_dynamic_fee_whype_usdc_pool() public {
        if (_skipIfNoFork()) return;

        uint256 amountIn = 50 * 1e6;
        _fund(USDC, alice, amountIn);
        uint256 before = IERC20(WHYPE).balanceOf(alice);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(router), amountIn);
        uint256 out = router.exactInputSingle(
            PlatomusV4Router.ExactInputSingleParams({
                key: _usdcWhype(),
                zeroForOne: true, // selling currency0, which is USDC
                amountIn: amountIn,
                amountOutMinimum: 1,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        vm.stopPrank();

        assertGt(out, 0, "the swap returned nothing");
        assertEq(IERC20(WHYPE).balanceOf(alice) - before, out, "what arrived is not what was reported");
        assertEq(IERC20(USDC).balanceOf(alice), 0, "the input was not fully spent");
        assertEq(IERC20(USDC).balanceOf(address(router)), 0, "the router kept input");
        assertEq(IERC20(WHYPE).balanceOf(address(router)), 0, "the router kept output");
        // 50 USDC at a HYPE price anywhere between $5 and $5,000.
        assertGt(out, 0.01 ether, "50 USDC bought implausibly little WHYPE");
        assertLt(out, 10 ether, "50 USDC bought implausibly much WHYPE");
        console.log("bought %s WHYPE wei for 50 USDC through the dynamic-fee pool", out);
    }

    /**
     * INVARIANT 2, against a real hook rather than a mock of one.
     *
     * On a hooked pool the hook, not the pool, decides what a trade costs. The
     * only thing standing between a caller and a hook that takes most of a swap
     * is amountOutMinimum, so it has to bite.
     */
    function test_refuses_a_fill_worse_than_asked() public {
        if (_skipIfNoFork()) return;

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert();
        router.exactInputSingle{value: 0.01 ether}(
            PlatomusV4Router.ExactInputSingleParams({
                key: _hypeUsdc(),
                zeroForOne: true,
                amountIn: 0.01 ether,
                // A trillion USDC: more than 0.01 HYPE could buy at any price
                // this pool has ever had.
                amountOutMinimum: 1e18,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        // A reverted swap leaves the caller exactly as they were.
        assertEq(alice.balance, 1 ether, "HYPE was spent by a reverted swap");
    }

    /// A pool that does not exist must fail, not silently do nothing.
    function test_a_pool_that_does_not_exist_reverts() public {
        if (_skipIfNoFork()) return;

        // Not the obvious 0.3% / 60 key: on Elysium a plain native HYPE/USDC
        // pool exists at exactly that key. Nobody has initialised this one
        // (StateView reads slot0 as zero for its id on 2026-12-02).
        PoolKey memory nowhere = PoolKey({
            currency0: address(0),
            currency1: USDC,
            fee: 7777,
            tickSpacing: 77,
            hooks: address(0)
        });

        vm.deal(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert();
        router.exactInputSingle{value: 0.01 ether}(
            PlatomusV4Router.ExactInputSingleParams({
                key: nowhere,
                zeroForOne: true,
                amountIn: 0.01 ether,
                amountOutMinimum: 1,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        assertEq(alice.balance, 1 ether, "HYPE was spent on a pool that is not there");
    }

    /// Nobody but the manager may reach the callback, whatever they encode.
    function test_callback_is_refused_from_anywhere_else() public {
        if (_skipIfNoFork()) return;
        PlatomusV4Router.ExactInputSingleParams memory p = PlatomusV4Router.ExactInputSingleParams({
            key: _hypeUsdc(),
            zeroForOne: true,
            amountIn: 1 ether,
            amountOutMinimum: 0,
            recipient: alice,
            deadline: block.timestamp + 300
        });
        vm.prank(alice);
        vm.expectRevert(PlatomusV4Router.NotTheManager.selector);
        router.unlockCallback(abi.encode(p, alice));
    }

    /*
     * Give an address a token balance by writing the slot. Elysium's USDC is an
     * OpenZeppelin upgradeable token with balances at slot 51, so the search
     * runs past the first dozen, and fails loudly rather than funding nothing.
     */
    function _fund(address token, address who, uint256 amount) internal {
        for (uint256 slot = 0; slot < 64; slot++) {
            bytes32 key = keccak256(abi.encode(who, slot));
            bytes32 prior = vm.load(token, key);
            vm.store(token, key, bytes32(amount));
            if (IERC20(token).balanceOf(who) == amount) return;
            vm.store(token, key, prior);
        }
        revert("could not find the balance slot for this token");
    }
}
