// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import "forge-std/Test.sol";
import {PlatomusRouter} from "../src/PlatomusRouter.sol";

/*
 * The router's whole risk is its callback: a v3 pool pays out first and then
 * asks to be paid, so the callback is what moves a user's tokens. Anyone who
 * can reach it with the wrong arguments can spend an approval they were never
 * given. These tests attack that, and they attack it without a fork, so they
 * run everywhere and run fast.
 */

contract MockERC20 {
    string public name = "Mock";
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 a = allowance[from][msg.sender];
        require(a >= amount, "allowance");
        allowance[from][msg.sender] = a - amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RouterTest is Test {
    PlatomusRouter router;
    address alice = address(0xA11CE);
    address mallory = address(0xBAD);

    function setUp() public {
        router = new PlatomusRouter();
    }

    /// The address derivation is the whole security model: if it can be made to
    /// point somewhere else, the callback check means nothing.
    function test_poolFor_matches_a_real_mainnet_pool() public view {
        // BOZO / USDC 0.01% on Elysium, checked against the chain (the pool's
        // own token0(), token1() and fee() read back these three values).
        address bozo = 0xc079402DA2caF3E7B11a317ADBb7f851d8EDf4E1;
        address usdc = 0xb47c4C8F73F009CC0C0d3f92B388d13E293F0B65;
        assertEq(router.poolFor(bozo, usdc, 100), 0xb8380f2e4Da860c9652D0999b1Ea8Db7629aceCe);
        // And WHYPE / USDC 0.05%, the pair the app quotes in.
        address whype = 0xbA876237B0F021A6c6D852d6c26E107997cC5E81;
        assertEq(router.poolFor(whype, usdc, 500), 0xDa1D723b149736fD1D33373D5596612070c9eFBc);
        // Order must not matter: a pair is a pair.
        assertEq(router.poolFor(usdc, bozo, 100), router.poolFor(bozo, usdc, 100));
    }

    /// THE ATTACK. Nothing is in flight, so nothing may be paid for.
    function test_callback_refused_when_no_swap_is_in_flight() public {
        MockERC20 token = new MockERC20();
        token.mint(alice, 1_000 ether);
        vm.prank(alice);
        token.approve(address(router), type(uint256).max);

        bytes memory data = abi.encode(address(token), address(0xBEEF), uint24(500));
        vm.prank(mallory);
        vm.expectRevert(PlatomusRouter.NoSwapInFlight.selector);
        router.uniswapV3SwapCallback(int256(1 ether), int256(0), data);

        // Alice keeps every token: an approval to this router is not a licence.
        assertEq(token.balanceOf(alice), 1_000 ether);
    }

    /// A swap with no pool must not reach the callback at all.
    function test_swap_reverts_when_the_pool_does_not_exist() public {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        a.mint(alice, 10 ether);
        vm.startPrank(alice);
        a.approve(address(router), type(uint256).max);
        vm.expectRevert(PlatomusRouter.NoPool.selector);
        router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: address(a),
                tokenOut: address(b),
                fee: 500,
                amountIn: 1 ether,
                amountOutMinimum: 0,
                recipient: address(0),
                deadline: block.timestamp + 60
            })
        );
        vm.stopPrank();
    }

    function test_swap_reverts_after_the_deadline() public {
        MockERC20 a = new MockERC20();
        MockERC20 b = new MockERC20();
        vm.warp(1000);
        vm.expectRevert(PlatomusRouter.Expired.selector);
        router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: address(a),
                tokenOut: address(b),
                fee: 500,
                amountIn: 1 ether,
                amountOutMinimum: 0,
                recipient: address(0),
                deadline: 999
            })
        );
    }

    function test_swap_rejects_zero_and_identical_tokens() public {
        MockERC20 a = new MockERC20();
        vm.expectRevert(PlatomusRouter.ZeroAmount.selector);
        router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: address(a),
                tokenOut: address(0xBEEF),
                fee: 500,
                amountIn: 0,
                amountOutMinimum: 0,
                recipient: address(0),
                deadline: block.timestamp + 60
            })
        );
        vm.expectRevert(PlatomusRouter.SamePool.selector);
        router.exactInputSingle(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: address(a),
                tokenOut: address(a),
                fee: 500,
                amountIn: 1,
                amountOutMinimum: 0,
                recipient: address(0),
                deadline: block.timestamp + 60
            })
        );
    }

    /// HYPE may only arrive as the thing being sold, and only in the right amount.
    function test_eth_must_match_the_swap_it_is_paying_for() public {
        MockERC20 a = new MockERC20();
        vm.deal(alice, 10 ether);
        vm.prank(alice);
        vm.expectRevert(PlatomusRouter.UnexpectedEth.selector);
        router.exactInputSingle{value: 1 ether}(
            PlatomusRouter.ExactInputSingleParams({
                tokenIn: address(a), // not WHYPE
                tokenOut: address(0xBEEF),
                fee: 500,
                amountIn: 1 ether,
                amountOutMinimum: 0,
                recipient: address(0),
                deadline: block.timestamp + 60
            })
        );
    }

    /// Nothing but WHYPE may push HYPE in, so a stray send cannot be stranded here.
    function test_plain_eth_is_refused() public {
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        (bool ok,) = address(router).call{value: 1 ether}("");
        assertFalse(ok, "a plain transfer must revert");
        assertEq(address(router).balance, 0);
    }

    /// The router is a pipe, not a purse: it must never be worth robbing.
    function test_router_holds_nothing() public view {
        assertEq(address(router).balance, 0);
    }
}
