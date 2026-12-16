#!/usr/bin/env node
// LIM own-pool spam sniper — TESTNET ONLY, EOA via Privy agent wallet.
//
// Alternates tiny buys (swapExactETHForTokens) and sells of most of the LIM
// bought (swapExactTokensForETH) against our own UniswapV2-style pool on each
// deployed testnet, non-stop, inside a 25% net quota per chain, NO daily
// target/cap (user clarified 2026-12-16 23:35 GMT+7).
//
// SAFETY MODEL
// - Hard allowlist: only the 22 rotation testnet chain IDs below. Any other
//   chainId in deployments.json (mainnet or unknown) is refused before any
//   RPC send, and the onchain eth_chainId must match the deployment entry.
// - Quota: per chain, NET spend (buys + gas - sell proceeds) is hard-capped
//   at 25% of the native balance at first sniper start. startBalance/cap/
//   spent are persisted in state.json, so restarts resume the same cap and
//   spent total — a restart can never re-anchor or reset the cap. There is
//   NO daily target/cap: it runs non-stop until the 25% quota is reached.
//   Chains whose cap fields were stripped during the brief 2026-12-16
//   uncapping are restored to their exact original caps (LEGACY_CAPS below,
//   from the pre-uncap logs); spent accumulated meanwhile still counts.
// - Every leg is simulated with eth_call and quoted via getAmountsOut with
//   5% slippage minOut before sending. Approvals are exact-amount, to the
//   router only, never unlimited. Only LIM bought by this sniper (tracked as
//   limPending) is ever sold — pre-existing wallet LIM is never touched.
// - Contract code must exist at lim/wrapped/router; router WETH() and pair
//   token0/token1 are cross-checked when those calls answer.
// - Lock file prevents two snipers running at once. Chains run round-robin
//   sequentially (one leg per chain per round) so Privy CLI calls and nonces
//   never race; a stopped/failing chain never blocks the others.
//
// USAGE
//   node sniper.mjs                  live loop, all deployed chains
//   node sniper.mjs --dry-run        plan + simulate only, no sends, no state writes
//   node sniper.mjs --once           one leg per selected chain, then exit
//   node sniper.mjs --chains base-sepolia,4441   subset by key or chainId
//   options: --deployments <path> --state <path> --log <path>
//            --buy-bps 10 (0.1% of balance) --slippage-bps 500
//            --sell-bps 9900 (sell 99% of LIM bought) --delay-ms 1000
//            --max-fails 10 (consecutive failures before a chain stops)
//
// deployments.json: object map or array; per chain:
//   { "base-sepolia": { "rpc": "https://...", "chainId": 84532,
//       "lim": "0x...", "wrapped": "0x...", "router": "0x...", "pair": "0x..." } }
import {execFileSync} from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';

const HOME = process.env.HOME;
const DIR = path.join(HOME, 'workspace/lim');
const WALLET = '0x0A1D2730f4Ae736Bac3D772FaB8607BFd7F650C4';
const PRIVY_CLI = path.join(HOME, 'workspace/privy/agent-cli/node_modules/.bin/privy-agent-wallet');
const RESTORE_IDENTITY = path.join(HOME, 'workspace/privy/restore-privy-machine-identity.sh');

// The 22 rotation testnet chains (~/workspace/testnet-rotation/rotation.mjs).
const TESTNETS = {
  'eth-sepolia': 11155111, 'base-sepolia': 84532, 'arb-sepolia': 421614,
  'op-sepolia': 11155420, 'polygon-amoy': 80002, 'avax-fuji': 43113,
  'linea-sepolia': 59141, 'unichain-sepolia': 1301, 'world-sepolia': 4801,
  'monad-testnet': 10143, 'ink-sepolia': 763373, 'celo-sepolia': 11142220,
  'sonic-testnet': 14601, 'sei-testnet': 1328, 'plume-testnet': 98867,
  'xlayer-testnet': 1952, 'cronos-testnet': 338, 'hyperevm-testnet': 998,
  'xdc-apothem': 51, 'edge-testnet': 33431, 'litvm': 4441,
  'dogeos-testnet': 6281971, 'arc-testnet': 5042002,
};
const ALLOW = new Set(Object.values(TESTNETS));
const KEY_BY_ID = Object.fromEntries(Object.entries(TESTNETS).map(([k, v]) => [v, k]));
// Explicit mainnet denylist (belt and braces; allowlist already excludes them).
const MAINNET = new Set([1, 10, 56, 137, 8453, 42161, 43114, 5042, 4663, 59144,
  130, 480, 146, 1329, 196, 25, 999, 50, 42220, 57073, 324, 534352, 81457]);


