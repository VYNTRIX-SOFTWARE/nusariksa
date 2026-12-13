import {isIP} from 'node:net';
import {X509Certificate,createPrivateKey} from 'node:crypto';
import {createSecureContext} from 'node:tls';

import {validAppPort} from './windows-ports.js';
const privateRanges=[[167772160,184549375],[2886729728,2887778303],[3232235520,3232301055]];
const fail=()=>{throw new Error('Invalid gateway configuration');};
function ipv4(value){
  if(typeof value!=='string'||isIP(value)!==4)fail();
  return value.split('.').reduce((n,part)=>n*256+Number(part),0);
}
function privateRange(first,last=first){
  return privateRanges.some(([start,end])=>first>=start&&last<=end);
}
function network(value){
  if(typeof value!=='string'||!/^([0-9.]+)\/([1-9]|[12][0-9]|3[0-2])$/.test(value))fail();
  const [address,prefixText]=value.split('/');
  const first=ipv4(address),prefix=Number(prefixText);
  const size=2**(32-prefix),last=first+size-1;
  if(first%size!==0||!privateRange(first,last))fail();
  return {value,first,last};
}
function exactFields(config,fields){
  if(!config||typeof config!=='object'||Array.isArray(config)||
    Object.keys(config).length!==fields.length||!fields.every(k=>Object.hasOwn(config,k)))fail();
}
function canonicalHttps(raw){
  if(typeof raw!=='string'||raw.length>512)fail();
  let u;
  try{u=new URL(raw);}catch{fail();}
  if(u.protocol!=='https:'||raw!==u.origin||u.username||u.password||u.pathname!=='/'||u.search||u.hash)fail();
  const host=u.hostname,port=Number(u.port||443);
  if(port!==443&&(port<1024||port>65535)||[3000,55432].includes(port))fail();
  if(isIP(host)===4){if(!privateRange(ipv4(host)))fail();}
  else if(isIP(host)||host.length>253||!host.includes('.')||host.endsWith('.localhost')||
    !host.split('.').every(label=>/^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$/.test(label)))fail();
  return {host,port};
}

// Pure validation only. No listener, firewall, file or trust-store changes.
// Local mode is the existing standalone application; LAN mode is opt-in.
export function validateGatewayConfig(config,localPort=3000){
  if(!Number.isInteger(localPort)||!validAppPort(String(localPort)))fail();
  if(config?.mode==='local'){
    exactFields(config,['mode']);
    return {mode:'local',origin:'http://localhost:'+localPort,bindAddress:'127.0.0.1',port:localPort,clientNetworks:[]};
  }
  exactFields(config,['mode','origin','bindAddress','clientNetworks']);
  if(config.mode!=='lan')fail();
  const {host,port}=canonicalHttps(config.origin);
  const bind=ipv4(config.bindAddress);
  if(!privateRange(bind)||(isIP(host)===4&&host!==config.bindAddress))fail();
  if(!Array.isArray(config.clientNetworks)||config.clientNetworks.length<1||config.clientNetworks.length>16)fail();
  const ranges=Array.from(config.clientNetworks,network);
  for(let i=0;i<ranges.length;i++)for(let j=0;j<i;j++)
    if(ranges[i].first<=ranges[j].last&&ranges[j].first<=ranges[i].last)fail();
  return {mode:'lan',origin:config.origin,bindAddress:config.bindAddress,port,
    clientNetworks:ranges.map(r=>r.value)};
}

// Identity preflight checks the supplied leaf and private key, not client trust.
// The caller is responsible for reading protected files and supplying the PEM
// chain. Nothing here imports a CA, disables validation, or opens a socket.
export function validateGatewayIdentity(config,{certificate,privateKey,now=Date.now()}={}){
  const checked=validateGatewayConfig(config);
  if(checked.mode!=='lan'||!Number.isFinite(now))fail();
  try{
    const leaf=new X509Certificate(certificate);
    const key=createPrivateKey(privateKey);
    const host=new URL(checked.origin).hostname;
    const from=Date.parse(leaf.validFrom),until=Date.parse(leaf.validTo);
    const match=isIP(host)===4?leaf.checkIP(host):
      leaf.checkHost(host,{subject:'never',wildcards:false,partialWildcards:false,
        multiLabelWildcards:false,singleLabelSubdomains:false});
    if(leaf.ca||!Number.isFinite(from)||!Number.isFinite(until)||now<from||now>=until||
      !match||!leaf.checkPrivateKey(key))fail();
    if(leaf.keyUsage&&!leaf.keyUsage.includes('1.3.6.1.5.5.7.3.1'))fail();
    createSecureContext({cert:certificate,key:privateKey,minVersion:'TLSv1.2'});
    return {validUntil:new Date(until).toISOString(),host};
  }catch{fail();}
}

// Evaluate the actual socket peer, never a client-supplied proxy header.
export function createGatewayClientPolicy(config){
  const checked=validateGatewayConfig(config);
  if(checked.mode!=='lan')fail();
  const ranges=checked.clientNetworks.map(network);
  return address=>{
    if(typeof address!=='string'||isIP(address)!==4)return false;
    const n=ipv4(address);
    return ranges.some(r=>n>=r.first&&n<=r.last);
  };
}
