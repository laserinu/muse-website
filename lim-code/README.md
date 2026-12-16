# LIM — Linu Muse (TESTNET ONLY)

Soulbound LIM token + NFT, WETH9-style wrapped native, Uniswap-V2-style DEX,
LP staking, and a lock/mint bridge. No external dependencies. Solidity 0.8.26,
optimizer 200 runs. Never deploy to mainnet with this code as-is; no seed/key
is stored anywhere in this repo.

## Contracts (`src/`)
- `LinuMuse.sol` — LIM, 18 dec. User-to-user transfers blocked; allowed only
  if either side is owner or whitelisted (pair/router/bridge/staking).
  `mint` = owner + owner-appointed minters (`setMinter`, for the bridge);
  `burn(uint)` self, `burn(address,uint)` owner.
- `LinuMuseNFT.sol` — soulbound ERC721 + metadata + ERC165, per-token URI
  with `baseURI + tokenId` fallback. All transfers revert; mint owner-only,
  burn by holder or contract owner.
- `WrappedNative.sol` — deposit/withdraw, constructor `(name, symbol)`.
- `LimFactory.sol` — `createPair/getPair/allPairs`, `feeTo/feeToSetter`
  (feeTo stored for compatibility; pair does not mint protocol fee).
- `LimPair.sol` — constant product, 0.3% fee, mint/burn/swap/sync/skim,
  UQ112 price accumulators, flash-swap callback (`limCall`), transferable LP.
- `LimRouter.sol` — add/remove liquidity (+ETH variants), exact-in swaps
  (tokens/ETH), `quote/getAmountOut/getAmountsOut`, deadline + slippage.
- `LimStaking.sol` — stake LP, LIM rewards from owner-funded pool,
  pro-rata by stake x time at `rewardRate` (LIM/sec). Claim is capped at
  pool balance and keeps the remainder accrued; empty pool never reverts.
- `LimBridge.sol` — `lock` (escrow) / `mintWrapped` (relayer) /
  `burnForUnlock` / `unlock` (relayer). Replay: contract-computed
  `keccak256(kind, srcChain, thisChain, nonce, to, amount)`, processed once.
  Owner + relayer roles, pausable.

## Deploy constructor args
| Contract | Args |
|---|---|
| LinuMuse | none (owner = deployer) |
| LinuMuseNFT | `baseURI` (may be `""`) |
| WrappedNative | `name, symbol` e.g. `"Wrapped Native", "WNATIVE"` |
| LimFactory | `feeToSetter` |
| LimRouter | `factory, wrappedNative` |
| LimStaking | `stakingToken (LP pair), rewardToken (LIM)` |
| LimBridge | `lim` |
| LimPair | none — only via `LimFactory.createPair(tokenA, tokenB)` |

## Init sequence (per chain, after deploy — see `script/Deploy.s.sol`)
1. Deploy LIM, NFT, WrappedNative, Factory, Router.
2. `pair = factory.createPair(LIM, WrappedNative)`
3. Deploy `LimStaking(pair, LIM)` and `LimBridge(LIM)`.
4. On LIM: `setWhitelisted(pair,true)`, `setWhitelisted(router,true)`,
   `setWhitelisted(staking,true)`, `setWhitelisted(bridge,true)`.
   **Without this, swaps/liquidity/staking-rewards/bridge all revert soulbound.**
5. On LIM: `setMinter(bridge,true)` (needed for `mintWrapped`).
6. On bridge: `setRelayer(relayer,true)` (owner is implicit relayer).
7. Owner mints LIM distribution; seed liquidity via
   `router.addLiquidityETH` (approve LIM to router first).
8. Staking: owner approves LIM to staking, `fundRewards(amount)`,
   `setRewardRate(limPerSecond)`.
9. Any new pair involving LIM later must also be whitelisted on LIM.

## Test
`forge test -vv` — 12 tests: soulbound block, whitelist/owner transfer,
mint/burn, NFT soulbound, wrapped deposit/withdraw, factory, router
add/remove liquidity, direct pair mint/burn/sync/skim, swaps (+slippage/
deadline reverts), staking claim, staking empty-pool, bridge
lock/mint/burn/unlock + replay + escrow checks.