const args = process.argv.slice(2);
const opt = (k, d) => { const i = args.indexOf('--' + k); return i >= 0 && args[i + 1] !== undefined ? args[i + 1] : d; };
if (args.includes('--help') || args.includes('-h')) {
  console.log(fs.readFileSync(new URL(import.meta.url), 'utf8').split('\n')
    .filter(l => l.startsWith('//')).map(l => l.slice(3)).join('\n'));
  process.exit(0);
}
const DRY = args.includes('--dry-run');
const ONCE = args.includes('--once');
const ONLY = opt('chains', '') ? opt('chains', '').split(',').map(s => s.trim()).filter(Boolean) : null;
const DEPLOYMENTS_PATH = path.resolve(opt('deployments', path.join(DIR, 'deployments.json')));
const STATE_PATH = path.resolve(opt('state', path.join(DIR, 'state.json')));
const LOG_PATH = path.resolve(opt('log', path.join(DIR, 'trades.jsonl')));
const LOCK_PATH = path.join(DIR, 'sniper.lock');
const BUY_BPS = BigInt(opt('buy-bps', '10'));          // 0.1% of native balance
const SLIPPAGE_BPS = BigInt(opt('slippage-bps', '500')); // 5% minOut
const SELL_BPS = BigInt(opt('sell-bps', '9900'));      // sell 99% of LIM bought
const DELAY_MS = parseInt(opt('delay-ms', '1000'), 10);
const MAX_FAILS = parseInt(opt('max-fails', '10'), 10);
const QUOTA_NUM = 25n, QUOTA_DEN = 100n; // hard cap: 25% of start balance, net
// Exact original caps (wei) for the 8 chains live before the brief uncapping
// on 2026-12-16; used only to restore stripped cap/startBalance, never to
// reset spent. startBalance = cap * 4.
const LEGACY_CAPS = {
  'base-sepolia': '2431033718615161',
  'eth-sepolia': '21579262354078813',
  'xlayer-testnet': '48937143716857187',
  'celo-sepolia': '96483904999999995',
  'litvm': '85357908846350000',
  'xdc-apothem': '243211174531250009068',
  'cronos-testnet': '11165864776562498761',
  'dogeos-testnet': '9987521447446040312',
};

const sleep = ms => new Promise(s => setTimeout(s, ms));
const fmt = wei => (Number(wei) / 1e18).toFixed(18); // plain decimal, native token
const isAddr = a => typeof a === 'string' && /^0x[0-9a-fA-F]{40}$/.test(a);
const pad = h => h.replace(/^0x/, '').toLowerCase().padStart(64, '0');
const word = n => pad(BigInt(n).toString(16));
const addrWord = a => pad(a);
const pathWords = p => word(p.length) + p.map(addrWord).join('');

function log(o) {
  const line = JSON.stringify({ts: new Date().toISOString(), dryRun: DRY || undefined, ...o});
  try { fs.appendFileSync(LOG_PATH, line + '\n'); } catch {}
  console.log(line);
}

async function rpc(url, method, params) {
  const r = await fetch(url, {
    method: 'POST',
    headers: {'Content-Type': 'application/json', 'User-Agent': 'Mozilla/5.0'},
    body: JSON.stringify({jsonrpc: '2.0', id: 1, method, params}),
    signal: AbortSignal.timeout(20000),
  });
  const j = await r.json();
  if (j.error) throw new Error(method + ' ' + JSON.stringify(j.error).slice(0, 200));
  return j.result;
}
const ethCall = (url, to, data, value = 0n) =>
  rpc(url, 'eth_call', [{from: WALLET, to, value: '0x' + value.toString(16), data}, 'latest']);
const balanceOf = async (url, token) => BigInt(await ethCall(url, token, '0x70a08231' + addrWord(WALLET)));

// getAmountsOut(uint256,address[]) -> last amount; throws on revert/bad data.
async function quote(url, router, amountIn, pathAddrs) {
  const data = '0xd06ca61f' + word(amountIn) + word(64) + pathWords(pathAddrs);
  const out = await ethCall(url, router, data);
  const hex = (out || '0x').replace(/^0x/, '');
  if (hex.length < 192) throw new Error('getAmountsOut: short return (no pool/router?)');
  const len = Number(BigInt('0x' + hex.slice(64, 128)));
  if (len < 2 || hex.length < 128 + len * 64) throw new Error('getAmountsOut: bad array');
  return BigInt('0x' + hex.slice(128 + (len - 1) * 64, 128 + len * 64));
}
const minOutOf = q => q * (10000n - SLIPPAGE_BPS) / 10000n;

