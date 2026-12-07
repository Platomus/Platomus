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
 * wallet with real USDC by writing its balance slot, and buys another
 * project's token through a live USDC pool. If the init code hash were wrong,
 * poolFor would point at an empty address and this would revert rather than
 * quietly passing. A second test sells native HYPE through a live WHYPE pool,
 * the path where the router wraps the caller's HYPE itself.
 *
 * TRAP: live pools get emptied. BOZO/USDC 0.01% (about $18k deep on
 * 2026-12-02) and WHYPE/BUGCAT 0.01% were emptied by 2026-12-07: zero
 * liquidity in range and only dust left in either pool. A swap into such a
 * pool walks every tick to the price limit (about 37M gas), takes nothing,
 * and the router refuses to settle a zero amount (ZeroAmount). That is the
 * router behaving correctly on a dead pool, not a broken router, but it made
 * these tests fail for a reason that had nothing to do with the code. So each
 * swap test now takes the first pool from a short list that has code,
 * liquidity in range and the output token in it at the fork block, and logs
 * which one it used. Only if every candidate is empty does it skip, and it
 * says why. The checks on each swap are unchanged, except that the
 * slippage test now demands TooLittleReceived itself, since a bare
 * expectRevert also passed on the dead pool.
 *
 *   forge test --match-contract PlatomusRouterForkTest --fork-url $ELYSIUM_RPC_URL
 */

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function decimals() external view returns (uint8);
}

interface IUniswapV3PoolState {
    function liquidity() external view returns (uint128);
}

