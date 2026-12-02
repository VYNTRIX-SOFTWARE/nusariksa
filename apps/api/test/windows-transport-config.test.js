import assert from 'node:assert/strict';
import {test} from 'node:test';
import {mkdtemp,mkdir,writeFile,rm,symlink,realpath} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {loadWindowsTransportConfig} from '../src/windows-transport-config.js';

async function fixture(t){
  const root=await realpath(await mkdtemp(join(tmpdir(),'nr-config-test-')));
  t.after(()=>rm(root,{recursive:true,force:true}));
  const directory=join(root,'config');
  await mkdir(directory);
  return {root,directory,file:join(directory,'server.json')};
}
test('protected configuration reads local mode without accessing TLS files',async t=>{
  const f=await fixture(t);
  await writeFile(f.file,'{"mode":"local"}');
  assert.deepEqual(await loadWindowsTransportConfig(f.directory),{config:{mode:'local'}});
});
test('protected configuration fails closed when missing, malformed, oversized or unknown',async t=>{
  const f=await fixture(t);
  const reject=()=>assert.rejects(loadWindowsTransportConfig(f.directory),/Invalid protected server configuration/);
  await reject();
  for(const content of ['broken','{}','{"mode":"local","extra":true}','x'.repeat(16385)]){
    await writeFile(f.file,content);await reject();
  }
  await assert.rejects(loadWindowsTransportConfig('relative'),/Invalid protected server configuration/);
});
test('LAN configuration requires fixed identity files and a valid certificate',async t=>{
  const f=await fixture(t);
  await writeFile(f.file,JSON.stringify({mode:'lan',origin:'https://192.168.1.2:8443',
    bindAddress:'192.168.1.2',clientNetworks:['192.168.1.0/24']}));
  const reject=()=>assert.rejects(loadWindowsTransportConfig(f.directory),/Invalid protected server configuration/);
  await reject();
  await writeFile(join(f.directory,'gateway-chain.pem'),'invalid');
  await writeFile(join(f.directory,'gateway-key.pem'),'invalid');
  await reject();
});
test('protected configuration rejects symlinked files and directories',{skip:process.platform==='win32'},async t=>{
  const f=await fixture(t);
  const target=join(f.root,'elsewhere.json');
  await writeFile(target,'{"mode":"local"}');
  await symlink(target,f.file);
  await assert.rejects(loadWindowsTransportConfig(f.directory),/Invalid protected server configuration/);
  const linked=join(f.root,'linked');
  await symlink(f.directory,linked,'dir');
  await assert.rejects(loadWindowsTransportConfig(linked),/Invalid protected server configuration/);
});