// ---- state (restart-safe quota) ----
function loadState() {
  try { const s = JSON.parse(fs.readFileSync(STATE_PATH, 'utf8')); if (s && s.chains) return s; } catch {}
  return {version: 1, chains: {}};
}
function saveState(state) { // atomic: tmp + rename, a crash never truncates state
  const tmp = STATE_PATH + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(state, null, 2));
  fs.renameSync(tmp, STATE_PATH);
}

// ---- lock (live runs only; dry-run is read-only) ----
let lockHeld = false;
function acquireLock() {
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      const fd = fs.openSync(LOCK_PATH, 'wx');
      fs.writeFileSync(fd, String(process.pid)); fs.closeSync(fd);
      lockHeld = true; return true;
    } catch {
      let pid = NaN;
      try { pid = parseInt(fs.readFileSync(LOCK_PATH, 'utf8'), 10); } catch {}
      let alive = false;
      if (pid > 0) { try { process.kill(pid, 0); alive = true; } catch {} }
      if (alive) { console.log(`lock held by pid ${pid}, another sniper is running`); return false; }
      try { fs.unlinkSync(LOCK_PATH); } catch {} // stale lock from a dead process
    }
  }
  return false;
}
function releaseLock() { if (lockHeld) { try { fs.unlinkSync(LOCK_PATH); } catch {} lockHeld = false; } }
let stopping = false;
for (const sig of ['SIGINT', 'SIGTERM']) process.on(sig, () => { stopping = true; log({event: 'signal', sig, note: 'finishing current leg then exiting'}); });

// ---- deployments ----
function loadDeployments() {
  if (!fs.existsSync(DEPLOYMENTS_PATH)) {
    console.error(`no deployments file at ${DEPLOYMENTS_PATH} — deployments pending, nothing to do`);
    process.exit(2);
  }
  const raw = JSON.parse(fs.readFileSync(DEPLOYMENTS_PATH, 'utf8'));
  let entries;
  if (Array.isArray(raw)) entries = raw.map(d => [d.key || d.chain || d.name || KEY_BY_ID[d.chainId ?? d.id], d]);
  else if (raw.chains) entries = Array.isArray(raw.chains)
    ? raw.chains.map(d => [d.key || d.chain || d.name || KEY_BY_ID[d.chainId ?? d.id], d])
    : Object.entries(raw.chains);
  else entries = Object.entries(raw);
  const out = [];
  for (const [key, d] of entries) {
    const chainId = Number(d.chainId ?? d.id);
    const dep = {
      key: key || KEY_BY_ID[chainId] || ('chain-' + chainId),
      rpc: d.rpc, chainId,
      lim: d.lim || d.token, wrapped: d.wrapped || d.weth || d.wrappedNative,
      router: d.router, pair: d.pair || null,
    };
    // Hard testnet allowlist + mainnet refusal, before any RPC use.
    if (MAINNET.has(chainId) || !ALLOW.has(chainId)) {
      log({chain: dep.key, chainId, refused: MAINNET.has(chainId) ? 'MAINNET chain refused' : 'chainId not in 22-testnet allowlist'});
      continue;
    }
    if (TESTNETS[dep.key] !== undefined && TESTNETS[dep.key] !== chainId) {
      log({chain: dep.key, chainId, refused: `key/chainId mismatch (expected ${TESTNETS[dep.key]})`});
      continue;
    }
    if (!/^https?:\/\//.test(dep.rpc || '') || !isAddr(dep.lim) || !isAddr(dep.wrapped) || !isAddr(dep.router)
        || (dep.pair && !isAddr(dep.pair))) {
      log({chain: dep.key, chainId, refused: 'invalid rpc/address in deployments entry'});
      continue;
    }
    if (dep.lim.toLowerCase() === dep.wrapped.toLowerCase()) {
      log({chain: dep.key, chainId, refused: 'lim == wrapped'});
      continue;
    }
    out.push(dep);
  }
  return out;
}

