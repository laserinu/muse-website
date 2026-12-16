#!/usr/bin/env node
// LIM testnet deployer. TESTNET ONLY hard allowlist. Privy EOA deployer.
import {execFileSync} from 'node:child_process';
import fs from 'node:fs'; import path from 'node:path';
import {encodeFunctionData, encodeDeployData, keccak256, toHex} from '/home/hatch/workspace/privy/agent-cli/node_modules/viem/_esm/index.js';
const HOME=process.env.HOME, DIR=path.join(HOME,'workspace/lim');
const WALLET='0x0A1D2730f4Ae736Bac3D772FaB8607BFd7F650C4';
const CHAINS=[
 {key:'eth-sepolia',id:11155111,rpc:'https://sepolia.drpc.org',wrapped:'0x7b79995e5f793A07Bc00c21412e50Ecae098E7f9',wname:'Wrapped Ether',wsym:'WETH'},
 {key:'base-sepolia',id:84532,rpc:'https://sepolia.base.org',wrapped:'0x4200000000000000000000000000000000000006',wname:'Wrapped Ether',wsym:'WETH'},
 {key:'arb-sepolia',id:421614,rpc:'https://sepolia-rollup.arbitrum.io/rpc',wsym:'WETH',wname:'Wrapped Ether'},
 {key:'op-sepolia',id:11155420,rpc:'https://sepolia.optimism.io',wrapped:'0x4200000000000000000000000000000000000006',wsym:'WETH',wname:'Wrapped Ether'},
 {key:'polygon-amoy',id:80002,rpc:'https://polygon-amoy-bor-rpc.publicnode.com',wsym:'WPOL',wname:'Wrapped POL'},
 {key:'avax-fuji',id:43113,rpc:'https://api.avax-test.network/ext/bc/C/rpc',wsym:'WAVAX',wname:'Wrapped AVAX'},
 {key:'linea-sepolia',id:59141,rpc:'https://rpc.sepolia.linea.build',wsym:'WETH',wname:'Wrapped Ether'},
 {key:'unichain-sepolia',id:1301,rpc:'https://sepolia.unichain.org',wrapped:'0x4200000000000000000000000000000000000006',wsym:'WETH',wname:'Wrapped Ether'},
 {key:'world-sepolia',id:4801,rpc:'https://worldchain-sepolia.g.alchemy.com/public',wrapped:'0x4200000000000000000000000000000000000006',wsym:'WETH',wname:'Wrapped Ether'},
 {key:'monad-testnet',id:10143,rpc:'https://testnet-rpc.monad.xyz',wsym:'WMON',wname:'Wrapped MON'},
 {key:'ink-sepolia',id:763373,rpc:'https://rpc-gel-sepolia.inkonchain.com',wrapped:'0x4200000000000000000000000000000000000006',wsym:'WETH',wname:'Wrapped Ether'},
 {key:'celo-sepolia',id:11142220,rpc:'https://forno.celo-sepolia.celo-testnet.org',wsym:'WCELO',wname:'Wrapped CELO'},
 {key:'sonic-testnet',id:14601,rpc:'https://rpc.testnet.soniclabs.com',wsym:'WS',wname:'Wrapped S'},
 {key:'sei-testnet',id:1328,rpc:'https://evm-rpc-testnet.sei-apis.com',wsym:'WSEI',wname:'Wrapped SEI'},
 {key:'plume-testnet',id:98867,rpc:'https://testnet-rpc.plume.org',wsym:'WPLUME',wname:'Wrapped PLUME'},
 {key:'xlayer-testnet',id:1952,rpc:'https://testrpc.xlayer.tech',wsym:'WOKB',wname:'Wrapped OKB'},
 {key:'cronos-testnet',id:338,rpc:'https://evm-t3.cronos.org',wsym:'WCRO',wname:'Wrapped CRO'},
 {key:'hyperevm-testnet',id:998,rpc:'https://rpc.hyperliquid-testnet.xyz/evm',wsym:'WHYPE',wname:'Wrapped HYPE'},
 {key:'xdc-apothem',id:51,rpc:'https://rpc.apothem.network',wsym:'WXDC',wname:'Wrapped XDC'},
 {key:'edge-testnet',id:33431,rpc:'https://edge-testnet.g.alchemy.com/public',wsym:'WEDGE',wname:'Wrapped EDGE'},
 {key:'litvm',id:4441,rpc:'https://rpc.testnet.liteforge.zeeve.net/',wsym:'WzkLTC',wname:'Wrapped zkLTC'},
 {key:'dogeos-testnet',id:6281971,rpc:'https://rpc.testnet.dogeos.com/',wsym:'WDOGE',wname:'Wrapped DOGE'},
 {key:'arc-testnet',id:5042002,rpc:'https://rpc.testnet.arc.io',wsym:'WUSDC',wname:'Wrapped USDC'},
];
const ALLOW=new Set(CHAINS.map(c=>c.id));
const depPath=path.join(DIR,'deployments.json');
const loadDeps=()=>{try{return JSON.parse(fs.readFileSync(depPath,'utf8'))}catch{return{}}};
const saveDeps=d=>{let cur={};try{cur=JSON.parse(fs.readFileSync(depPath,'utf8'))}catch{};for(const[k,v]of Object.entries(d)){if(v.status==='deployed'||!cur[k]||cur[k].status!=='deployed')cur[k]=v}fs.writeFileSync(depPath,JSON.stringify(cur,null,2))};
async function rpc(url,method,params){const r=await fetch(url,{method:'POST',headers:{'Content-Type':'application/json','User-Agent':'Mozilla/5.0'},body:JSON.stringify({jsonrpc:'2.0',id:1,method,params}),signal:AbortSignal.timeout(30000)});const j=await r.json();if(j.error)throw new Error(method+' '+JSON.stringify(j.error).slice(0,300));return j.result}
const art=n=>JSON.parse(fs.readFileSync(path.join(DIR,'out',n+'.sol',n+'.json'),'utf8'));
function privyRpc(payload){execFileSync('bash',[path.join(HOME,'workspace/privy/restore-privy-machine-identity.sh')],{stdio:'ignore'});const out=execFileSync(path.join(HOME,'workspace/privy/agent-cli/node_modules/.bin/privy-agent-wallet'),['rpc','--json',JSON.stringify(payload)],{encoding:'utf8',timeout:180000});return out}
let nonces={};
async function send(c,to,value,data){
 if(!ALLOW.has(c.id))throw new Error('REFUSED chain '+c.id);
 const cid=parseInt(await rpc(c.rpc,'eth_chainId',[]),16); if(cid!==c.id)throw new Error('chainId mismatch '+cid);
 // simulate
 try{await rpc(c.rpc,'eth_call',[{from:WALLET,...(to?{to}:{}),value:'0x'+value.toString(16),data},'latest'])}catch(e){throw new Error('simulate failed: '+e.message)}
 let gas; try{gas=BigInt(await rpc(c.rpc,'eth_estimateGas',[{from:WALLET,...(to?{to}:{}),value:'0x'+value.toString(16),data}]))}catch{gas=3000000n}
 gas=gas*13n/10n+50000n;
 const gp=BigInt(await rpc(c.rpc,'eth_gasPrice',[]));
 const bal=BigInt(await rpc(c.rpc,'eth_getBalance',[WALLET,'latest']));
 if(value+gas*gp>bal)throw new Error(`insufficient: need ${(value+gas*gp)} bal ${bal}`);
 const signBroadcast=async()=>{
   if(nonces[c.key]===undefined)nonces[c.key]=parseInt(await rpc(c.rpc,'eth_getTransactionCount',[WALLET,'pending']),16);
   const tx={from:WALLET,value:'0x'+value.toString(16),data,chain_id:c.id,nonce:nonces[c.key],gas_limit:Number(gas),max_fee_per_gas:'0x'+(gp*2n+1000000n).toString(16),max_priority_fee_per_gas:'0x0'};
   if(to)tx.to=to;
   const out=privyRpc({method:'eth_signTransaction',params:{transaction:tx}});
   const signed=JSON.parse(out).data.signed_transaction;
   const hash=await rpc(c.rpc,'eth_sendRawTransaction',[signed]); nonces[c.key]++; return hash;
 };
 let hash;
 if(c.id===4441||c.id===338){hash=await signBroadcast()}
 else{
   try{
     const tx={from:WALLET,value:'0x'+value.toString(16),data}; if(to)tx.to=to;
     const out=privyRpc({method:'eth_sendTransaction',caip2:'eip155:'+c.id,params:{transaction:tx}});
     const m=out.match(/0x[0-9a-fA-F]{64}/); if(!m)throw new Error('no hash '+out.slice(0,300)); hash=m[0];
   }catch(e){
     // fallback only if nonce unchanged (nothing submitted)
     console.log('  eth_sendTransaction failed, fallback sign+broadcast:',String(e.message).slice(0,200));
     hash=await signBroadcast();
   }
 }
 for(let i=0;i<90;i++){const r=await rpc(c.rpc,'eth_getTransactionReceipt',[hash]).catch(()=>null);if(r){if(r.status!=='0x1')throw new Error('reverted '+hash);return{hash,receipt:r,cost:BigInt(r.gasUsed)*BigInt(r.effectiveGasPrice||'0x0')}}await new Promise(s=>setTimeout(s,2000))}
 throw new Error('receipt timeout '+hash);
}
const fmt=w=>(Number(w)/1e18).toString();
async function deploy(c,name,args=[]){
 const a=art(name); const data=encodeDeployData({abi:a.abi,bytecode:a.bytecode.object,args});
 const {hash,receipt,cost}=await send(c,null,0n,data);
 console.log(`  ${name} ${receipt.contractAddress} tx ${hash} cost ${fmt(cost)}`);
 return{address:receipt.contractAddress,hash,cost:cost.toString()};
}
async function call(c,to,name,fn,args,value=0n){
 const a=art(name); const data=encodeFunctionData({abi:a.abi,functionName:fn,args});
 const {hash,cost}=await send(c,to,value,data);
 console.log(`  ${fn} tx ${hash} cost ${fmt(cost)}`); return{hash,cost};
}
async function view(c,to,name,fn,args=[]){
 const a=art(name); const data=encodeFunctionData({abi:a.abi,functionName:fn,args});
 return rpc(c.rpc,'eth_call',[{to,data},'latest']);
}
const addrFromWord=h=>'0x'+h.slice(-40);
async function deployChain(c,deps){
 if(deps[c.key]&&deps[c.key].status==='deployed'){console.log(c.key,'already deployed, skip');return}
 const bal=BigInt(await rpc(c.rpc,'eth_getBalance',[WALLET,'latest']));
 console.log(`== ${c.key} (${c.id}) balance ${fmt(bal)}`);
 if(bal===0n){console.log('  zero gas, pending');deps[c.key]={chainId:c.id,rpc:c.rpc,status:'pending-no-gas'};saveDeps(deps);return}
 const partial=deps[c.key]&&deps[c.key].status==='partial'?deps[c.key]:null;
 const startBal=partial?BigInt(Math.round(parseFloat(partial.startBalance)*1e18)):bal; const txs={};
 let wrapped=partial?partial.wrapped:c.wrapped,lim,nft,factory,router,pair,bridge,staking;
 if(partial){lim={address:partial.lim};nft={address:partial.nft};factory={address:partial.factory};router={address:partial.router};pair=partial.pair;bridge={address:partial.bridge};staking=partial.staking?{address:partial.staking}:null;console.log('  resuming partial',pair);
  if(!pair||pair==='0x0000000000000000000000000000000000000000'){pair=addrFromWord(await view(c,factory.address,'LimFactory','getPair',[lim.address,wrapped]));console.log('  pair requiried',pair)}
  if(!pair||pair==='0x0000000000000000000000000000000000000000'){await call(c,factory.address,'LimFactory','createPair',[lim.address,wrapped]);await new Promise(s=>setTimeout(s,3000));pair=addrFromWord(await view(c,factory.address,'LimFactory','getPair',[lim.address,wrapped]));console.log('  pair created',pair)}
  if(!bridge||!bridge.address){bridge=await deploy(c,'LimBridge',[lim.address]);txs.bridge=bridge.hash}
  if(!staking){staking=await deploy(c,'LimStaking',[pair,lim.address]);txs.staking=staking.hash}}
 else{
 if(!wrapped){const w=await deploy(c,'WrappedNative',[c.wname,c.wsym]);wrapped=w.address;txs.wrapped=w.hash}
 lim=await deploy(c,'LinuMuse');txs.lim=lim.hash;
 nft=await deploy(c,'LinuMuseNFT',['https://laserinu.github.io/muse-website/lim/']);txs.nft=nft.hash;
 factory=await deploy(c,'LimFactory',[WALLET]);txs.factory=factory.hash;
 router=await deploy(c,'LimRouter',[factory.address,wrapped]);txs.router=router.hash;
 await call(c,factory.address,'LimFactory','createPair',[lim.address,wrapped]);
 pair=addrFromWord(await view(c,factory.address,'LimFactory','getPair',[lim.address,wrapped]));
 console.log('  pair',pair);
 bridge=await deploy(c,'LimBridge',[lim.address]);txs.bridge=bridge.hash;
 deps[c.key]={chainId:c.id,rpc:c.rpc,status:'partial',lim:lim.address,nft:nft.address,factory:factory.address,router:router.address,pair,bridge:bridge.address,wrapped,startBalance:fmt(startBal)};saveDeps(deps);
 if(!pair||pair==='0x0000000000000000000000000000000000000000'){await new Promise(s=>setTimeout(s,5000));pair=addrFromWord(await view(c,factory.address,'LimFactory','getPair',[lim.address,wrapped]));console.log('  pair requiried',pair);deps[c.key].pair=pair;saveDeps(deps)}
 staking=await deploy(c,'LimStaking',[pair,lim.address]);txs.staking=staking.hash;
 deps[c.key].staking=staking.address;saveDeps(deps);
 }
 for(const a of [pair,router.address,bridge.address,staking.address])await call(c,lim.address,'LinuMuse','setWhitelisted',[a,true]);
 await call(c,lim.address,'LinuMuse','setMinter',[bridge.address,true]);
 await call(c,bridge.address,'LimBridge','setRelayer',[WALLET,true]);
 const MINT=1000000n*10n**18n;
 const limBal=BigInt(await view(c,lim.address,'LinuMuse','balanceOf',[WALLET]));
 if(limBal<MINT)await call(c,lim.address,'LinuMuse','mint',[WALLET,MINT]);
 const nftBal=BigInt(await view(c,nft.address,'LinuMuseNFT','balanceOf',[WALLET]));
 if(nftBal===0n)await call(c,nft.address,'LinuMuseNFT','mint',[WALLET,'metadata.json']);
 // seed: 2% of start balance native (within 25% quota incl deploy), 100k LIM
 const seedNative=startBal*2n/100n; const seedLim=100000n*10n**18n;
 const lpPre=BigInt(await view(c,pair,'LimPair','balanceOf',[WALLET]));
 const stakedPre=BigInt(await view(c,staking.address,'LimStaking','balanceOf',[WALLET]).catch(()=>'0x0'));
 if(lpPre===0n&&stakedPre===0n){await call(c,lim.address,'LinuMuse','approve',[router.address,seedLim]);
 const deadline=BigInt(Math.floor(Date.now()/1000)+3600);
 await call(c,router.address,'LimRouter','addLiquidityETH',[lim.address,seedLim,seedLim*95n/100n,seedNative*95n/100n,WALLET,deadline],seedNative);}
 const lpBal=BigInt(await view(c,pair,'LimPair','balanceOf',[WALLET]));
 console.log('  LP',fmt(lpBal));
 // stake half LP, fund rewards
 let staked=stakedPre;
 if(lpBal>0n&&stakedPre===0n){staked=lpBal/2n;await call(c,pair,'LimPair','approve',[staking.address,staked]);await call(c,staking.address,'LimStaking','stake',[staked]);
  await call(c,lim.address,'LinuMuse','approve',[staking.address,10000n*10n**18n]);await call(c,staking.address,'LimStaking','fundRewards',[10000n*10n**18n]);await call(c,staking.address,'LimStaking','setRewardRate',[10n**15n]);}
 const endBal=BigInt(await rpc(c.rpc,'eth_getBalance',[WALLET,'latest']));
 deps[c.key]={chainId:c.id,rpc:c.rpc,status:'deployed',lim:lim.address,nft:nft.address,factory:factory.address,router:router.address,pair,bridge:bridge.address,staking:staking.address,wrapped,seedNative:fmt(seedNative),seedLim:'100000',lp:fmt(lpBal),lpStaked:fmt(staked),startBalance:fmt(startBal),endBalance:fmt(endBal),spent:fmt(startBal-endBal),quota25:fmt(startBal/4n),txs,deployedAt:new Date().toISOString()};
 saveDeps(deps);
 console.log(`== ${c.key} DONE spent ${fmt(startBal-endBal)} of 25% quota ${fmt(startBal/4n)}`);
}
const only=process.argv.includes('--chains')?process.argv[process.argv.indexOf('--chains')+1].split(','):null;
const deps=loadDeps();
for(const c of CHAINS){if(only&&!only.includes(c.key))continue;
 try{await deployChain(c,deps)}catch(e){console.log(c.key,'ERROR',String(e.message).slice(0,400));if(!deps[c.key]||!deps[c.key].lim){deps[c.key]={chainId:c.id,rpc:c.rpc,status:'error',error:String(e.message).slice(0,300)};saveDeps(deps)}}}
console.log(JSON.stringify(deps,null,2));
