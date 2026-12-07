// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Test.sol";
import {PlatomusPass} from "../src/PlatomusPass.sol";
import {PlatomusLaunch} from "../src/PlatomusLaunch.sol";

/*
 * The pass on a fork of live Elysium, deployed with the exact constructor the
 * deploy script uses (owner = buyback = the live pass owner, 0.0001 HYPE, one day).
 *
 * It pays with HYPE, sweeps the tolls to the real buyback address, and then
 * plays the day the token exists: a coin is launched through the LIVE
 * PlatomusLaunch (the same factory a $PLATOMUS launched on Platomus would come
 * from), set on the pass by the owner, and 10,000 of it are burned for a pass.
 *
 *   forge test --match-contract PlatomusPassForkTest --fork-url $ELYSIUM_RPC_URL
 */

interface IERC20Fork {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function transfer(address, uint256) external returns (bool);
    function decimals() external view returns (uint8);
}

contract PlatomusPassForkTest is Test {
    address constant PASS_OWNER = 0xAcac431840CAC07644Fa2cA7465ecCcd23E38B95;
    address constant LIVE_LAUNCH = 0xBe9e24095e97E3278679f40f9A7b0d5e14eaB6b2;
    address constant DEAD = 0x000000000000000000000000000000000000dEaD;
    uint256 constant FEE = 0.0001 ether;

    PlatomusPass pass;
    address alice = makeAddr("alice");
    address bob = makeAddr("bob");

    function _skipIfNoFork() internal view returns (bool) {
        if (block.chainid != 99901) {
            console.log("not forked onto Elysium (chainid %s); skipping", block.chainid);
            return true;
        }
        return false;
    }

    function setUp() public {
        pass = new PlatomusPass(PASS_OWNER, PASS_OWNER, FEE, 1 days);
        vm.deal(alice, 10 ether);
        vm.deal(bob, 1 ether);
    }

    function test_deploys_with_the_launch_constructor() public view {
        if (_skipIfNoFork()) return;
        assertEq(pass.owner(), PASS_OWNER);
        assertEq(pass.buyback(), PASS_OWNER);
        assertEq(pass.hypeFee(), FEE);
        assertEq(pass.passLength(), 1 days);
        assertGt(address(pass).code.length, 0);
    }

    function test_pays_with_hype_and_sweeps_to_the_buyback() public {
        if (_skipIfNoFork()) return;
        uint256 before = PASS_OWNER.balance;

        vm.prank(alice);
        uint256 until = pass.payWithHype{value: FEE}();
        assertEq(until, block.timestamp + 1 days);
        assertTrue(pass.hasPass(alice));
        assertFalse(pass.hasPass(bob));

        vm.prank(bob);
        pass.payWithHype{value: FEE}();

        vm.prank(bob); // anyone may sweep
        assertEq(pass.sweep(), 2 * FEE);
        assertEq(PASS_OWNER.balance, before + 2 * FEE, "the tolls reached the buyback wallet");
        assertEq(address(pass).balance, 0);
    }

    function test_burns_a_coin_from_the_live_launchpad() public {
        if (_skipIfNoFork()) return;
        if (LIVE_LAUNCH.code.length == 0) {
            console.log("live launchpad not deployed at this fork block; skipping");
            return;
        }

        PlatomusLaunch.LaunchParams memory p;
        p.name = "Pass Fork Coin";
        p.symbol = "PFORK";
        p.supply = 1_000_000_000e18;
        p.supplyToPool = 500_000_000e18; // half to the pool, half back to alice
        p.pair = address(0); // native HYPE
        p.fee = 3000;
        p.note = "a coin launched by the pass fork test";

        vm.prank(alice);
        (address coin,,) = PlatomusLaunch(payable(LIVE_LAUNCH)).launch{value: 1 ether}(p);
        uint256 held = IERC20Fork(coin).balanceOf(alice);
        assertGt(held, 10_000e18, "alice holds enough to burn");

        vm.prank(PASS_OWNER);
        pass.setToken(coin, 10_000);
        assertEq(pass.burnAmount(), 10_000e18);

        uint256 deadBefore = IERC20Fork(coin).balanceOf(DEAD);
        vm.startPrank(alice);
        IERC20Fork(coin).approve(address(pass), 10_000e18);
        uint256 until = pass.payWithBurn();
        vm.stopPrank();

        assertEq(until, block.timestamp + 1 days);
        assertTrue(pass.hasPass(alice));
        assertEq(IERC20Fork(coin).balanceOf(DEAD) - deadBefore, 10_000e18, "10,000 burned to the dead address");
        assertEq(IERC20Fork(coin).balanceOf(alice), held - 10_000e18);
        assertEq(IERC20Fork(coin).balanceOf(address(pass)), 0, "the pass never holds the coin");

        // the token can never be swapped for another
        vm.prank(PASS_OWNER);
        vm.expectRevert(PlatomusPass.TokenAlreadySet.selector);
        pass.setToken(coin, 1);
    }
}
