import {createHash} from 'node:crypto';
import {lstat,readdir,readFile} from 'node:fs/promises';
import {join} from 'node:path';

const digest=bytes=>createHash('sha256').update(bytes).digest('hex');
const reject=()=>{throw new Error('Lightweight update requires identical runtime, dependency lock and migration history');};

async function regularFile(path){
  const info=await lstat(path);
  if(!info.isFile()||info.isSymbolicLink())reject();
  return digest(await readFile(path));
}
async function directory(path){
  const info=await lstat(path);
  if(!info.isDirectory()||info.isSymbolicLink())reject();
}
async function migrationHashes(root){
  const folder=join(root,'application','database','migrations');
  await directory(folder);
  const names=(await readdir(folder)).sort();
  if(!names.length||names.some(name=>!/^\d{4}_[a-z0-9_]+\.sql$/.test(name)))reject();
  const hashes=[];
  for(const name of names)hashes.push([name,await regularFile(join(folder,name))]);
  return hashes;
}

// Compare the staged candidate with the installed layout. This is a
// compatibility gate, not package authenticity or database readiness.
export async function inspectUpgradeCompatibility(installed,candidate){
  async function snapshot(root){
    await directory(root);
    await directory(join(root,'tools'));
    await directory(join(root,'application'));
    await directory(join(root,'application','database'));
    return {
      runtime:await regularFile(join(root,'tools','dependencies.json')),
      dependencies:await regularFile(join(root,'application','package-lock.json')),
      migrations:await migrationHashes(root),
    };
  }
  const before=await snapshot(installed),after=await snapshot(candidate);
  if(JSON.stringify(before)!==JSON.stringify(after))reject();
  return Object.freeze({migrationCount:before.migrations.length,compatibilityDigest:digest(JSON.stringify(before))});
}

// Adapter contract: journal is durable, backup returns only after a
// verified backup, and rollback is idempotent even after a partial swap.
// The adapter must own the Windows maintenance lock throughout.
// No migration or destructive database restore is performed here.
export async function runCompatibleUpgrade(adapter){
  const methods=['preflight','journal','quiesce','backup','apply','verify','rollback','verifyPrevious'];
  if(methods.some(name=>typeof adapter?.[name]!=='function'))throw new TypeError('Incomplete upgrade adapter');
  const plan=await adapter.preflight();
  if(!plan||typeof plan.compatibilityDigest!=='string'||!/^[a-f0-9]{64}$/.test(plan.compatibilityDigest))throw new Error('Upgrade compatibility not established');
  await adapter.journal('prepared');
  let backup=null;
  try{
    await adapter.journal('maintenance-pending');
    await adapter.quiesce();
    await adapter.journal('backup-pending');
    backup=await adapter.backup();
    if(!backup||backup.verified!==true||typeof backup.id!=='string'||!backup.id)throw new Error('Verified backup required');
    await adapter.journal('apply-pending',{backupId:backup.id});
    await adapter.apply();
    await adapter.journal('verify-pending');
    if(await adapter.verify()!==true)throw new Error('Upgrade readiness failed');
    await adapter.journal('committed');
    return {status:'committed'};
  }catch(cause){
    try{
      await adapter.journal('rollback-pending');
      await adapter.rollback({backup});
      if(await adapter.verifyPrevious()!==true)throw new Error('Previous version readiness failed');
      await adapter.journal('rolled-back');
    }catch{
      // Do not declare recovery complete or continue automatically.
      try{await adapter.journal('recovery-required');}catch{}
      throw new Error('Upgrade recovery required',{cause});
    }
    throw new Error('Upgrade rolled back',{cause});
  }
}
