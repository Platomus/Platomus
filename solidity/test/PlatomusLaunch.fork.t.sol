// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Test.sol";
import {PlatomusLaunch} from "../src/PlatomusLaunch.sol";
import {PlatomusCoin} from "../src/PlatomusCoin.sol";
import {PlatomusRouter} from "../src/PlatomusRouter.sol";

/*
 * The launchpad against the real chain.
 *
 * A mock of Uniswap would only prove that my mock agrees with my assumptions,
 * and the assumption most likely to be wrong is the one a mock would encode.
 * So this deploys the factory onto a fork of live Elysium mainnet and launches
 * real coins into real pools: against USDC, against another project's token
 * (bought through PlatomusRouter first), and against native HYPE.
 *
 * TRAP: the token launched against has to be bought from a pool that still
 * trades. This used BOZO from BOZO/USDC 0.01%, which was emptied by
 * 2026-12-07 (zero liquidity in range, dust left), so the buy reverted with
 * the router's ZeroAmount after walking every tick. It now buys from the
 * first of a few live USDC pools that has liquidity in range at the fork
 * block, and skips with the reason only if all of them are empty.
 *
 * The last test is the one that matters most. It launches a coin and then buys
 * it through PlatomusRouter in the next call - no indexer, no waiting, no
 * listing step. If a launch produced a pool that could not actually be traded,
 * everything above it would still pass and the product would still be broken.
 *
 *   forge test --match-contract PlatomusLaunchForkTest --fork-url $ELYSIUM_RPC_URL
 */

interface IERC20 {
    function balanceOf(address) external view returns (uint256);
    function approve(address, uint256) external returns (bool);
    function decimals() external view returns (uint8);
    function symbol() external view returns (string memory);
}

interface IUniswapV3Factory {
    function getPool(address, address, uint24) external view returns (address);
}

interface IUniswapV3Pool {
    function slot0() external view returns (uint160, int24, uint16, uint16, uint16, uint8, bool);
    function liquidity() external view returns (uint128);
    function token0() external view returns (address);
    function token1() external view returns (address);
}

interface IERC721 {
    function ownerOf(uint256) external view returns (address);
}

