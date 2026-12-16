#!/usr/bin/env node
// LIM bridge relayer (testnet): watches Locked/Burned events, mints/unlocks on dest via EOA relayer.
// Usage: node relayer.mjs [--once]  (default loop 30s)
import {execFileSync} from 'node:child_process';
import fs from 'node:fs'; import path from 'node:path';
import {encodeFunctionData, decodeEventLog} from '/home/hatch/workspace/privy/agent-cli/node_modules/viem/_esm/index.js';
const HOME=process.env.HOME, DIR=path.join(HOME,'workspace/lim');
const WALLET='0x0A1D2730f4Ae736Bac3D772FaB8607BFd7F650C4';
const deps=JSON.parse(fs.readFileSync(path.join(DIR,'deployments.json'),'utf8'));
const statePath=path.join(DIR,'relayer-state.json');
let state={}; try{state=JSON.parse(fs.readFileSync(statePath,'utf8'))}catch{}
const save=()=>fs.writeFileSync(statePath,JSON.stringify(state,null,2));
const abi=JSON.parse(fs.readFileSync(path.join(DIR,'out/LimBridge.sol/LimBridge.json'),'utf8')).abi;
async function rpc(url,m,p){const r=await fetch(url,{method:'POST',headers:{'Content-Type':'application/json'},body:JSON.stringify({jsonrpc:'2.0',id:1,method:m,params:p}),signal:AbortSignal.timeout(30000)});const j=await r.json();if(j.error)throw new Error(JSON.stringify(j.error).slice(0,200));return j.result}
function privy(payload){execFileSync('bash',[path.join(HOME,'workspace/privy/restore-privy-machine-identity.sh')],{stdio:'ignore'});return execFileSync(path.join(HOME,'workspace/privy/agent-cli/node_modules/.bin/privy-agent-wallet'),['rpc','--json',JSON.stringify(payload)],{encoding:'utf8',timeout:180000})}
async function send(chain,to,data){
 if(chain.chainId===4441){
  const nonce=parseInt(await rpc(chain.rpc,'eth_getTransactionCount',[WALLET,'pending']),16);
  const gas=BigInt(await rpc(chain.rpc,'eth_estimateGas',[{from:WALLET,to,data}]));
  const out=privy({method:'eth_signTransaction',params:{transaction:{from:WALLET,to,value:'0x0',data,chain_id:4441,nonce,gas_limit:Number(gas*13n/10n+50000n),max_fee_per_gas:'0x989680',max_priority_fee_per_gas:'0x0'}}});
  return rpc(chain.rpc,'eth_sendRawTransaction',[JSON.parse(out).data.signed_transaction]);
 }
 const out=privy({method:'eth_sendTransaction',caip2:'eip155:'+chain.chainId,params:{transaction:{from:WALLET,to,value:'0x0',data}}});
 const m=out.match(/0x[0-9a-fA-F]{64}/); if(!m)throw new Error(out.slice(0,200)); return m[0];
}
const byId={}; for(const [k,v] of Object.entries(deps))if(v.status==='deployed')byId[v.chainId]={key:k,...v};
async function tick(){
 for(const [key,chain] of Object.entries(deps)){
  if(chain.status!=='deployed')continue;
  const head=parseInt(await rpc(chain.rpc,'eth_blockNumber',[]),16);
  const from=state[key]??Math.max(0,head-2000);
  if(from>head)continue;
  let logs=[];for(let s=from;s<=head;s+=90){const e=Math.min(head,s+89);logs=logs.concat(await rpc(chain.rpc,'eth_getLogs',[{address:chain.bridge,fromBlock:'0x'+s.toString(16),toBlock:'0x'+e.toString(16)}]).catch(err=>{console.log(key,'logs err',err.message);return[]}))}
  for(const log of logs){
   let ev; try{ev=decodeEventLog({abi,data:log.data,topics:log.topics})}catch{continue}
   if(ev.eventName!=='Locked'&&ev.eventName!=='Burned')continue;
   const {destChain,to,amount,nonce}=ev.args;
   const dest=byId[Number(destChain)]; if(!dest){console.log('no dest deployment',destChain);continue}
   const fn=ev.eventName==='Locked'?'mintWrapped':'unlock';
   const data=encodeFunctionData({abi,functionName:fn,args:[BigInt(chain.chainId),nonce,to,amount]});
   try{const h=await send(dest,dest.bridge,data);console.log(`${key}->${dest.key} ${fn} nonce=${nonce} amount=${amount} tx=${h}`)}
   catch(e){console.log('relay fail (maybe replay/already processed)',key,dest.key,String(e.message).slice(0,200))}
  }
  state[key]=head+1; save();
 }
}
if(process.argv.includes('--once')){await tick()}else{console.log('relayer loop');while(true){await tick().catch(e=>console.log(e.message));await new Promise(s=>setTimeout(s,30000))}}
