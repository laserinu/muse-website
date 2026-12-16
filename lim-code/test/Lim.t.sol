// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import "../src/LinuMuse.sol";
import "../src/LinuMuseNFT.sol";
import "../src/WrappedNative.sol";
import "../src/LimFactory.sol";
import "../src/LimPair.sol";
import "../src/LimRouter.sol";
import "../src/LimStaking.sol";
import "../src/LimBridge.sol";

interface Vm {
    function prank(address) external;
    function startPrank(address) external;
    function stopPrank() external;
    function deal(address, uint256) external;
    function warp(uint256) external;
    function expectRevert() external;
    function expectRevert(bytes calldata) external;
}

contract LimTest {
    Vm constant vm = Vm(0x7109709ECfa91a80626fF3989D68f67F5b1DD12D);
    address alice = address(0xA11CE);
    address bob = address(0xB0B);
    address relayer = address(0xBE1A);

    LinuMuse lim;
    WrappedNative wrapped;
    LimFactory factory;
    LimRouter router;
    LimPair pair;

    // test contract is deployer/owner of everything in setUp
    function setUp() public {
        lim = new LinuMuse();
        wrapped = new WrappedNative("Wrapped Native", "WNATIVE");
        factory = new LimFactory(address(this));
        router = new LimRouter(address(factory), address(wrapped));
        pair = LimPair(factory.createPair(address(lim), address(wrapped)));
        lim.setWhitelisted(address(pair), true);
        lim.setWhitelisted(address(router), true);
        lim.mint(alice, 1_000_000 ether);
        lim.mint(address(this), 1_000_000 ether);
        vm.deal(alice, 100 ether);
        vm.deal(bob, 100 ether);
    }

    // --- assert helpers ---
    function assertEq(uint256 a, uint256 b, string memory m) internal pure { require(a == b, m); }
    function assertEq(address a, address b, string memory m) internal pure { require(a == b, m); }
    function assertTrue(bool c, string memory m) internal pure { require(c, m); }
    function assertGt(uint256 a, uint256 b, string memory m) internal pure { require(a > b, m); }

    function _deadline() internal view returns (uint256) { return block.timestamp + 1000; }

    function _addLiquidity() internal returns (uint256 liquidity) {
        vm.startPrank(alice);
        lim.approve(address(router), type(uint256).max);
        (, , liquidity) = router.addLiquidityETH{value: 10 ether}(
            address(lim), 10_000 ether, 0, 0, alice, _deadline()
        );
        vm.stopPrank();
    }

    // --- LIM soulbound ---
    function testSoulboundBlock() public {
        vm.prank(alice);
        vm.expectRevert(bytes("LIM: soulbound transfer blocked"));
        lim.transfer(bob, 1 ether);

        vm.prank(alice);
        lim.approve(bob, 10 ether); // approve allowed...
        vm.prank(bob);
        vm.expectRevert(bytes("LIM: soulbound transfer blocked")); // ...transferFrom enforces
        lim.transferFrom(alice, bob, 1 ether);
        assertEq(lim.balanceOf(bob), 0, "bob got LIM");
    }

    function testWhitelistAndOwnerTransfer() public {
        lim.setWhitelisted(bob, true); // stand-in for a whitelisted contract
        vm.prank(alice);
        lim.transfer(bob, 5 ether);
        assertEq(lim.balanceOf(bob), 5 ether, "whitelisted transfer failed");

        lim.setWhitelisted(bob, false);
        vm.prank(bob);
        vm.expectRevert(bytes("LIM: soulbound transfer blocked"));
        lim.transfer(alice, 1 ether);

        // owner transfers both ways
        lim.transfer(alice, 7 ether); // owner -> user
        vm.prank(alice);
        lim.transfer(address(this), 2 ether); // user -> owner
        vm.prank(bob);
        lim.transfer(address(this), 1 ether);
    }

    function testMintBurn() public {
        uint256 supply0 = lim.totalSupply();
        vm.prank(alice);
        vm.expectRevert(bytes("LIM: not minter"));
        lim.mint(alice, 1 ether);

        lim.mint(bob, 50 ether);
        assertEq(lim.totalSupply(), supply0 + 50 ether, "mint supply");

        vm.prank(bob);
        lim.burn(20 ether); // self burn
        assertEq(lim.balanceOf(bob), 30 ether, "self burn");

        lim.burn(bob, 10 ether); // owner burn from account
        assertEq(lim.balanceOf(bob), 20 ether, "owner burn");
        assertEq(lim.totalSupply(), supply0 + 20 ether, "burn supply");
    }

    // --- NFT ---
    function testNFTSoulbound() public {
        LinuMuseNFT nft = new LinuMuseNFT("ipfs://base/");
        uint256 id1 = nft.mint(alice, "ipfs://one");
        uint256 id2 = nft.mint(alice, "");
        assertEq(nft.ownerOf(id1), alice, "ownerOf");
        assertEq(nft.balanceOf(alice), 2, "nft balance");
        require(keccak256(bytes(nft.tokenURI(id1))) == keccak256(bytes("ipfs://one")), "tokenURI per-token");
        require(keccak256(bytes(nft.tokenURI(id2))) == keccak256(bytes("ipfs://base/2")), "tokenURI baseURI");
        assertTrue(nft.supportsInterface(0x80ac58cd), "ERC721 interface");
        assertTrue(nft.supportsInterface(0x5b5e139f), "metadata interface");
        assertTrue(nft.supportsInterface(0x01ffc9a7), "ERC165 interface");

        vm.prank(alice);
        vm.expectRevert(bytes("NFT: soulbound"));
        nft.transferFrom(alice, bob, id1);
        vm.prank(alice);
        vm.expectRevert(bytes("NFT: soulbound"));
        nft.safeTransferFrom(alice, bob, id1);

        vm.prank(alice);
        vm.expectRevert(bytes("NFT: not owner"));
        nft.mint(alice, "x");

        vm.prank(alice);
        nft.burn(id1); // holder burn
        assertEq(nft.balanceOf(alice), 1, "after burn");
        nft.burn(id2); // contract-owner burn
        assertEq(nft.totalSupply(), 0, "supply after burns");
    }

    // --- WrappedNative ---
    function testWrappedDepositWithdraw() public {
        vm.startPrank(alice);
        wrapped.deposit{value: 3 ether}();
        assertEq(wrapped.balanceOf(alice), 3 ether, "deposit balance");
        uint256 ethBefore = alice.balance;
        wrapped.withdraw(1 ether);
        assertEq(wrapped.balanceOf(alice), 2 ether, "withdraw balance");
        assertEq(alice.balance, ethBefore + 1 ether, "ETH returned");
        wrapped.transfer(bob, 1 ether); // wrapped is freely transferable
        vm.stopPrank();
        assertEq(wrapped.balanceOf(bob), 1 ether, "wrapped transfer");
    }

    // --- DEX ---
    function testFactory() public {
        assertEq(factory.getPair(address(lim), address(wrapped)), address(pair), "getPair");
        assertEq(factory.getPair(address(wrapped), address(lim)), address(pair), "getPair reverse");
        assertEq(factory.allPairsLength(), 1, "allPairsLength");
        vm.expectRevert(bytes("LimFactory: PAIR_EXISTS"));
        factory.createPair(address(wrapped), address(lim));
        factory.setFeeTo(bob);
        assertEq(factory.feeTo(), bob, "feeTo");
    }

    function testPairAddRemoveLiquidityViaRouter() public {
        uint256 liquidity = _addLiquidity();
        assertGt(liquidity, 0, "no LP minted");
        assertEq(pair.balanceOf(alice), liquidity, "LP balance");
        (uint112 r0, uint112 r1, ) = pair.getReserves();
        assertTrue(r0 > 0 && r1 > 0, "reserves empty");
        assertEq(lim.balanceOf(address(pair)), 10_000 ether, "pair LIM reserve");

        // LP is transferable (needed for staking)
        vm.prank(alice);
        pair.transfer(bob, 1 ether);
        assertEq(pair.balanceOf(bob), 1 ether, "LP transfer");

        // remove half: LP burn must work and return both assets
        uint256 limBefore = lim.balanceOf(alice);
        uint256 ethBefore = alice.balance;
        vm.startPrank(alice);
        pair.approve(address(router), type(uint256).max);
        (uint256 amtToken, uint256 amtETH) = router.removeLiquidityETH(
            address(lim), liquidity / 2, 0, 0, alice, _deadline()
        );
        vm.stopPrank();
        assertGt(amtToken, 4_900 ether, "removed LIM too little");
        assertGt(amtETH, 4.9 ether, "removed ETH too little");
        assertEq(lim.balanceOf(alice), limBefore + amtToken, "LIM not returned");
        assertEq(alice.balance, ethBefore + amtETH, "ETH not returned");
    }

    function testPairDirectMintBurnSyncSkim() public {
        vm.startPrank(alice);
        wrapped.deposit{value: 5 ether}();
        lim.transfer(address(pair), 5_000 ether); // to whitelisted pair: allowed
        wrapped.transfer(address(pair), 5 ether);
        uint256 liquidity = pair.mint(alice);
        assertGt(liquidity, 0, "direct mint");
        pair.sync();
        // skim excess
        lim.transfer(address(pair), 10 ether);
        uint256 before = lim.balanceOf(alice);
        pair.skim(alice);
        assertEq(lim.balanceOf(alice), before + 10 ether, "skim");
        // direct burn: send LP to pair, burn to alice
        pair.transfer(address(pair), liquidity / 2);
        (uint256 a0, uint256 a1) = pair.burn(alice);
        assertTrue(a0 > 0 && a1 > 0, "direct burn amounts");
        vm.stopPrank();
    }

    function testSwaps() public {
        _addLiquidity();
        // quote / getAmountsOut sanity
        assertEq(router.quote(100, 1000, 2000), 200, "quote");
        address[] memory pathETHtoLIM = new address[](2);
        pathETHtoLIM[0] = address(wrapped);
        pathETHtoLIM[1] = address(lim);
        uint256[] memory quoted = router.getAmountsOut(1 ether, pathETHtoLIM);
        assertGt(quoted[1], 900 ether, "quoted LIM out too low"); // ~906 with 0.3% fee

        // swapExactETHForTokens
        uint256 limBefore = lim.balanceOf(bob);
        vm.prank(bob);
        uint256[] memory amounts = router.swapExactETHForTokens{value: 1 ether}(
            quoted[1], pathETHtoLIM, bob, _deadline()
        );
        assertEq(lim.balanceOf(bob), limBefore + amounts[1], "ETH->LIM swap");

        // slippage: impossible min-out reverts
        vm.prank(bob);
        vm.expectRevert(bytes("LimRouter: INSUFFICIENT_OUTPUT_AMOUNT"));
        router.swapExactETHForTokens{value: 1 ether}(1_000_000 ether, pathETHtoLIM, bob, _deadline());

        // deadline: expired reverts
        vm.prank(bob);
        vm.expectRevert(bytes("LimRouter: EXPIRED"));
        router.swapExactETHForTokens{value: 1 ether}(0, pathETHtoLIM, bob, block.timestamp - 1);

        // swapExactTokensForETH (bob sells half his LIM)
        address[] memory pathLIMtoETH = new address[](2);
        pathLIMtoETH[0] = address(lim);
        pathLIMtoETH[1] = address(wrapped);
        uint256 sellAmt = lim.balanceOf(bob) / 2;
        uint256 ethBefore = bob.balance;
        vm.startPrank(bob);
        lim.approve(address(router), type(uint256).max);
        uint256[] memory out = router.swapExactTokensForETH(sellAmt, 0, pathLIMtoETH, bob, _deadline());
        vm.stopPrank();
        assertGt(out[1], 0, "LIM->ETH out zero");
        assertEq(bob.balance, ethBefore + out[1], "ETH received");

        // swapExactTokensForTokens LIM -> WNATIVE
        uint256 wBefore = wrapped.balanceOf(bob);
        vm.prank(bob);
        router.swapExactTokensForTokens(100 ether, 0, pathLIMtoETH, bob, _deadline());
        assertGt(wrapped.balanceOf(bob), wBefore, "LIM->WNATIVE swap");
    }

    // --- Staking ---
    function testStakingStakeWithdrawClaim() public {
        uint256 liquidity = _addLiquidity();
        LimStaking staking = new LimStaking(address(pair), address(lim));
        lim.setWhitelisted(address(staking), true);
        lim.approve(address(staking), type(uint256).max);
        staking.fundRewards(1_000 ether);
        staking.setRewardRate(1 ether); // 1 LIM/sec total

        vm.startPrank(alice);
        pair.approve(address(staking), type(uint256).max);
        staking.stake(liquidity);
        vm.stopPrank();
        assertEq(staking.totalStaked(), liquidity, "totalStaked");

        vm.warp(block.timestamp + 100);
        uint256 earnedAmt = staking.earned(alice);
        assertTrue(earnedAmt > 99 ether && earnedAmt <= 100 ether, "earned ~100");

        uint256 limBefore = lim.balanceOf(alice);
        vm.prank(alice);
        uint256 paid = staking.claim();
        assertTrue(paid > 99 ether && paid <= 100 ether, "claim paid ~100");
        assertEq(lim.balanceOf(alice), limBefore + paid, "reward received");

        vm.prank(alice);
        staking.withdraw(liquidity);
        assertEq(pair.balanceOf(alice), liquidity, "LP withdrawn");
        assertEq(staking.totalStaked(), 0, "stake empty");
    }

    function testStakingEmptyPoolDoesNotBreak() public {
        uint256 liquidity = _addLiquidity();
        LimStaking staking = new LimStaking(address(pair), address(lim));
        lim.setWhitelisted(address(staking), true);
        staking.setRewardRate(1 ether); // rate on, pool EMPTY
        vm.startPrank(alice);
        pair.approve(address(staking), type(uint256).max);
        staking.stake(liquidity);
        vm.stopPrank();
        vm.warp(block.timestamp + 10);

        vm.prank(alice);
        uint256 paid = staking.claim(); // must not revert
        assertEq(paid, 0, "empty pool paid something");
        assertTrue(staking.earned(alice) > 9 ether, "accrual lost on empty pool");

        // partial funding pays what exists, keeps remainder accrued
        lim.approve(address(staking), type(uint256).max);
        staking.fundRewards(4 ether);
        vm.prank(alice);
        paid = staking.claim();
        assertEq(paid, 4 ether, "partial claim");
        assertTrue(staking.earned(alice) > 5 ether, "remainder not kept");

        vm.prank(alice);
        staking.withdraw(liquidity); // withdraw still works
        assertEq(pair.balanceOf(alice), liquidity, "LP back after empty pool");
    }

    // --- Bridge ---
    function testBridgeLockMintBurnUnlockReplay() public {
        // source chain side: lim + bridgeA ; destination side: limB + bridgeB
        LimBridge bridgeA = new LimBridge(address(lim));
        lim.setWhitelisted(address(bridgeA), true);
        bridgeA.setRelayer(relayer, true);

        LinuMuse limB = new LinuMuse();
        LimBridge bridgeB = new LimBridge(address(limB));
        limB.setWhitelisted(address(bridgeB), true);
        limB.setMinter(address(bridgeB), true);
        bridgeB.setRelayer(relayer, true);

        // lock 100 LIM on source (dest chain id 999 simulated)
        uint256 aliceBefore = lim.balanceOf(alice);
        vm.startPrank(alice);
        lim.approve(address(bridgeA), type(uint256).max);
        uint256 nonce = bridgeA.lock(999, alice, 100 ether);
        vm.stopPrank();
        assertEq(nonce, 0, "lock nonce");
        assertEq(lim.balanceOf(address(bridgeA)), 100 ether, "escrow");
        assertEq(lim.balanceOf(alice), aliceBefore - 100 ether, "locked from alice");

        // non-relayer cannot mint
        vm.prank(bob);
        vm.expectRevert(bytes("Bridge: not relayer"));
        bridgeB.mintWrapped(block.chainid, nonce, alice, 100 ether);

        // relayer mints wrapped on destination
        vm.prank(relayer);
        bridgeB.mintWrapped(block.chainid, nonce, alice, 100 ether);
        assertEq(limB.balanceOf(alice), 100 ether, "wrapped minted");

        // replay blocked
        vm.prank(relayer);
        vm.expectRevert(bytes("Bridge: already processed"));
        bridgeB.mintWrapped(block.chainid, nonce, alice, 100 ether);

        // burn 40 wrapped for unlock
        vm.startPrank(alice);
        limB.approve(address(bridgeB), type(uint256).max);
        uint256 burnNonce = bridgeB.burnForUnlock(888, alice, 40 ether); // simulated return chain (both sides share one EVM here)
        vm.stopPrank();
        assertEq(limB.balanceOf(alice), 60 ether, "wrapped burned");
        assertEq(limB.totalSupply(), 60 ether, "wrapped supply");

        // unlock 40 escrow on source (srcChain = 999, the simulated dest)
        vm.prank(relayer);
        bridgeA.unlock(999, burnNonce, alice, 40 ether);
        assertEq(lim.balanceOf(alice), aliceBefore - 60 ether, "unlocked to alice");
        assertEq(lim.balanceOf(address(bridgeA)), 60 ether, "escrow after unlock");

        // unlock replay blocked
        vm.prank(relayer);
        vm.expectRevert(bytes("Bridge: already processed"));
        bridgeA.unlock(999, burnNonce, alice, 40 ether);

        // unlock beyond escrow blocked (fresh nonce)
        vm.prank(relayer);
        vm.expectRevert(bytes("Bridge: insufficient escrow"));
        bridgeA.unlock(999, 77, alice, 1_000 ether);
    }
}
