import {lstat,realpath,open} from 'node:fs/promises';
import {isAbsolute,join,resolve,dirname} from 'node:path';
import {validateGatewayConfig,validateGatewayIdentity} from './gateway-config.js';

const fail=()=>{throw new Error('Invalid protected server configuration');};
const samePath=(a,b)=>process.platform==='win32'?a.toLowerCase()===b.toLowerCase():a===b;
async function checkedDirectory(path){
  const info=await lstat(path);
  if(!info.isDirectory()||info.isSymbolicLink()||!samePath(await realpath(path),path))fail();
}
async function readBounded(directory,name,limit){
  const path=join(directory,name);
  const info=await lstat(path);
  if(!info.isFile()||info.isSymbolicLink()||info.size<1||info.size>limit||
    !samePath(await realpath(path),path))fail();
  const handle=await open(path,'r');
  try{
    const stat=await handle.stat();
    if(!stat.isFile()||stat.size<1||stat.size>limit)fail();
    const buffer=Buffer.alloc(stat.size);
    let offset=0;
    while(offset<buffer.length){
      const result=await handle.read(buffer,offset,buffer.length-offset,offset);
      if(!result.bytesRead)fail();
      offset+=result.bytesRead;
    }
    if((await handle.stat()).size!==stat.size)fail();
    return buffer;
  }finally{await handle.close();}
}

// Read the same protected directory and bounded regular-file contract as
// server.json. The caller validates the complete application environment.
export async function loadWindowsApplicationEnvironment(directory){
  try{
    if(typeof directory!=='string'||!isAbsolute(directory)||resolve(directory)!==directory)fail();
    await checkedDirectory(dirname(directory));
    await checkedDirectory(directory);
    return (await readBounded(directory,'application.env',32768)).toString('utf8');
  }catch{fail();}
}

// Only the installer-owned config directory is accepted by the service
// entrypoint. Its Windows ACL is set by provisioning, not by this reader.
// No arbitrary cert/key paths are accepted in JSON.
export async function loadWindowsTransportConfig(directory,localPort=3000,dbPort=55432){
  try{
    if(typeof directory!=='string'||!isAbsolute(directory)||resolve(directory)!==directory)fail();
    await checkedDirectory(dirname(directory));
    await checkedDirectory(directory);
    const raw=await readBounded(directory,'server.json',16384);
    const config=JSON.parse(raw.toString('utf8'));
    const checked=validateGatewayConfig(config,localPort);
    if(checked.mode==='lan'&&[localPort,dbPort].includes(checked.port))fail();
    if(checked.mode==='local')return {config};
    const certificate=await readBounded(directory,'gateway-chain.pem',131072);
    const privateKey=await readBounded(directory,'gateway-key.pem',65536);
    const identity={certificate,privateKey};
    validateGatewayIdentity(config,identity);
    return {config,identity};
  }catch{fail();}
}
