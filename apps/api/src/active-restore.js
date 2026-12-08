import {randomBytes} from 'node:crypto';
import {buildPortableEnvironment,environmentHash,choosePortableEnvironment} from './portable-restore-config.js';
import {readFile,open,rename} from 'node:fs/promises';
import {join} from 'node:path';
import {parseEnv} from 'node:util';
import pg from 'pg';
import {configureEvidenceKeys} from './evidence-keyring.js';
import {verifyRecoveredDatabase} from './recovery-verification.js';
import {readMfaKey,verifyStoredTotpSecrets} from './totp-mfa.js';
import {recoveryNames} from './recovery-cutover.js';

const live='nusariksa',ownerRole='nusariksa_owner',runtimeRole='nusariksa_app';
const oid=x=>typeof x==='string'&&/^[1-9][0-9]*$/.test(x);
export function restoreLayout(j,rows){
  const n=recoveryNames(j.id);
  if(!oid(j.oldOid)||!oid(j.candidateOid)||j.oldOid===j.candidateOid)throw Error('Invalid restore identities');
  const by=Object.fromEntries(rows.map(r=>[r.datname,r]));
  if(rows.length!==2||rows.some(r=>r.owner!==ownerRole))throw Error('Unexpected restore layout');
  if(by[live]?.oid===j.oldOid&&by[live].connectable===true&&by[n.candidate]?.oid===j.candidateOid&&by[n.candidate].connectable===true)return 'original';
  if(by[live]?.oid===j.candidateOid&&by[live].connectable===true&&by[n.previous]?.oid===j.oldOid&&by[n.previous].connectable===false)return 'activated';
  throw Error('Uncertain restore identity');
}
export function recoveryDecision(layout,committed){
  if(layout==='activated')return committed?'keep':'rollback';
  if(layout==='original'&&!committed)return 'keep';
  throw Error('Inconsistent restore commit');
}
async function durableBytes(path,data){
  const tmp=path+'.'+randomBytes(12).toString('hex')+'.tmp';
  const f=await open(tmp,'wx');
  try{await f.writeFile(data);await f.sync();}finally{await f.close();}
  await rename(tmp,path);
}
async function durable(path,data){await durableBytes(path,JSON.stringify(data));}
async function optional(path){
  try{return JSON.parse(await readFile(path,'utf8'));}catch(e){if(e.code==='ENOENT')return null;throw e;}
}
async function layout(admin,j){
  const n=recoveryNames(j.id);
  return (await admin.query("SELECT d.datname,d.oid::text AS oid,d.datallowconn AS connectable,r.rolname AS owner FROM pg_database d JOIN pg_roles r ON r.oid=d.datdba WHERE d.datname=ANY($1::text[])",[[live,n.candidate,n.previous]])).rows;
}
async function checkOriginal(admin,j){
  const rows=await layout(admin,j);
  if(!rows.some(r=>r.datname===live&&r.oid===j.oldOid&&r.owner===ownerRole&&r.connectable))throw Error('Original database not present');
  if(rows.some(r=>r.datname===recoveryNames(j.id).previous))throw Error('Unexpected previous slot');
}
async function swap(admin,j,direction){
  const n=recoveryNames(j.id),c=await admin.connect();
  const before=direction==='activate'?'original':'activated',after=direction==='activate'?'activated':'original';
  try{
    await c.query('BEGIN');
    await c.query("SET LOCAL lock_timeout='5s'");
    await c.query("SET LOCAL statement_timeout='20s'");
    if((await c.query('SELECT current_database() AS db')).rows[0]?.db!=='postgres'||restoreLayout(j,await layout(c,j))!==before)throw Error('Restore layout mismatch');
    if(direction==='activate'){
      await c.query('ALTER DATABASE '+live+' WITH ALLOW_CONNECTIONS false');
      await c.query('ALTER DATABASE '+live+' RENAME TO '+n.previous);
      await c.query('ALTER DATABASE '+n.candidate+' RENAME TO '+live);
    }else{
      await c.query('ALTER DATABASE '+live+' RENAME TO '+n.candidate);
      await c.query('ALTER DATABASE '+n.previous+' RENAME TO '+live);
      await c.query('ALTER DATABASE '+live+' WITH ALLOW_CONNECTIONS true');
    }
    if(restoreLayout(j,await layout(c,j))!==after)throw Error('Restore transaction mismatch');
    await c.query('COMMIT');
  }catch(e){await c.query('ROLLBACK').catch(()=>{});throw e;}finally{c.release();}
  if(restoreLayout(j,await layout(admin,j))!==after)throw Error('Restore result mismatch');
}
async function verify(p,database,actor,password,environment){
  const env=environment??parseEnv(await readFile(join(p.directory,'..','..','config','application.env'),'utf8'));
  const keys=configureEvidenceKeys({legacyKey:env.EVIDENCE_ENCRYPTION_KEY,keysJson:env.EVIDENCE_KEYRING,activeId:env.EVIDENCE_ACTIVE_KEY_ID});
  const key=readMfaKey(env.MFA_ENCRYPTION_KEY);
  const pool=new pg.Pool({connectionString:p.databaseUrl(p.superUrl,actor,password,database).href,connectionTimeoutMillis:10000});
  try{
    const report=await verifyRecoveredDatabase(pool,keys);
    await verifyStoredTotpSecrets(pool,key);
    return report.migrations;
  }finally{key.fill(0);await pool.end();}
}
async function verifyLive(p,environment){
  const count=await verify(p,live,ownerRole,p.owner.password,environment);
  await p.verifyRuntime(p.superUrl,runtimeRole,p.runtime.password,live,count);
}
async function noSessions(admin,name){
  const r=await admin.query('SELECT count(*)::int AS n FROM pg_stat_activity WHERE datname=$1',[name]);
  if(r.rows[0].n!==0)throw Error('Database sessions remain');
}
export async function activeRestore(p){
  const {admin,directory}=p;
  const intent=join(directory,'intent.json'),prepared=join(directory,'prepared.json'),commit=join(directory,'commit.json');
  if(await optional(intent)||await optional(prepared)||await optional(commit))throw Error('Restore already pending');
  const pkg=join(directory,'package');
  const configFile=join(directory,'..','..','config','application.env');
  const original=await readFile(configFile);
  const source=await readFile(join(pkg,'application.env'));
  const matchingProvision=(await readFile(join(pkg,'provision.env'))).equals(await readFile(p.provisionFile));
  let environment;
  if(p.portable){
    if(matchingProvision)throw Error('Use same-installation restore');
    const targetConfig=JSON.parse(await readFile(join(directory,'..','..','config','server.json'),'utf8'));
    if(targetConfig.mode!=='local')throw Error('Fresh local destination required');
    // Only an uninitialized installation may adopt another installation's keys.
    const fresh=new pg.Pool({connectionString:p.owner.href,connectionTimeoutMillis:10000});
    try{
      const {rows}=await fresh.query('SELECT (SELECT count(*)::int FROM institutions) AS institutions,(SELECT count(*)::int FROM users) AS users');
      if(rows.length!==1||rows[0].institutions!==0||rows[0].users!==0)throw Error('Destination already initialized');
    }finally{await fresh.end();}
    const replacement=buildPortableEnvironment(parseEnv(original.toString('utf8')),parseEnv(source.toString('utf8')),p.runtime.href);
    const meta={originalHash:environmentHash(original),replacementHash:environmentHash(replacement)};
    await durableBytes(join(directory,'portable.env'),replacement);
    await durable(join(directory,'portable.json'),meta);
    environment=parseEnv(replacement);
  }else if(!matchingProvision||!source.equals(original))throw Error('Installation mismatch');
  await noSessions(admin,live);
  const id=randomBytes(12).toString('hex'),n=recoveryNames(id),password=randomBytes(32).toString('hex');
  const rows=await layout(admin,{id});
  if(rows.length!==1||rows[0].owner!==ownerRole||!rows[0].connectable||!oid(rows[0].oid))throw Error('Unexpected original database');
  const j={id,oldOid:rows[0].oid,...(p.portable?{portable:true}:{})};
  await durable(intent,j);
  await admin.query("CREATE ROLE "+n.owner+" LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '"+password+"'");
  await admin.query('CREATE DATABASE '+n.candidate+' OWNER '+n.owner+' TEMPLATE template0');
  await admin.query('REVOKE ALL ON DATABASE '+n.candidate+' FROM PUBLIC');
  // No access to the original database by the archive restoration account.
  const isolation=await admin.query("SELECT has_database_privilege($1,'nusariksa','CONNECT') AS live,has_database_privilege('nusariksa_app',$2,'CONNECT') AS candidate",[n.owner,n.candidate]);
  if(Object.values(isolation.rows[0]).some(Boolean))throw Error('Restore role not isolated');
  const u=p.databaseUrl(p.superUrl,n.owner,password,n.candidate);
  await p.run('pg_restore',['--no-owner','--no-acl','--single-transaction','--exit-on-error','--dbname='+n.candidate,join(pkg,'database.dump')],u,n.candidate);
  await verify(p,n.candidate,n.owner,password,environment);
  const target=new pg.Pool({connectionString:p.databaseUrl(p.superUrl,'postgres',p.superUrl.password,n.candidate).href,connectionTimeoutMillis:10000});
  try{
    await target.query('REASSIGN OWNED BY '+n.owner+' TO '+ownerRole);
    await target.query('DROP OWNED BY '+n.owner);
    await target.query('REVOKE CREATE ON SCHEMA public FROM PUBLIC');
    await target.query('GRANT USAGE ON SCHEMA public TO '+runtimeRole);
    await target.query('GRANT SELECT,INSERT,UPDATE,DELETE ON ALL TABLES IN SCHEMA public TO '+runtimeRole);
    await target.query('REVOKE INSERT,UPDATE,DELETE ON schema_migrations FROM '+runtimeRole);
    await target.query('GRANT USAGE,SELECT ON ALL SEQUENCES IN SCHEMA public TO '+runtimeRole);
    await target.query('GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO '+runtimeRole);
  }finally{await target.end();}
  await admin.query('ALTER DATABASE '+n.candidate+' OWNER TO '+ownerRole);
  await admin.query('GRANT CONNECT ON DATABASE '+n.candidate+' TO '+runtimeRole);
  await admin.query('DROP ROLE '+n.owner);
  const count=await verify(p,n.candidate,ownerRole,p.owner.password,environment);
  await p.verifyRuntime(p.superUrl,runtimeRole,p.runtime.password,n.candidate,count);
  j.candidateOid=(await layout(admin,j)).find(r=>r.datname===n.candidate)?.oid;
  if(restoreLayout(j,await layout(admin,j))!=='original')throw Error('Candidate identity mismatch');
  await durable(prepared,j);
  await noSessions(admin,live);
  await swap(admin,j,'activate');
  await verifyLive(p,environment);
  // Persist commit before application may be enabled. After commit never roll
  // back automatically, because the application may have accepted new writes.
  await durable(commit,j);
  console.log('PASS: active database cutover committed; previous database disabled and retained.');
}
export async function recoverActiveRestore(p){
  const {admin,directory}=p;
  const j=await optional(join(directory,'intent.json'));
  const prepared=await optional(join(directory,'prepared.json'));
  const commit=await optional(join(directory,'commit.json'));
  const portable=await optional(join(directory,'portable.json'));
  if((j?.portable||prepared?.portable||commit?.portable)&&!portable)throw Error('Portable configuration journal missing');
  if(commit&&Boolean(commit.portable)!==Boolean(portable))throw Error('Portable commit mismatch');
  let environment;
  if(portable){
    const current=await readFile(join(directory,'..','..','config','application.env'));
    const staged=await readFile(join(directory,'portable.env')).catch(e=>{if(e.code==='ENOENT')return null;throw e;});
    environment=parseEnv(choosePortableEnvironment(portable,current,staged,Boolean(commit)).toString('utf8'));
  }
  await noSessions(admin,live);
  if(!j){
    if(prepared||commit)throw Error('Restore intent missing');
    await verifyLive(p,environment);
    return;
  }
  recoveryNames(j.id);
  if(!oid(j.oldOid))throw Error('Invalid original identity');
  if(!prepared){
    if(commit)throw Error('Restore preparation missing');
    await checkOriginal(admin,j);
    // A crash during preparation can leave an inactive candidate; retain it
    // rather than delete an object whose OID was not durably captured.
    await verifyLive(p,environment);
    console.log('PASS: original database verified; inspect any inactive preparation residue.');
    return;
  }
  if(prepared.id!==j.id||prepared.oldOid!==j.oldOid||Boolean(prepared.portable)!==Boolean(j.portable))throw Error('Restore journal mismatch');
  if(commit&&(commit.id!==prepared.id||commit.oldOid!==prepared.oldOid||commit.candidateOid!==prepared.candidateOid||Boolean(commit.portable)!==Boolean(prepared.portable)))throw Error('Restore commit mismatch');
  const decision=recoveryDecision(restoreLayout(prepared,await layout(admin,prepared)),Boolean(commit));
  if(decision==='rollback')await swap(admin,prepared,'rollback');
  await verifyLive(p,environment);
  console.log('PASS: interrupted restore resolved without discarding post-commit writes.');
}
