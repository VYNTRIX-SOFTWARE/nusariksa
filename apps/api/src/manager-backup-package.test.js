import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,mkdir,writeFile,readFile,readdir,rm,symlink,link,realpath} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {sealBackup,openBackup} from './manager-backup-package.js';

test('portable encrypted backup package: round trip, wrong password, tampered data, manifest and unexpected files',async()=>{
  const root=await mkdtemp(join(tmpdir(),'nr-package-test-'));
  const source=join(root,'source'),sealed=join(root,'sealed'),out=join(root,'output');
  const password=Buffer.from('synthetic test passphrase 2026');
  const names=['SHA256SUMS.txt','application.env','database.dump','provision.env','server.json','gateway-chain.pem','gateway-key.pem'];
  try{
    for(const d of [source,sealed,out])await mkdir(d);
    for(const name of names)await writeFile(join(source,name),'synthetic private data '+name);
    await sealBackup(source,sealed,password);
    assert.deepEqual((await readdir(sealed)).sort(),['manifest.json',...names.map(n=>n+'.enc')].sort());
    for(const name of names)assert.notDeepEqual(await readFile(join(source,name)),await readFile(join(sealed,name+'.enc')));
    await openBackup(sealed,out,password);
    for(const name of names){assert.deepEqual(await readFile(join(source,name)),await readFile(join(out,name)));await rm(join(out,name));}
    await assert.rejects(openBackup(sealed,out,Buffer.from('different test passphrase')));
    assert.deepEqual(await readdir(out),[]);
    const ciphertext=join(sealed,'database.dump.enc'),original=await readFile(ciphertext);
    const corrupted=Buffer.from(original);corrupted[0]^=1;await writeFile(ciphertext,corrupted);
    await assert.rejects(openBackup(sealed,out,password));assert.deepEqual(await readdir(out),[]);
    await writeFile(ciphertext,original);
    const mf=join(sealed,'manifest.json'),raw=await readFile(mf);
    const changed=JSON.parse(raw);changed.payload.files[0].name='../escape';
    await writeFile(mf,JSON.stringify(changed));
    await assert.rejects(openBackup(sealed,out,password));assert.deepEqual(await readdir(out),[]);
    await writeFile(mf,raw);
    await writeFile(join(sealed,'unexpected'),'x');
    await assert.rejects(openBackup(sealed,out,password));assert.deepEqual(await readdir(out),[]);
  }finally{password.fill(0);await rm(root,{recursive:true,force:true});}
});

test('local package without TLS and CLI stdin contract',async()=>{
  const {spawnSync}=await import('node:child_process');
  const {fileURLToPath}=await import('node:url');
  const script=fileURLToPath(new URL('../../../scripts/windows-manager-package.js',import.meta.url));
  const root=await mkdtemp(join(tmpdir(),'nr local package '));
  const source=join(root,'source'),sealed=join(root,'sealed'),out=join(root,'output');
  const password=Buffer.from('synthetic local passphrase 2026');
  const names=['SHA256SUMS.txt','application.env','database.dump','provision.env','server.json'];
  function cli(action,from,to,input){
    return spawnSync(process.execPath,[script,action,from,to],{input,encoding:'utf8',timeout:30000,windowsHide:true});
  }
  try{
    for(const d of [source,sealed,out])await mkdir(d);
    for(const name of names)await writeFile(join(source,name),'synthetic local '+name);
    let result=cli('seal',source,sealed,password.toString('base64')+'\r\n');
    assert.equal(result.status,0,result.stderr);
    result=cli('open',sealed,out,password.toString('base64')+'\n');
    assert.equal(result.status,0,result.stderr);
    for(const name of names){assert.deepEqual(await readFile(join(source,name)),await readFile(join(out,name)));await rm(join(out,name));}
    result=cli('open',sealed,out,Buffer.concat([Buffer.from([239,187,191]),Buffer.from(password.toString('base64')+'\r\n')]));
    assert.notEqual(result.status,0);
    assert.match(result.stderr,/stage=stdin code=STDIN_BOM/);
    assert.deepEqual(await readdir(out),[]);
    result=cli('open',sealed,out,'not-base64\n');
    assert.notEqual(result.status,0);
    assert.match(result.stderr,/stage=stdin code=STDIN_SYNTAX/);
    assert.deepEqual(await readdir(out),[]);
    // A literal backslash-n is not a line terminator (Windows PowerShell regression).
    result=cli('open',sealed,out,password.toString('base64')+'\\n');
    assert.notEqual(result.status,0);
    assert.match(result.stderr,/stage=stdin code=STDIN_SYNTAX/);
    assert.deepEqual(await readdir(out),[]);
  }finally{password.fill(0);await rm(root,{recursive:true,force:true});}
});

test('backup package rejects a linked source, ancestor, destination and hard-linked file',async()=>{
  // Canonical test root avoids platform-specific temporary-directory aliases
  // in this negative case; ordinary tests above retain the original temp path.
  const root=await realpath(await mkdtemp(join(tmpdir(),'nr-link-test-')));
  const source=join(root,'source'),target=join(root,'target'),out=join(root,'output');
  const alias=join(root,'alias'),destination=join(root,'destination-link');
  const password=Buffer.from('synthetic path guard passphrase');
  const type=process.platform==='win32'?'junction':'dir';
  try{
    for(const d of [source,target,out])await mkdir(d);
    const nested=join(target,'nested');await mkdir(nested);
    for(const name of ['SHA256SUMS.txt','application.env','database.dump','provision.env','server.json']){
      await writeFile(join(source,name),'synthetic');
      await writeFile(join(nested,name),'synthetic');
    }
    await symlink(target,alias,type);
    await symlink(out,destination,type);
    for(const [from,to,stage] of [[alias,out,'source-directory'],[join(alias,'nested'),out,'source-directory'],[source,destination,'destination-directory']]){
      await assert.rejects(sealBackup(from,to,password),e=>e.stage===stage&&e.cause?.code==='PATH_LINK_OR_TYPE');
    }
    assert.deepEqual(await readdir(out),[]);
    await link(join(source,'database.dump'),join(root,'linked-dump'));
    await assert.rejects(sealBackup(source,out,password),e=>e.stage==='source-file'&&e.cause?.code==='PATH_LINK_OR_TYPE');
    assert.deepEqual(await readdir(out),[]);
  }finally{password.fill(0);await rm(root,{recursive:true,force:true});}
});