contract PlatomusLaunchForkTest is Test {
    PlatomusLaunch launch;
    PlatomusRouter router;

    address constant USDC = 0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65; // 6 decimals
    address constant BOZO = 0xc079402DA2caF3E7B11a317ADBb7f851d8EDf4E1; // BOZO/USDC 0.01%, empty since 2026-12-07
    address constant TROY = 0x597E37295E8Ee74d55969def5007dD5Afb3A6b2a; // Troy/USDC 1%
    address constant NVDA3L = 0xC4be5f25DFaA81ed188dB01fEE37e2ED4163C8D5; // xyz:NVDA3L/USDC 1%
    address constant WHYPE = 0xbA876237B0F021A6c6D852d6c26E107997cC5E81;
    address constant FACTORY = 0x1707327F626496A7b5b3872e7E4d2879Df7d7a9f;
    address constant POSM = 0xF025e0Fe9E331A0eF05c2ad3C4E9C64b625cda6f;
    address constant BURN = 0x000000000000000000000000000000000000dEaD;

    address alice = makeAddr("alice");

    function setUp() public {
        launch = new PlatomusLaunch();
        router = new PlatomusRouter();
    }

    function _skipIfNoFork() internal view returns (bool) {
        if (block.chainid != 99901) {
            console.log("not forked onto Elysium (chainid %s); skipping", block.chainid);
            return true;
        }
        return false;
    }

    function _base() internal pure returns (PlatomusLaunch.LaunchParams memory p) {
        p.name = "Platomus Test Coin";
        p.symbol = "PTEST";
        p.supply = 1_000_000_000e18; // one billion
        p.supplyToPool = 1_000_000_000e18; // all of it
        p.fee = 3000;
        p.image = "https://platomus.com/assets/platomus.png";
        p.note = "a coin launched by the fork test";
    }

    /// Everything that must be true after any successful launch, whatever the pair.
    function _assertHealthy(address coin, address pool, uint256 tokenId, address pair) internal view {
        assertEq(IUniswapV3Factory(FACTORY).getPool(coin, pair, 3000), pool, "the factory disagrees");
        assertGt(pool.code.length, 0, "the pool has no code");

        (uint160 sqrtPriceX96,,,,,,) = IUniswapV3Pool(pool).slot0();
        assertGt(sqrtPriceX96, 0, "the pool was never initialised");
        assertGt(IUniswapV3Pool(pool).liquidity(), 0, "the pool holds no liquidity");

        // The factory is a pipe: nothing may stay in it.
        assertEq(IERC20(coin).balanceOf(address(launch)), 0, "the launchpad kept coins");
        assertEq(IERC20(pair).balanceOf(address(launch)), 0, "the launchpad kept the pair asset");
        assertEq(address(launch).balance, 0, "the launchpad kept HYPE");

        // The record must point at what really happened.
        uint256 id = launch.indexOfCoin(coin);
        assertEq(id, launch.count(), "the coin is not indexed at the last id");
        PlatomusLaunch.Launch memory L = launch.launchAt(id - 1);
        assertEq(L.coin, coin);
        assertEq(L.pool, pool);
        assertEq(L.pair, pair);
        assertEq(L.lpTokenId, tokenId);
        assertEq(L.launcher, alice);
        assertEq(IERC20(coin).balanceOf(pool), L.coinInPool, "the stored coin amount is not what is there");

        // The coin has no strings attached.
        assertEq(PlatomusCoin(coin).launcher(), alice);
        assertEq(PlatomusCoin(coin).factory(), address(launch));
    }

    /// Launch against a stablecoin: the ordinary case.
    function test_launches_against_usdc() public {
        if (_skipIfNoFork()) return;

        PlatomusLaunch.LaunchParams memory p = _base();
        p.pair = USDC;
        p.pairAmount = 2_000 * 1e6;
        _fund(USDC, alice, p.pairAmount);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(launch), p.pairAmount);
        (address coin, address pool, uint256 tokenId) = launch.launch(p);
        vm.stopPrank();

        _assertHealthy(coin, pool, tokenId, USDC);
        assertEq(IERC721(POSM).ownerOf(tokenId), alice, "the LP position did not reach the launcher");
        assertEq(IERC20(USDC).balanceOf(alice), 0, "the seed was not fully used");
        // All of the supply was destined for the pool, so almost none may remain
        // with the launcher - only what full-range rounding could not place.
        assertLt(IERC20(coin).balanceOf(alice), p.supply / 1000, "too much supply came back");

        console.log("coin %s in a pool at %s", coin, pool);
        console.log("  %s coin wei and %s USDC wei in the pool", IERC20(coin).balanceOf(pool), IERC20(USDC).balanceOf(pool));
    }

    /// THE POINT OF THE FEATURE: a coin priced in another project's token.
    function test_launches_against_another_token() public {
        if (_skipIfNoFork()) return;
        (address pair, uint24 buyFee) = _pickLiveUsdcPool();

        PlatomusLaunch.LaunchParams memory p = _base();
        p.name = "Pair Maximalist";
        p.symbol = "PAIRMAX";
        p.pair = pair;
        p.fee = 10000;

        // The pair token is bought rather than written into storage: buying it
        // proves the same wallet flow a user takes to get here in the first
        // place, through the router the site itself sends orders to.
        _fund(USDC, alice, 20 * 1e6);
        vm.startPrank(alice);
        IERC20(USDC).approve(address(router), 20 * 1e6);
        p.pairAmount = router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: USDC,
                tokenOut: pair,
                fee: buyFee,
                amountIn: 20 * 1e6,
                amountOutMinimum: 1,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        assertGt(p.pairAmount, 0, "could not buy any of the pair token to launch against");

        IERC20(pair).approve(address(launch), p.pairAmount);
        (address coin, address pool, uint256 tokenId) = launch.launch(p);
        vm.stopPrank();

        assertEq(IUniswapV3Factory(FACTORY).getPool(coin, pair, 10000), pool, "the factory disagrees");
        (uint160 sqrtPriceX96,,,,,,) = IUniswapV3Pool(pool).slot0();
        assertGt(sqrtPriceX96, 0, "the pool was never initialised");
        assertGt(IUniswapV3Pool(pool).liquidity(), 0);
        assertEq(IERC721(POSM).ownerOf(tokenId), alice);
        assertEq(IERC20(pair).balanceOf(address(launch)), 0, "the launchpad kept the pair token");

        // The pool's other side really is the pair token, not a stand-in for it.
        address other = IUniswapV3Pool(pool).token0() == coin
            ? IUniswapV3Pool(pool).token1()
            : IUniswapV3Pool(pool).token0();
        assertEq(other, pair, "the pool is not paired with the token bought");
        console.log("launched %s against %s", coin, IERC20(pair).symbol());
    }

    /// Native HYPE: the caller sends value and never touches WHYPE themselves.
    function test_launches_against_native_hype() public {
        if (_skipIfNoFork()) return;

        PlatomusLaunch.LaunchParams memory p = _base();
        p.pair = address(0);
        p.fee = 3000;
        vm.deal(alice, 3 ether);

        vm.prank(alice);
        (address coin, address pool, uint256 tokenId) = launch.launch{value: 2 ether}(p);

        _assertHealthy(coin, pool, tokenId, WHYPE);

        // TRAP: a full-range mint cannot place both sides to the wei, so the
        // pool gets very slightly less than was sent. What matters is that the
        // remainder came BACK rather than being stranded in the launchpad, so
        // the two are asserted together and must add up exactly.
        uint256 inPool = IERC20(WHYPE).balanceOf(pool);
        uint256 returned = IERC20(WHYPE).balanceOf(alice);
        assertEq(inPool + returned, 2 ether, "wrapped HYPE went missing");
        assertApproxEqRel(inPool, 2 ether, 1e12, "almost all of it should be in the pool");
        assertEq(alice.balance, 1 ether, "the wrong amount of HYPE was taken");
    }

    /// Burning the LP: the position goes somewhere nobody can reach.
    function test_burns_the_lp_position_when_asked() public {
        if (_skipIfNoFork()) return;

        PlatomusLaunch.LaunchParams memory p = _base();
        p.pair = USDC;
        p.pairAmount = 500 * 1e6;
        p.burnLp = true;
        _fund(USDC, alice, p.pairAmount);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(launch), p.pairAmount);
        (address coin, address pool, uint256 tokenId) = launch.launch(p);
        vm.stopPrank();

        assertEq(IERC721(POSM).ownerOf(tokenId), BURN, "the LP position is still reachable");
        PlatomusLaunch.Row[] memory rows = launch.rows(launch.count() - 1, 1);
        assertEq(rows.length, 1);
        assertTrue(rows[0].info.lpBurned, "the record does not say it was burned");
        assertEq(rows[0].lpOwner, BURN, "the live owner disagrees with the record");
        assertEq(rows[0].symbol, "PTEST");
        assertEq(rows[0].pairSymbol, IERC20(USDC).symbol());
        assertEq(rows[0].pairDecimals, 6);
        assertGt(rows[0].sqrtPriceX96, 0);
        assertEq(rows[0].coinNowInPool, IERC20(coin).balanceOf(pool));
        assertEq(rows[0].info.pool, pool);
    }

    /// A partial listing: half in the pool, half kept, and the record says so.
    function test_retained_supply_goes_to_the_launcher() public {
        if (_skipIfNoFork()) return;

        PlatomusLaunch.LaunchParams memory p = _base();
        p.pair = USDC;
        p.pairAmount = 1_000 * 1e6;
        p.supplyToPool = p.supply / 2;
        _fund(USDC, alice, p.pairAmount);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(launch), p.pairAmount);
        (address coin,,) = launch.launch(p);
        vm.stopPrank();

        assertApproxEqRel(
            IERC20(coin).balanceOf(alice), p.supply / 2, 1e15, "the retained half did not come back"
        );
        PlatomusLaunch.Launch memory L = launch.launchAt(launch.count() - 1);
        assertApproxEqRel(L.coinInPool, p.supply / 2, 1e15, "the record disagrees with the split");
    }

    /**
     * THE END TO END PROOF. Launch a coin, then buy it in the very next call.
     *
     * Everything else here can pass while the product is still broken: a pool
     * that exists, is priced and holds liquidity is not necessarily a pool
     * anyone can trade. This buys the coin through PlatomusRouter with no
     * indexing step in between, which is exactly what the site's buy button
     * does after a launch.
     */
    function test_a_fresh_coin_can_be_bought_immediately() public {
        if (_skipIfNoFork()) return;

        PlatomusLaunch.LaunchParams memory p = _base();
        p.pair = USDC;
        p.pairAmount = 5_000 * 1e6;
        p.fee = 3000;
        _fund(USDC, alice, p.pairAmount + 100 * 1e6);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(launch), p.pairAmount);
        (address coin,,) = launch.launch(p);

        uint256 before = IERC20(coin).balanceOf(alice);
        IERC20(USDC).approve(address(router), 100 * 1e6);
        uint256 out = router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: USDC,
                tokenOut: coin,
                fee: 3000,
                amountIn: 100 * 1e6,
                amountOutMinimum: 1,
                recipient: address(0),
                deadline: block.timestamp + 300
            })
        );
        vm.stopPrank();

        assertGt(out, 0, "the swap returned nothing");
        assertEq(IERC20(coin).balanceOf(alice) - before, out, "the buy did not arrive");
        console.log("bought %s wei of a coin launched in the same test", out);
    }

    /// The floor, against the real chain rather than only the validator.
    function test_refuses_a_launch_that_keeps_most_of_the_supply() public {
        if (_skipIfNoFork()) return;

        PlatomusLaunch.LaunchParams memory p = _base();
        p.pair = USDC;
        p.pairAmount = 100 * 1e6;
        p.supplyToPool = p.supply / 10;
        _fund(USDC, alice, p.pairAmount);

        vm.startPrank(alice);
        IERC20(USDC).approve(address(launch), p.pairAmount);
        vm.expectRevert(PlatomusLaunch.PoolShareTooSmall.selector);
        launch.launch(p);
        vm.stopPrank();
        assertEq(launch.count(), 0, "a refused launch was still recorded");
    }

    /*
     * The first USDC pool from a short list of other projects' tokens that can
     * actually trade at the fork block: code at the factory's address,
     * liquidity in range, and some of the token in it. Skips the test, with the
     * reason, only when none of them can.
     */
    function _pickLiveUsdcPool() internal returns (address token, uint24 fee) {
        address[3] memory tokens = [TROY, NVDA3L, BOZO];
        uint24[3] memory fees = [uint24(10000), uint24(10000), uint24(100)];
        for (uint256 i = 0; i < tokens.length; i++) {
            address pool = IUniswapV3Factory(FACTORY).getPool(tokens[i], USDC, fees[i]);
            if (pool == address(0) || pool.code.length == 0) continue;
            if (IUniswapV3Pool(pool).liquidity() == 0) {
                console.log("candidate %s: no liquidity in range at block %s", pool, block.number);
                continue;
            }
            if (IERC20(tokens[i]).balanceOf(pool) == 0) {
                console.log("candidate %s: holds none of the token", pool);
                continue;
            }
            console.log("buying the pair token from pool %s", pool);
            return (tokens[i], fees[i]);
        }
        vm.skip(true, "every candidate USDC pool is empty at the fork block");
    }

    /*
     * Give an address a token balance by writing the slot.
     *
     * TRAP: which slot holds `balanceOf` differs per token, so this searches
     * rather than assuming, and fails loudly if it cannot find one. A test that
     * silently funded nothing would "pass" by launching with dust. Elysium's
     * USDC is an OpenZeppelin upgradeable token whose balances sit at slot 51
     * (behind Initializable and a fifty-slot gap), so the search runs past the
     * first dozen.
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
