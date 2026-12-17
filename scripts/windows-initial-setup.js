import {readFile,lstat,realpath} from 'node:fs/promises';
import {resolve,dirname} from 'node:path';
import {parseEnv} from 'node:util';
import {createPool} from '../apps/api/src/database.js';
import {validDbPort} from '../apps/api/src/windows-ports.js';
import {issueSetupAuthorization} from '../apps/api/src/setup-authorization.js';
import {bootstrapWithSetupAuthorization} from '../apps/api/src/bootstrap.js';
import {parseInitialSetupInput} from '../apps/api/src/initial-setup-input.js';

let pool,authorization;
const emit=value=>process.stdout.write(JSON.stringify(value)+'\n');
const timer=setTimeout(()=>{process.exitCode=1;process.exit(1);},610000);
try{
  if(process.platform!=='win32'||process.argv.length!==3)throw Error('Local Windows setup required');
  const path=resolve(process.argv[2]);
  for(const item of [dirname(dirname(path)),dirname(path),path]){
    const info=await lstat(item);
    if(info.isSymbolicLink()||(await realpath(item)).toLowerCase()!==item.toLowerCase())throw Error('Invalid protected path');
  }
  const info=await lstat(path);
  if(!info.isFile()||info.size<1||info.size>32768)throw Error('Invalid protected file');
  const config=parseEnv(await readFile(path,'utf8'));
  const u=new URL(config.NR_OWNER_URL);
  if(u.protocol!=='postgresql:'||u.hostname!=='127.0.0.1'||!validDbPort(u.port)||
    u.username!=='nusariksa_owner'||u.pathname!=='/nusariksa'||u.search||u.hash||
    !/^[a-f0-9]{64}$/.test(u.password))throw Error('Invalid protected database');
  pool=createPool(u.href);
  const {rows}=await pool.query('SELECT (SELECT count(*)::int FROM institutions) AS institutions,(SELECT count(*)::int FROM users) AS users');
  if(rows[0].institutions!==0||rows[0].users!==0){
    if(rows[0].institutions!==1||rows[0].users<1)throw Error('Inconsistent database');
    emit({status:'configured'});
  }else{
    authorization=issueSetupAuthorization();
    emit({status:'ready',code:authorization.code});
    // No password or activation code is passed as an argument, environment
    // value, file, HTTP request or log entry. Only the private stdin pipe.
    const chunks=[];let length=0;
    for await(const chunk of process.stdin){
      length+=chunk.length;
      if(length>16386)throw Error('Setup input too large');
      chunks.push(chunk);
    }
    const input=Buffer.concat(chunks);
    for(const chunk of chunks)chunk.fill(0);
    let setup;
    try{setup=parseInitialSetupInput(input.toString('ascii').trimEnd(),authorization.code);}
    finally{input.fill(0);}
    await bootstrapWithSetupAuthorization(pool,setup,authorization,authorization.code);
    emit({status:'created'});
  }
}catch{
  emit({status:'error'});
  process.exitCode=1;
}finally{
  authorization?.revoke();
  if(pool)await pool.end();
  clearTimeout(timer);
}