// ---- Privy sends ----
// Machine identity must be restored before EVERY Privy CLI call (VM-replacement fix).
function privyCli(payload) {
  execFileSync('bash', [RESTORE_IDENTITY], {stdio: 'ignore'});
  return execFileSync(PRIVY_CLI, ['rpc', '--json', JSON.stringify(payload)],
    {encoding: 'utf8', timeout: 120000});
}
// Generic sign + broadcast (proven on LitVM 4441 where eth_sendTransaction is
// unsupported; also the DogeOS fallback). Sequential loop + waited receipts
// mean a fresh pending-nonce fetch is always correct here.
async function signBroadcast(dep, to, value, data, gasLimitHint) {
  const nonce = parseInt(await rpc(dep.rpc, 'eth_getTransactionCount', [WALLET, 'pending']), 16);
  let gasPrice = 0n;
  try { gasPrice = BigInt(await rpc(dep.rpc, 'eth_gasPrice', [])); } catch {}
  let maxFee = gasPrice * 2n;
  if (dep.chainId === 4441 && maxFee < 0x989680n) maxFee = 0x989680n; // proven LitVM floor
  if (maxFee === 0n) maxFee = 0x989680n;
  const out = privyCli({method: 'eth_signTransaction', params: {transaction: {
    from: WALLET, to, value: '0x' + value.toString(16), data,
    chain_id: dep.chainId, nonce,
    gas_limit: Number(gasLimitHint && gasLimitHint > 0n ? gasLimitHint * 13n / 10n : 300000n),
    max_fee_per_gas: '0x' + maxFee.toString(16),
    max_priority_fee_per_gas: '0x0',
  }}});
  let signed;
  try { signed = JSON.parse(out).data.signed_transaction; } catch {}
  if (!signed) throw new Error('no signed_transaction in privy output: ' + out.slice(0, 200));
  return rpc(dep.rpc, 'eth_sendRawTransaction', [signed]);
}
async function privySend(dep, to, value, data, gasLimitHint) {
  if (MAINNET.has(dep.chainId) || !ALLOW.has(dep.chainId)) throw new Error('REFUSED chain ' + dep.chainId);
  if (dep.chainId === 4441) return signBroadcast(dep, to, value, data, gasLimitHint); // LitVM route
  const nonceBefore = dep.chainId === 6281971
    ? parseInt(await rpc(dep.rpc, 'eth_getTransactionCount', [WALLET, 'pending']), 16) : null;
  try {
    const out = privyCli({method: 'eth_sendTransaction', caip2: 'eip155:' + dep.chainId,
      params: {transaction: {from: WALLET, to, value: '0x' + value.toString(16), data}}});
    const m = out.match(/0x[0-9a-fA-F]{64}/);
    if (!m) throw new Error('no hash in privy output: ' + out.slice(0, 300));
    return m[0];
  } catch (e) {
    if (dep.chainId !== 6281971) throw e;
    // DogeOS: fall back to sign+broadcast ONLY if the failed attempt clearly
    // did not submit (pending nonce unchanged) — never risk a double send.
    await sleep(3000);
    const nonceAfter = parseInt(await rpc(dep.rpc, 'eth_getTransactionCount', [WALLET, 'pending']), 16);
    if (nonceAfter !== nonceBefore) throw new Error('dogeos eth_sendTransaction ambiguous (nonce moved), not falling back: ' + String(e.message || e).slice(0, 200));
    log({chain: dep.key, event: 'dogeos fallback to sign+broadcast', err: String(e.message || e).slice(0, 200)});
    return signBroadcast(dep, to, value, data, gasLimitHint);
  }
}
async function waitReceipt(url, hash) {
  for (let i = 0; i < 90; i++) {
    const r = await rpc(url, 'eth_getTransactionReceipt', [hash]).catch(() => null);
    if (r) return r;
    await sleep(1000);
  }
  return null;
}
const gasCost = r => r ? BigInt(r.gasUsed) * BigInt(r.effectiveGasPrice || '0x0') : 0n;

// Estimate a leg's gas cost with a 1.5x buffer (price moves / L2 data fees).
async function estimateCost(dep, to, value, data) {
  const gas = BigInt(await rpc(dep.rpc, 'eth_estimateGas',
    [{from: WALLET, to, value: '0x' + value.toString(16), data}]));
  const gp = BigInt(await rpc(dep.rpc, 'eth_gasPrice', []));
  return {gas, cost: gas * gp * 15n / 10n};
}

