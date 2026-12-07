// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Test, console} from "forge-std/Test.sol";
import {PlatomusKeys} from "../src/PlatomusKeys.sol";
import {IV3PositionManager} from "../src/PlatomusLens.sol";

/*
 * The pledge rule against the REAL v3 NonfungiblePositionManager, on a fork of
 * Elysium (chain 99901). The unit tests prove the rule against a mock; this proves
 * the mock behaves like the manager (ownerOf reverts for a burned id, returns
 * the holder otherwise) and that the wrapped staticcall decodes what the real
 * contract returns.
 *
 *   forge test --match-contract PlatomusKeysForkTest --fork-url $ELYSIUM_RPC_URL
 *
 * Skips (passes trivially) without a fork; run it with --fork-url (see the README).
 */
interface IEnumerable {
    function totalSupply() external view returns (uint256);
    function tokenByIndex(uint256 index) external view returns (uint256);
}

contract PlatomusKeysForkTest is Test {
    PlatomusKeys keys;
    IV3PositionManager constant V3_POSM =
        IV3PositionManager(0xF025e0Fe9E331A0eF05c2ad3C4E9C64b625cda6f);

    function setUp() public {
        keys = new PlatomusKeys(makeAddr("feeDest"));
    }

    function _skipIfNoFork() internal view returns (bool) {
        if (block.chainid != 99901) {
            console.log("not forked onto Elysium (chainid %s); skipping", block.chainid);
            return true;
        }
        return false;
    }

    /// Any live v3 position held by an EOA, walking the newest ids first.
    /// Elysium's manager has minted under two thousand positions (ids 1..~1900
    /// on 2026-12-02), so the walk goes through the enumerable index rather than
    /// guessing an id range that would go stale.
    function _someV3Position() internal view returns (address holder, uint256 tokenId) {
        uint256 total = IEnumerable(address(V3_POSM)).totalSupply();
        for (uint256 i = total; i > 0 && i + 120 > total; i--) {
            uint256 id = IEnumerable(address(V3_POSM)).tokenByIndex(i - 1);
            (bool ok, bytes memory data) =
                address(V3_POSM).staticcall(abi.encodeWithSignature("ownerOf(uint256)", id));
            if (!ok || data.length < 32) continue;
            address owner = abi.decode(data, (address));
            if (owner != address(0) && owner.code.length == 0) return (owner, id);
        }
        return (address(0), 0);
    }

    function test_fork_managersHaveCode() public view {
        if (_skipIfNoFork()) return;
        assertGt(keys.V3_POSM().code.length, 0, "v3 position manager is deployed");
        assertGt(keys.V4_POSM().code.length, 0, "v4 position manager is deployed");
    }

    function test_fork_pledgeAgainstTheRealManager() public {
        if (_skipIfNoFork()) return;
        (address holder, uint256 tokenId) = _someV3Position();
        assertTrue(holder != address(0), "found a live v3 position held by an EOA");

        // the holder founds a clan; a member who does not hold the NFT tries first
        vm.prank(holder);
        uint256 id = keys.createClan("fork", "");
        address stranger = makeAddr("stranger");
        vm.prank(holder);
        keys.addMember(id, stranger);
        vm.prank(stranger);
        vm.expectRevert(PlatomusKeys.NotPositionOwner.selector);
        keys.pledgePosition(id, 3, tokenId);

        // the real owner pledges the position it really owns
        vm.prank(holder);
        keys.pledgePosition(id, 3, tokenId);
        assertEq(keys.pledgedTo(3, tokenId), id);
        assertEq(keys.pledges(id).length, 1);

        // the stranger cannot unpledge while the holder still owns it
        vm.prank(stranger);
        vm.expectRevert(PlatomusKeys.NotPositionOwner.selector);
        keys.unpledgePosition(id, 3, tokenId);

        // an id that cannot exist: the real manager reverts, we say NotPositionOwner
        vm.prank(holder);
        vm.expectRevert(PlatomusKeys.NotPositionOwner.selector);
        keys.pledgePosition(id, 3, type(uint256).max);

        console.log("pledged v3 #%s for %s", tokenId, holder);
    }
}