contract PlatomusRouterForkTest is Test {
    PlatomusRouter router;

    address constant BOZO = 0xc079402DA2caF3E7B11a317ADBb7f851d8EDf4E1;
    address constant USDC = 0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65; // 6 decimals
    address constant BOZO_USDC_100 = 0xb8380f2e4Da860c9652D0999b1Ea8Db7629aceCe;
    address constant WHYPE = 0xbA876237B0F021A6c6D852d6c26E107997cC5E81;
    address constant BUGCAT = 0xD52e8Cdbc90CE005bDf7716CF8fCA37e6d510Ec8;
    address constant WHYPE_BUGCAT_100 = 0x9aA0A3838d942545Ed46c154cE1244D0E8418792;
    // More live v3 pools, all on the canonical factory (checked at block 19346824).
    address constant TROY = 0x597E37295E8Ee74d55969def5007dD5Afb3A6b2a; // Troy/USDC 1%
    address constant NVDA3L = 0xC4be5f25DFaA81ed188dB01fEE37e2ED4163C8D5; // xyz:NVDA3L/USDC 1%
    address constant ROTPRESS = 0xa947F187bb2C82Bb17b6eaCf1969592f34755823; // ROTPRESS/WHYPE 0.01%
    address constant ULBCL = 0xe07ED0E5a2847F92F7e6e60FCaaFf317f3baE8e3; // WHYPE/ULBCL 0.01%
    address constant NIO = 0x2A0708EE6AAdF78E53969B759f7c1A2c4742683E; // NIO/WHYPE 0.01%

    struct Route {
        address tokenOut;
        uint24 fee;
    }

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

    /// A real swap: USDC in, another project's token out, through a live pool.
    function test_buys_a_token_with_usdc() public {
        if (_skipIfNoFork()) return;
        (address tokenOut, uint24 fee,) = _pickLive(USDC, _usdcRoutes());

        uint256 amountIn = 10 * 1e6; // USDC is 6 decimals; small next to pools a few $k deep
        _fund(USDC, alice, amountIn);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(router), amountIn);
        uint256 before = IERC20(tokenOut).balanceOf(alice);

        uint256 out = router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: USDC,
                tokenOut: tokenOut,
                fee: fee,
                amountIn: amountIn,
                amountOutMinimum: 1, // any fill; the point is that it fills
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        vm.stopPrank();

        assertGt(out, 0, "the swap returned nothing");
        assertEq(IERC20(tokenOut).balanceOf(alice) - before, out, "the reported amount is not what arrived");
        assertEq(IERC20(USDC).balanceOf(alice), 0, "the input was not fully spent");
        // The router is a pipe: nothing may stay in it.
        assertEq(IERC20(tokenOut).balanceOf(address(router)), 0, "the router kept output");
        assertEq(IERC20(USDC).balanceOf(address(router)), 0, "the router kept input");
        console.log("bought %s wei of %s for 10 USDC", out, tokenOut);
    }

    /// Native HYPE in: the router wraps it to WHYPE and pays the pool itself.
    function test_sells_native_hype_for_a_token() public {
        if (_skipIfNoFork()) return;
        (address tokenOut, uint24 fee,) = _pickLive(WHYPE, _whypeRoutes());

        vm.deal(alice, 1 ether);
        uint256 before = IERC20(tokenOut).balanceOf(alice);

        vm.prank(alice);
        uint256 out = router.exactInputSingle{value: 0.1 ether}(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: WHYPE,
                tokenOut: tokenOut,
                fee: fee,
                amountIn: 0.1 ether,
                amountOutMinimum: 1,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );

        assertGt(out, 0, "the swap returned nothing");
        assertEq(IERC20(tokenOut).balanceOf(alice) - before, out, "the reported amount is not what arrived");
        assertEq(alice.balance, 0.9 ether, "exactly 0.1 HYPE left the wallet");
        assertEq(address(router).balance, 0, "the router kept HYPE");
        assertEq(IERC20(WHYPE).balanceOf(address(router)), 0, "the router kept WHYPE");
        console.log("bought %s wei of %s for 0.1 HYPE", out, tokenOut);
    }

    /// The slippage guard is the only protection a caller has; it must bite.
    function test_reverts_when_the_fill_is_worse_than_asked() public {
        if (_skipIfNoFork()) return;
        // A live pool, so the revert below can only be the slippage guard. On
        // an empty pool a bare expectRevert would also pass, on ZeroAmount.
        (address tokenOut, uint24 fee,) = _pickLive(USDC, _usdcRoutes());

        uint256 amountIn = 10 * 1e6;
        _fund(USDC, alice, amountIn);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(router), amountIn);
        // No pool can pay out the largest uint256, so this must be the guard.
        vm.expectPartialRevert(PlatomusRouter.TooLittleReceived.selector);
        router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: USDC,
                tokenOut: tokenOut,
                fee: fee,
                amountIn: amountIn,
                amountOutMinimum: type(uint256).max,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        vm.stopPrank();
        // The revert must leave the caller whole, not half-swapped.
        assertEq(IERC20(USDC).balanceOf(alice), amountIn, "the input was spent by a reverted swap");
    }

    function _usdcRoutes() internal pure returns (Route[] memory r) {
        r = new Route[](3);
        r[0] = Route(TROY, 10000);
        r[1] = Route(NVDA3L, 10000);
        r[2] = Route(BOZO, 100); // empty since 2026-12-07; kept in case it is refilled
    }

    function _whypeRoutes() internal pure returns (Route[] memory r) {
        r = new Route[](4);
        r[0] = Route(ROTPRESS, 100);
        r[1] = Route(ULBCL, 100);
        r[2] = Route(NIO, 100);
        r[3] = Route(BUGCAT, 100); // empty since 2026-12-07; kept in case it is refilled
    }

    /*
     * The first candidate pool that can actually trade at the fork block: it
     * has code at the derived address (so the derivation is still proven),
     * liquidity in range, and some of the output token in it. Skips the test,
     * with the reason, only when none of them can.
     */
    function _pickLive(address tokenIn, Route[] memory routes)
        internal
        returns (address tokenOut, uint24 fee, address pool)
    {
        for (uint256 i = 0; i < routes.length; i++) {
            pool = router.poolFor(tokenIn, routes[i].tokenOut, routes[i].fee);
            if (pool.code.length == 0) {
                console.log("candidate %s: no pool at the derived address", pool);
                continue;
            }
            if (IUniswapV3PoolState(pool).liquidity() == 0) {
                console.log("candidate %s: no liquidity in range at block %s", pool, block.number);
                continue;
            }
            if (IERC20(routes[i].tokenOut).balanceOf(pool) == 0) {
                console.log("candidate %s: holds none of the output token", pool);
                continue;
            }
            console.log("using pool %s (fee %s)", pool, uint256(routes[i].fee));
            return (routes[i].tokenOut, routes[i].fee, pool);
        }
        vm.skip(true, "every candidate v3 pool for this input is empty at the fork block");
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