// ---- per-chain runtime ----
async function initChain(dep, state) {
  const rt = {dep, key: dep.key, fails: 0, nextAt: 0, stopped: false, stopReason: null};
  const onchainId = parseInt(await rpc(dep.rpc, 'eth_chainId', []), 16);
  if (onchainId !== dep.chainId) throw new Error(`chainId mismatch: rpc says ${onchainId}, deployment says ${dep.chainId}`);
  // Contract code must exist (guards dummy/pending deployments; eth_call to a
  // codeless address silently "succeeds", so this check is load-bearing).
  for (const [label, addr] of [['lim', dep.lim], ['wrapped', dep.wrapped], ['router', dep.router], ...(dep.pair ? [['pair', dep.pair]] : [])]) {
    const code = await rpc(dep.rpc, 'eth_getCode', [addr, 'latest']);
    if (!code || code === '0x') { rt.stopped = true; rt.stopReason = `no contract code at ${label} ${addr} (deployment pending/dummy?)`; return rt; }
  }
  // Cross-checks when the calls answer; a definitive mismatch stops the chain.
  try {
    const w = await ethCall(dep.rpc, dep.router, '0xad5c464e'); // WETH()
    if (w && w.length >= 42 && ('0x' + w.slice(-40)).toLowerCase() !== dep.wrapped.toLowerCase()) {
      rt.stopped = true; rt.stopReason = 'router WETH() != deployments wrapped'; return rt;
    }
  } catch { log({chain: dep.key, warn: 'router WETH() call reverted, continuing'}); }
  if (dep.pair) {
    try {
      const t0 = '0x' + (await ethCall(dep.rpc, dep.pair, '0x0dfe1681')).slice(-40); // token0()
      const t1 = '0x' + (await ethCall(dep.rpc, dep.pair, '0xd21220a7')).slice(-40); // token1()
      const pairSet = new Set([t0.toLowerCase(), t1.toLowerCase()]);
      if (!pairSet.has(dep.lim.toLowerCase()) || !pairSet.has(dep.wrapped.toLowerCase())) {
        rt.stopped = true; rt.stopReason = 'pair token0/token1 != lim/wrapped'; return rt;
      }
    } catch { log({chain: dep.key, warn: 'pair token0/token1 call reverted, continuing'}); }
  }
  const balance = BigInt(await rpc(dep.rpc, 'eth_getBalance', [WALLET, 'latest']));
  let st = state.chains[dep.key];
  if (st && st.chainId !== dep.chainId) {
    rt.stopped = true; rt.stopReason = `state chainId ${st.chainId} != deployment ${dep.chainId}, refusing`; return rt;
  }
  if (!st) {
    // First start: anchor the 25% cap on the current native balance.
    st = {chainId: dep.chainId, startBalance: balance.toString(),
      cap: (balance * QUOTA_NUM / QUOTA_DEN).toString(), spent: '0',
      nextSide: 'buy', limPending: '0', trades: 0,
      startedAt: new Date().toISOString()};
    if (!DRY) { state.chains[dep.key] = st; saveState(state); }
  }
  if (!st.cap || !st.startBalance) {
    // Restore exact original cap if stripped (brief uncapping 2026-12-16);
    // spent is untouched and keeps counting. Unknown chains anchor now.
    if (LEGACY_CAPS[dep.key]) {
      st.cap = LEGACY_CAPS[dep.key];
      st.startBalance = (BigInt(st.cap) * 4n).toString();
    } else {
      st.startBalance = balance.toString();
      st.cap = (balance * QUOTA_NUM / QUOTA_DEN).toString();
    }
    if (!DRY) { state.chains[dep.key] = st; saveState(state); }
  }
  st.spent ??= '0'; st.nextSide ??= 'buy'; st.limPending ??= '0'; st.trades ??= 0;
  rt.st = st;
  log({chain: dep.key, chainId: dep.chainId, event: 'init', balance: fmt(balance),
    startBalance: fmt(BigInt(st.startBalance)), cap: fmt(BigInt(st.cap)),
    spent: fmt(BigInt(st.spent)), remaining: fmt(BigInt(st.cap) - BigInt(st.spent)),
    nextSide: st.nextSide, limPending: st.limPending});
  if (balance === 0n || BigInt(st.cap) === 0n) { rt.stopped = true; rt.stopReason = 'zero native balance / zero quota cap (fund from faucet, then restart)'; }
  return rt;
}

function persist(rt, state) { if (!DRY) { rt.st.updatedAt = new Date().toISOString(); state.chains[rt.key] = rt.st; saveState(state); } }
function stopChain(rt, reason) { rt.stopped = true; rt.stopReason = reason; log({chain: rt.key, event: 'stop', reason}); }

