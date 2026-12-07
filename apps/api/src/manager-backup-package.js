import {createCipheriv,createDecipheriv,createHmac,randomBytes,scrypt,timingSafeEqual} from 'node:crypto';
import {createReadStream,createWriteStream} from 'node:fs';
import {lstat,realpath,readdir,readFile,writeFile,unlink} from 'node:fs/promises';
import {join,resolve,dirname,basename,parse,sep,win32} from 'node:path';
import {pipeline} from 'node:stream/promises';
import {promisify} from 'node:util';

// A versioned directory package, not a general-purpose archive. No paths supplied
// by the manifest are accepted beyond these fixed basenames. GCM authenticates
// every file; a separate derived key authenticates the manifest and file set.
const FORMAT='NusaRiksa-backup-v1';
const REQUIRED=['SHA256SUMS.txt','application.env','database.dump','provision.env','server.json'];
const TLS=['gateway-chain.pem','gateway-key.pem'];
const MAX_DUMP=32*1024**3;
const MAX_CONFIG=1024**2;
const derive=promisify(scrypt);
export class BackupPackageError extends Error{
  constructor(stage,cause){super('Invalid or unauthenticated backup package',{cause});this.stage=stage;}
}
const fail=()=>{throw Error('Invalid or unauthenticated backup package');};
async function checked(stage,fn){try{return await fn();}catch(error){throw new BackupPackageError(stage,error);}}
const same=(a,b)=>process.platform==='win32'?a.toLowerCase()===b.toLowerCase():a===b;
const hex=(s,n)=>typeof s==='string'&&s.length===2*n&&/^[0-9a-f]+$/.test(s);
function exact(a,b){return a.length===b.length&&a.every((x,i)=>x===b[i]);}
function fileSet(names){
  const sorted=[...names].sort();
  if(!exact(sorted,REQUIRED)&&!exact(sorted,[...REQUIRED,...TLS].sort()))fail();
  return sorted;
}
function limit(name){return name==='database.dump'?MAX_DUMP:MAX_CONFIG;}
// Windows realpath can expand DOS short names or return a drive namespace.
// Normalize only the local drive namespace; UNC, device and volume paths stay denied.
function canonicalSpelling(path){
  if(process.platform!=='win32')return path;
  const normalized=path.startsWith('\\\\?\\')?path.slice(4):path;
  if(!/^[A-Za-z]:\\/.test(normalized)||normalized.slice(2).includes(':'))fail();
  return win32.normalize(normalized);
}
function pathError(code){const error=Error('Invalid backup path');error.code=code;throw error;}
async function directory(path){
  const dir=canonicalSpelling(resolve(path));
  const root=parse(dir).root;
  let current=root,canonical=canonicalSpelling(await realpath(root));
  if(!same(root,canonical))pathError('PATH_ROOT_REDIRECT');
  const pieces=dir.slice(root.length).split(sep).filter(Boolean);
  for(const piece of pieces){
    current=join(current,piece);
    const info=await lstat(current,{bigint:true});
    if(!info.isDirectory()||info.isSymbolicLink())pathError('PATH_LINK_OR_TYPE');
    const actual=canonicalSpelling(await realpath(current));
    // A different spelling is allowed only on Windows, at the same directory
    // level and with the same physical file identity. Never accept a redirect.
    if(!same(dirname(actual),canonical))pathError('PATH_PARENT_REDIRECT');
    if(!same(actual,join(canonical,piece))){
      if(process.platform!=='win32')pathError('PATH_ALIAS_INVALID');
      const resolved=await lstat(actual,{bigint:true});
      if(!resolved.isDirectory()||resolved.isSymbolicLink()||info.ino===0n||
        info.dev!==resolved.dev||info.ino!==resolved.ino)pathError('PATH_ALIAS_INVALID');
    }
    canonical=actual;
  }
  return canonical;
}
async function regular(dir,name,max){
  const file=join(dir,name),info=await lstat(file);
  if(!info.isFile()||info.isSymbolicLink()||info.size<1||info.size>max||info.nlink!==1)pathError('PATH_LINK_OR_TYPE');
  if(!same(canonicalSpelling(await realpath(file)),file))pathError('PATH_FILE_REDIRECT');
  return {file,size:info.size};
}
async function keyMaterial(password,salt){
  if(!Buffer.isBuffer(password)||password.length<16||password.length>1024)fail();
  return derive(password,salt,64,{N:131072,r:8,p:1,maxmem:256*1024**2});
}
function aad(salt,name,size){return Buffer.from(JSON.stringify([FORMAT,salt,name,size]));}
function mac(key,payload){return createHmac('sha256',key).update(JSON.stringify(payload)).digest();}
async function empty(dir){if((await readdir(dir)).length)fail();}
export async function sealBackup(source,destination,password){
  source=await checked('source-directory',()=>directory(source));destination=await checked('destination-directory',()=>directory(destination));
  if(same(source,destination))throw new BackupPackageError('same-directory');
  await checked('destination-empty',()=>empty(destination));
  const names=await checked('source-file-set',async()=>fileSet(await readdir(source)));
  const salt=randomBytes(32).toString('hex'),material=await checked('key-derivation',()=>keyMaterial(password,Buffer.from(salt,'hex')));
  const files=[],written=[];
  try{
    for(const name of names){
      const {file,size}=await checked('source-file',()=>regular(source,name,limit(name)));
      const nonce=randomBytes(12),cipher=createCipheriv('aes-256-gcm',material.subarray(0,32),nonce);
      cipher.setAAD(aad(salt,name,size));
      const output=join(destination,name+'.enc');written.push(output);
      await checked('encrypt-file',async()=>{
        await pipeline(createReadStream(file),cipher,createWriteStream(output,{flags:'wx',mode:0o600}));
        if((await lstat(output)).size!==size)fail();
      });
      files.push({name,size,nonce:nonce.toString('hex'),tag:cipher.getAuthTag().toString('hex')});
    }
    const payload={format:FORMAT,salt,files};
    const output=join(destination,'manifest.json');written.push(output);
    await checked('write-manifest',()=>writeFile(output,JSON.stringify({payload,mac:mac(material.subarray(32),payload).toString('hex')})+'\n',{flag:'wx',mode:0o600}));
  }catch(error){
    await Promise.allSettled(written.map(file=>unlink(file)));throw error;
  }finally{material.fill(0);}
}
export async function openBackup(source,destination,password){
  source=await checked('source-directory',()=>directory(source));destination=await checked('destination-directory',()=>directory(destination));
  if(same(source,destination))throw new BackupPackageError('same-directory');
  await checked('destination-empty',()=>empty(destination));
  const manifestFile=await checked('manifest-file',()=>regular(source,'manifest.json',16384));
  let envelope;
  try{envelope=JSON.parse(await readFile(manifestFile.file,'utf8'));}catch{fail();}
  const p=envelope?.payload;
  if(!exact(Object.keys(envelope??{}).sort(),['mac','payload'])||
    !p||!exact(Object.keys(p).sort(),['files','format','salt'])||
    p.format!==FORMAT||!hex(p.salt,32)||!hex(envelope.mac,32)||!Array.isArray(p.files)||
    ![5,7].includes(p.files.length))fail();
  for(const f of p.files){
    if(!f||!exact(Object.keys(f).sort(),['name','nonce','size','tag'])||
      typeof f.name!=='string'||!Number.isSafeInteger(f.size)||f.size<1||f.size>limit(f.name)||
      !hex(f.nonce,12)||!hex(f.tag,16))fail();
  }
  const names=fileSet(p.files.map(f=>f.name));
  if(!exact(p.files.map(f=>f.name),names)||new Set(p.files.map(f=>f.nonce)).size!==p.files.length||
    !exact((await readdir(source)).sort(),['manifest.json',...names.map(n=>n+'.enc')].sort()))fail();
  const material=await checked('key-derivation',()=>keyMaterial(password,Buffer.from(p.salt,'hex'))),written=[];
  try{
    if(!timingSafeEqual(mac(material.subarray(32),p),Buffer.from(envelope.mac,'hex')))throw new BackupPackageError('manifest-authentication');
    for(const f of p.files){
      const {file,size}=await checked('encrypted-file',()=>regular(source,f.name+'.enc',limit(f.name)));
      if(size!==f.size)fail();
      const decipher=createDecipheriv('aes-256-gcm',material.subarray(0,32),Buffer.from(f.nonce,'hex'));
      decipher.setAAD(aad(p.salt,f.name,f.size));
      decipher.setAuthTag(Buffer.from(f.tag,'hex'));
      const output=join(destination,f.name);written.push(output);
      // Never consume any restored file until all GCM tags have verified.
      await checked('decrypt-file',async()=>{
        await pipeline(createReadStream(file),decipher,createWriteStream(output,{flags:'wx',mode:0o600}));
        if((await lstat(output)).size!==f.size)fail();
      });
    }
  }catch(error){
    await Promise.allSettled(written.map(file=>unlink(file)));throw error;
  }finally{material.fill(0);}
}
