import test from 'node:test';
import assert from 'node:assert/strict';
import {mkdtemp,mkdir,writeFile,rm} from 'node:fs/promises';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {inspectUpgradeCompatibility,runCompatibleUpgrade} from './windows-upgrade-policy.js';

async function fixture(t){
  const root=await mkdtemp(join(tmpdir(),'nr-upgrade-'));
  t.after(()=>rm(root,{recursive:true,force:true}));
  const installed=join(root,'installed'),candidate=join(root,'candidate');
  for(const path of [installed,candidate]){
    await mkdir(join(path,'tools'),{recursive:true});
    await mkdir(join(path,'application','database','migrations'),{recursive:true});
    await writeFile(join(path,'tools','dependencies.json'),'runtime-lock');
    await writeFile(join(path,'application','package-lock.json'),'dependency-lock');
    await writeFile(join(path,'application','database','migrations','0001_init.sql'),'SELECT 1;');
  }
  return {installed,candidate};
}
test('lightweight upgrade accepts application changes with identical compatibility inputs',async t=>{
  const {installed,candidate}=await fixture(t);
  await writeFile(join(candidate,'application','new-ui.js'),'// updated UI');
  const plan=await inspectUpgradeCompatibility(installed,candidate);
  assert.equal(plan.migrationCount,1);
  assert.match(plan.compatibilityDigest,/^[a-f0-9]{64}$/);
});
for(const [name,path] of [
  ['runtime',['tools','dependencies.json']],
  ['dependency',['application','package-lock.json']],
  ['migration',['application','database','migrations','0001_init.sql']],
]){
  test('rejects changed '+name+' before maintenance',async t=>{
    const {installed,candidate}=await fixture(t);
    await writeFile(join(candidate,...path),'different');
    await assert.rejects(inspectUpgradeCompatibility(installed,candidate),/identical runtime/);
  });
}
test('rejects added or removed migrations',async t=>{
  const {installed,candidate}=await fixture(t);
  const folder=join(candidate,'application','database','migrations');
  await writeFile(join(folder,'0002_extra.sql'),'SELECT 2;');
  await assert.rejects(inspectUpgradeCompatibility(installed,candidate));
  await rm(join(folder,'0002_extra.sql'));
  await rm(join(folder,'0001_init.sql'));
  await assert.rejects(inspectUpgradeCompatibility(installed,candidate));
});
function adapter(fail){
  const events=[];
  const step=name=>{events.push(name);if(name===fail)throw new Error('injected failure');};
  const api={
    preflight:async()=>{step('preflight');return {compatibilityDigest:'a'.repeat(64)};},
    journal:async phase=>step(phase),
    quiesce:async()=>step('quiesce'),
    backup:async()=>{step('backup');return {verified:fail!=='unverified',id:'fixture-backup'};},
    apply:async()=>step('apply'),
    verify:async()=>{step('verify');return fail!=='not-ready'&&fail!=='rollback-fails';},
    rollback:async()=>{step('rollback');if(fail==='rollback-fails')throw new Error('cannot roll back');},
    verifyPrevious:async()=>{step('verifyPrevious');return true;},
  };
  return {api,events};
}
test('commits only after verified backup and readiness',async()=>{
  const {api,events}=adapter();
  assert.deepEqual(await runCompatibleUpgrade(api),{status:'committed'});
  assert.deepEqual(events,['preflight','prepared','maintenance-pending','quiesce','backup-pending','backup','apply-pending','apply','verify-pending','verify','committed']);
});
test('failed preflight never changes services or files',async()=>{
  const {api,events}=adapter('preflight');
  await assert.rejects(runCompatibleUpgrade(api));
  assert.deepEqual(events,['preflight']);
});
for(const fail of ['quiesce','backup','unverified','apply','not-ready','committed']){
  test('rolls back after '+fail,async()=>{
    const {api,events}=adapter(fail);
    await assert.rejects(runCompatibleUpgrade(api),/rolled back/);
    assert.deepEqual(events.slice(-4),['rollback-pending','rollback','verifyPrevious','rolled-back']);
    if(['quiesce','backup','unverified'].includes(fail))assert.ok(!events.includes('apply'));
  });
}
test('failed rollback stays recovery-required and does not claim success',async()=>{
  const {api,events}=adapter('rollback-fails');
  await assert.rejects(runCompatibleUpgrade(api),/recovery required/);
  assert.equal(events.at(-1),'recovery-required');
  assert.ok(!events.includes('committed'));
  assert.ok(!events.includes('rolled-back'));
});