async function doBuy(rt, state) {
  const {dep, st} = rt;
  const spent = BigInt(st.spent);
  const cap = BigInt(st.cap), remaining = cap - spent;
  const balance = BigInt(await rpc(dep.rpc, 'eth_getBalance', [WALLET, 'latest']));
  if (balance <= 0n) { stopChain(rt, 'zero native balance'); return; }
  if (remaining <= 0n) { stopChain(rt, 'quota cap reached'); return; }
  // Tiny buy: 0.1% of balance, and never more than 5% of remaining quota.
  let buyAmt = balance * BUY_BPS / 10000n;
  const quotaSlice = remaining / 20n;
  if (buyAmt > quotaSlice) buyAmt = quotaSlice;
  if (buyAmt <= 0n) { stopChain(rt, 'quota cap reached'); return; }
  let plan = null;
  for (let attempt = 0; attempt < 2; attempt++) {
    const q = await quote(dep.rpc, dep.router, buyAmt, [dep.wrapped, dep.lim]);
    if (q <= 0n) throw new Error('buy quote is 0 (pool has no liquidity?)');
    const minOut = minOutOf(q);
    const deadline = BigInt(Math.floor(Date.now() / 1000) + 600);
    // swapExactETHForTokens(uint256,address[],address,uint256)
    const data = '0x7ff36ab5' + word(minOut) + word(128) + addrWord(WALLET) + word(deadline)
      + pathWords([dep.wrapped, dep.lim]);
    await ethCall(dep.rpc, dep.router, data, buyAmt); // simulate; revert = no send
    const est = await estimateCost(dep, dep.router, buyAmt, data);
    if (spent + buyAmt + est.cost <= cap && buyAmt + est.cost < balance) { plan = {buyAmt, minOut, data, est}; break; }
    const shrunk = remaining - est.cost; // shrink buy to fit hard cap, re-quote once
    if (shrunk <= 0n) { stopChain(rt, 'quota cap: remaining quota cannot cover gas'); return; }
    buyAmt = shrunk < balance ? shrunk : balance - est.cost - 1n;
    if (buyAmt <= 0n) { stopChain(rt, 'insufficient native balance for buy + gas'); return; }
  }
  if (!plan) { stopChain(rt, 'quota cap reached'); return; }
  if (DRY) {
    log({chain: rt.key, side: 'buy', planned: true, amountIn: fmt(plan.buyAmt),
      minOutLim: plan.minOut.toString(), estGasCost: fmt(plan.est.cost),
      spent: fmt(spent), cap: fmt(cap)});
    st.nextSide = 'sell'; // in-memory only, so --once dry-run shows one leg; loop dry-run alternates
    return;
  }
  const limBefore = await balanceOf(dep.rpc, dep.lim);
  const hash = await privySend(dep, dep.router, plan.buyAmt, plan.data, plan.est.gas);
  const r = await waitReceipt(dep.rpc, hash);
  if (!r) throw new Error('buy receipt timeout ' + hash + ' (may still land; limPending not credited)');
  const cost = gasCost(r);
  st.spent = (spent + cost + (r.status === '0x1' ? plan.buyAmt : 0n)).toString();
  if (r.status !== '0x1') {
    persist(rt, state);
    log({chain: rt.key, side: 'buy', hash, status: r.status, gasCost: fmt(cost), netDelta: fmt(cost), spent: fmt(BigInt(st.spent)), cap: fmt(cap)});
    throw new Error('buy reverted ' + hash);
  }
  const got = (await balanceOf(dep.rpc, dep.lim)) - limBefore;
  st.limPending = (BigInt(st.limPending) + (got > 0n ? got : 0n)).toString();
  st.nextSide = 'sell'; st.trades++;
  persist(rt, state);
  log({chain: rt.key, side: 'buy', hash, status: r.status, amountIn: fmt(plan.buyAmt),
    limReceived: got.toString(), minOutLim: plan.minOut.toString(), gasCost: fmt(cost),
    netDelta: fmt(plan.buyAmt + cost), spent: fmt(BigInt(st.spent)), cap: fmt(cap),
    remaining: fmt(cap - BigInt(st.spent))});
  if (BigInt(st.spent) > cap) stopChain(rt, 'quota cap exceeded by actual gas, stopping');
}

