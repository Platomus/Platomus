// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Test.sol";
import {PlatomusRouter} from "../src/PlatomusRouter.sol";

/*
 * The router against the real chain.
 *
 * The unit tests prove the callback cannot be abused. They cannot prove the
 * thing actually swaps, because a mock pool would be a mock of my own
 * assumptions - and the assumption most likely to be wrong is exactly the one a
 * mock would encode: that the pool address derivation matches THIS chain. So
 * the derivation is proven against Elysium's factory, not assumed.
 *
 * So this deploys the router onto a fork of live Elysium mainnet, funds a
 * wallet with real USDC by writing its balance slot, and buys real BOZO through
 * the BOZO/USDC 0.01% pool (about $18k deep on 2026-12-02; the WHYPE/USDC v3
 * pools are too thin to prove anything). If the init code hash were wrong,
 * poolFor would point at an empty address and this would revert rather than
 * quietly passing. A second test sells native HYPE through the WHYPE/BUGCAT
 * 0.01% pool, the path where the router wraps the caller's HYPE itself.
 *
 *   forge test --match-contract PlatomusRouterForkTest --fork-url $ELYSIUM_RPC_URL
 */

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function decimals() external view returns (uint8);
}

contract PlatomusRouterForkTest is Test {
    PlatomusRouter router;

    address constant BOZO = 0xc079402DA2caF3E7B11a317ADBb7f851d8EDf4E1;
    address constant USDC = 0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65; // 6 decimals
    address constant BOZO_USDC_100 = 0xb8380f2e4Da860c9652D0999b1Ea8Db7629aceCe;
    address constant WHYPE = 0xbA876237B0F021A6c6D852d6c26E107997cC5E81;
    address constant BUGCAT = 0xD52e8Cdbc90CE005bDf7716CF8fCA37e6d510Ec8;
    address constant WHYPE_BUGCAT_100 = 0x9aA0A3838d942545Ed46c154cE1244D0E8418792;

    address alice = makeAddr("alice");

    function setUp() public {
        router = new PlatomusRouter();
    }

    function _skipIfNoFork() internal view returns (bool) {
        if (block.chainid != 99901) {
            console.log("not forked onto Elysium (chainid %s); skipping", block.chainid);
            return true;
        }
        return false;
    }

    /// The derivation, against the chain itself rather than a constant I typed.
    function test_poolFor_finds_a_pool_that_really_exists() public view {
        if (_skipIfNoFork()) return;
        address derived = router.poolFor(BOZO, USDC, 100);
        assertEq(derived, BOZO_USDC_100, "derived the wrong pool");
        assertGt(derived.code.length, 0, "the derived pool has no code on this chain");
        assertEq(router.poolFor(WHYPE, BUGCAT, 100), WHYPE_BUGCAT_100, "derived the wrong WHYPE pool");
        assertGt(WHYPE_BUGCAT_100.code.length, 0, "the WHYPE pool has no code on this chain");
    }

    /// A real swap: USDC in, BOZO out, through the live pool.
    function test_buys_bozo_with_usdc() public {
        if (_skipIfNoFork()) return;

        uint256 amountIn = 100 * 1e6; // USDC is 6 decimals
        _fund(USDC, alice, amountIn);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(router), amountIn);
        uint256 before = IERC20(BOZO).balanceOf(alice);

        uint256 out = router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: USDC,
                tokenOut: BOZO,
                fee: 100,
                amountIn: amountIn,
                amountOutMinimum: 1, // any fill; the point is that it fills
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        vm.stopPrank();

        assertGt(out, 0, "the swap returned nothing");
        assertEq(IERC20(BOZO).balanceOf(alice) - before, out, "the reported amount is not what arrived");
        assertEq(IERC20(USDC).balanceOf(alice), 0, "the input was not fully spent");
        // The router is a pipe: nothing may stay in it.
        assertEq(IERC20(BOZO).balanceOf(address(router)), 0, "the router kept output");
        assertEq(IERC20(USDC).balanceOf(address(router)), 0, "the router kept input");
        console.log("bought %s BOZO wei for 100 USDC", out);
    }

    /// Native HYPE in: the router wraps it to WHYPE and pays the pool itself.
    function test_sells_native_hype_for_bugcat() public {
        if (_skipIfNoFork()) return;

        vm.deal(alice, 1 ether);
        uint256 before = IERC20(BUGCAT).balanceOf(alice);

        vm.prank(alice);
        uint256 out = router.exactInputSingle{value: 0.1 ether}(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: WHYPE,
                tokenOut: BUGCAT,
                fee: 100,
                amountIn: 0.1 ether,
                amountOutMinimum: 1,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );

        assertGt(out, 0, "the swap returned nothing");
        assertEq(IERC20(BUGCAT).balanceOf(alice) - before, out, "the reported amount is not what arrived");
        assertEq(alice.balance, 0.9 ether, "exactly 0.1 HYPE left the wallet");
        assertEq(address(router).balance, 0, "the router kept HYPE");
        assertEq(IERC20(WHYPE).balanceOf(address(router)), 0, "the router kept WHYPE");
        console.log("bought %s BUGCAT wei for 0.1 HYPE", out);
    }

    /// The slippage guard is the only protection a caller has; it must bite.
    function test_reverts_when_the_fill_is_worse_than_asked() public {
        if (_skipIfNoFork()) return;

        uint256 amountIn = 100 * 1e6;
        _fund(USDC, alice, amountIn);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(router), amountIn);
        // 100 USDC cannot buy a billion BOZO: the whole pool holds under 200 million.
        vm.expectRevert();
        router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: USDC,
                tokenOut: BOZO,
                fee: 100,
                amountIn: amountIn,
                amountOutMinimum: 1e9 ether,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        vm.stopPrank();
        // The revert must leave the caller whole, not half-swapped.
        assertEq(IERC20(USDC).balanceOf(alice), amountIn, "the input was spent by a reverted swap");
    }

    /*
     * Give an address a token balance by writing the slot.
     *
     * TRAP: which slot holds `balanceOf` differs per token, so this searches
     * rather than assuming, and fails loudly if it cannot find one. A test that
     * silently funded nothing would "pass" by swapping zero. Elysium's USDC,
     * WHYPE and KNTQ are OpenZeppelin upgradeable tokens whose balances sit at
     * slot 51 (behind Initializable and a fifty-slot gap), so the search runs
     * past the first dozen.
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