async function doSell(rt, state) {
  const {dep, st} = rt;
  const cap = BigInt(st.cap);
  const spent = BigInt(st.spent);
  const pending = BigInt(st.limPending);
  if (pending <= 0n) { st.nextSide = 'buy'; persist(rt, state); log({chain: rt.key, event: 'sell skipped, no sniper-bought LIM pending'}); return; }
  const limBal = await balanceOf(dep.rpc, dep.lim);
  let sellAmt = pending * SELL_BPS / 10000n; // most of what the sniper bought
  if (sellAmt > limBal) sellAmt = limBal;    // never sell more than held
  if (sellAmt <= 0n) { st.nextSide = 'buy'; persist(rt, state); return; }
  const q = await quote(dep.rpc, dep.router, sellAmt, [dep.lim, dep.wrapped]);
  if (q <= 0n) throw new Error('sell quote is 0 (pool has no liquidity?)');
  const minOut = minOutOf(q);
  const deadline = BigInt(Math.floor(Date.now() / 1000) + 600);
  // swapExactTokensForETH(uint256,uint256,address[],address,uint256)
  const data = '0x18cbafe5' + word(sellAmt) + word(minOut) + word(160) + addrWord(WALLET)
    + word(deadline) + pathWords([dep.lim, dep.wrapped]);
  const allowance = BigInt(await ethCall(dep.rpc, dep.lim, '0xdd62ed3e' + addrWord(WALLET) + addrWord(dep.router)));
  const needApprove = allowance < sellAmt;
  const approveData = '0x095ea7b3' + addrWord(dep.router) + word(sellAmt); // exact amount, router only
  let estTotal = 0n, approveEst = null, sellEst = null;
  if (needApprove) {
    await ethCall(dep.rpc, dep.lim, approveData); // simulate approve
    approveEst = await estimateCost(dep, dep.lim, 0n, approveData);
    estTotal += approveEst.cost;
    // Sell simulation needs the allowance, so it can only run after a real
    // approve (or when allowance already covers it). Estimate sell gas with a
    // nominal figure until then; the binding simulation runs pre-send below.
    sellEst = {gas: 200000n, cost: approveEst.cost}; // same order as approve; refined later
    estTotal += sellEst.cost;
  } else {
    await ethCall(dep.rpc, dep.router, data); // simulate sell
    sellEst = await estimateCost(dep, dep.router, 0n, data);
    estTotal += sellEst.cost;
  }
  // Quota: a sell reduces net spent, so it is allowed even at/over cap
  // (it is the way back under). Only require balance can cover gas.
  const nativeBal = BigInt(await rpc(dep.rpc, 'eth_getBalance', [WALLET, 'latest']));
  if (nativeBal <= estTotal) { stopChain(rt, 'insufficient native balance for sell gas'); return; }
  if (DRY) {
    log({chain: rt.key, side: 'sell', planned: true, limIn: sellAmt.toString(),
      minOut: fmt(minOut), needApprove, estGasCost: fmt(estTotal),
      spent: fmt(spent), cap: fmt(cap)});
    st.nextSide = 'buy'; st.limPending = (pending - sellAmt).toString(); // in-memory only
    return;
  }
  if (needApprove) {
    const ah = await privySend(dep, dep.lim, 0n, approveData, approveEst.gas);
    const ar = await waitReceipt(dep.rpc, ah);
    if (!ar) throw new Error('approve receipt timeout ' + ah);
    const acost = gasCost(ar);
    st.spent = (BigInt(st.spent) + acost).toString(); persist(rt, state);
    log({chain: rt.key, side: 'approve', hash: ah, status: ar.status, amount: sellAmt.toString(),
      gasCost: fmt(acost), netDelta: fmt(acost), spent: fmt(BigInt(st.spent)), cap: fmt(cap)});
    if (ar.status !== '0x1') throw new Error('approve reverted ' + ah);
    await ethCall(dep.rpc, dep.router, data); // binding sell simulation, allowance now live
    sellEst = await estimateCost(dep, dep.router, 0n, data).catch(() => sellEst);
  }
  const balBefore = BigInt(await rpc(dep.rpc, 'eth_getBalance', [WALLET, 'latest']));
  const hash = await privySend(dep, dep.router, 0n, data, sellEst.gas);
  const r = await waitReceipt(dep.rpc, hash);
  if (!r) throw new Error('sell receipt timeout ' + hash + ' (may still land; limPending unchanged)');
  const cost = gasCost(r);
  if (r.status !== '0x1') {
    st.spent = (BigInt(st.spent) + cost).toString(); persist(rt, state);
    log({chain: rt.key, side: 'sell', hash, status: r.status, gasCost: fmt(cost), netDelta: fmt(cost), spent: fmt(BigInt(st.spent)), cap: fmt(cap)});
    throw new Error('sell reverted ' + hash);
  }
  const balAfter = BigInt(await rpc(dep.rpc, 'eth_getBalance', [WALLET, 'latest']));
  const proceeds = balAfter - balBefore + cost; // balance delta, gas added back
  st.spent = (BigInt(st.spent) + cost - (proceeds > 0n ? proceeds : 0n)).toString();
  st.limPending = (pending - sellAmt).toString();
  st.nextSide = 'buy'; st.trades++;
  persist(rt, state);
  log({chain: rt.key, side: 'sell', hash, status: r.status, limIn: sellAmt.toString(),
    proceeds: fmt(proceeds > 0n ? proceeds : 0n), minOut: fmt(minOut), gasCost: fmt(cost),
    netDelta: fmt(cost - (proceeds > 0n ? proceeds : 0n)), spent: fmt(BigInt(st.spent)), cap: fmt(cap),
    remaining: fmt(cap - BigInt(st.spent))});
}

async function doLeg(rt, state) {
  if (rt.st.nextSide === 'sell') await doSell(rt, state);
  else await doBuy(rt, state);
}

// ---- main ----
const deployments = loadDeployments();
const selected = deployments.filter(d => !ONLY || ONLY.includes(d.key) || ONLY.includes(String(d.chainId)));
if (ONLY) for (const o of ONLY) if (!selected.some(d => d.key === o || String(d.chainId) === o))
  log({warn: `--chains ${o}: no matching deployment (not deployed yet, or refused above)`});
if (!selected.length) { console.error('no chains selected/deployed — nothing to do'); process.exit(2); }
if (!DRY && !acquireLock()) process.exit(0);

try {
  const state = loadState();
  const runtimes = [];
  for (const dep of selected) {
    try {
      const rt = await initChain(dep, state);
      if (rt.stopped) log({chain: dep.key, event: 'skip', reason: rt.stopReason});
      runtimes.push(rt);
    } catch (e) {
      log({chain: dep.key, event: 'init failed', err: String(e.message || e).slice(0, 250)});
      runtimes.push({dep, key: dep.key, stopped: true, stopReason: 'init failed', fails: 0, nextAt: 0});
    }
  }
  log({event: 'start', mode: DRY ? 'dry-run' : 'live', once: ONCE,
    chains: runtimes.filter(r => !r.stopped).map(r => r.key),
    stopped: runtimes.filter(r => r.stopped).map(r => r.key + ': ' + r.stopReason)});
  // Non-stop round-robin: one leg per active chain per round. Zero-balance or
  // repeatedly failing chains stop; the rest keep going.
  while (!stopping) {
    const active = runtimes.filter(r => !r.stopped);
    if (!active.length) break;
    let didLeg = false;
    for (const rt of active) {
      if (stopping || rt.stopped) continue;
      if (Date.now() < rt.nextAt) continue;
      didLeg = true;
      try {
        await doLeg(rt, state);
        rt.fails = 0;
      } catch (e) {
        rt.fails++;
        const backoff = Math.min(60000, 1000 * 2 ** rt.fails);
        rt.nextAt = Date.now() + backoff;
        log({chain: rt.key, event: 'error', fails: rt.fails, backoffMs: backoff,
          err: String(e.message || e).slice(0, 300)});
        if (rt.fails >= MAX_FAILS) stopChain(rt, MAX_FAILS + ' consecutive failures');
      }
      if (DELAY_MS > 0 && !ONCE) await sleep(DELAY_MS);
    }
    if (ONCE) break;
    if (!didLeg) { // all active chains backing off: sleep until the earliest retry
      const wait = Math.max(250, Math.min(...runtimes.filter(r => !r.stopped).map(r => r.nextAt)) - Date.now());
      await sleep(Math.min(wait, 60000));
    }
  }
  const summary = runtimes.map(r => ({chain: r.key, stopped: r.stopped, reason: r.stopReason || undefined,
    spent: r.st ? fmt(BigInt(r.st.spent)) : undefined,
    cap: r.st && r.st.cap ? fmt(BigInt(r.st.cap)) : undefined,
    trades: r.st ? r.st.trades : undefined}));
  log({event: 'done', summary});
} finally {
  releaseLock();
}
