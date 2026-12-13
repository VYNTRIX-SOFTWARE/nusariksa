import {validDbPort} from '../apps/api/src/windows-ports.js';
import {spawn} from 'node:child_process';
import {join} from 'node:path';
import {randomBytes} from 'node:crypto';
import {readFile} from 'node:fs/promises';
import {activeRestore, recoverActiveRestore} from '../apps/api/src/active-restore.js';
import {parseEnv} from 'node:util';
import pg from 'pg';
import {configureEvidenceKeys} from '../apps/api/src/evidence-keyring.js';
import {verifyRecoveredDatabase} from '../apps/api/src/recovery-verification.js';
import {readMfaKey,verifyStoredTotpSecrets} from '../apps/api/src/totp-mfa.js';
import {inspectReleaseDatabase} from '../apps/api/src/runtime-readiness.js';
import {recoveryNames,recoveryLayout,assertRecoveryLayout,swapRecoverySlots} from '../apps/api/src/recovery-cutover.js';

const [operation,directory,pgBin,provisionFile]=process.argv.slice(2);
function connection(raw,user,database){
  const u=new URL(raw);
  if(u.protocol!=='postgresql:'||u.hostname!=='127.0.0.1'||!validDbPort(u.port)||u.username!==user||
    u.pathname!=='/'+database||u.search||u.hash||!/^[0-9a-f]{64}$/.test(u.password))throw Error('Invalid connection');
  return u;
}
function run(tool,args,u,database){
  return new Promise((resolve,reject)=>{
    const child=spawn(join(pgBin,tool+'.exe'),args,{windowsHide:true,stdio:'ignore',
      env:{SystemRoot:process.env.SystemRoot,PATH:pgBin,PGHOST:'127.0.0.1',PGPORT:u.port,
        PGUSER:u.username,PGPASSWORD:u.password,PGDATABASE:database,PGCONNECT_TIMEOUT:'10',PGSSLMODE:'disable'}});
    child.once('error',reject);child.once('close',code=>code===0?resolve():reject(Error('PostgreSQL command failed')));
  });
}
let admin,target,created=false,roleCreated=false,name,role,runtimeRole,runtimeCreated=false,slotCreated=false,recoveryId,candidateOid,oldOid,liveIdentity;
async function liveDatabaseIdentity(pool){
  const {rows}=await pool.query("SELECT d.oid::text AS oid,d.datallowconn AS connectable,r.rolname AS owner,d.datacl::text AS acl FROM pg_database d JOIN pg_roles r ON r.oid=d.datdba WHERE d.datname='nusariksa'");
  if(rows.length!==1||rows[0].owner!=='nusariksa_owner'||!rows[0].connectable)throw Error('Live database identity mismatch');
  return JSON.stringify(rows[0]);
}
function databaseUrl(base,user,password,database){
  const u=new URL(base);u.username=user;u.password=password;u.pathname='/'+database;return u;
}
async function assertRecoveryIsolation(admin,role,runtimeRole,name){
  const {rows}=await admin.query(
    "SELECT has_database_privilege($1,'nusariksa','CONNECT') AS owner_live, has_database_privilege($2,'nusariksa','CONNECT') AS runtime_live, "+
    "has_database_privilege('nusariksa_app',$3,'CONNECT') AS live_runtime_candidate, has_database_privilege('nusariksa_owner',$3,'CONNECT') AS live_owner_candidate",
    [role,runtimeRole,name]);
  if(Object.values(rows[0]).some(Boolean))throw Error('Recovery role isolation failed');
}
async function verifyRuntime(base,role,password,database,expected){
  const pool=new pg.Pool({connectionString:databaseUrl(base,role,password,database).href,connectionTimeoutMillis:10000});
  try{
    const readiness=await inspectReleaseDatabase(pool);
    if(readiness.migrations!==expected)throw Error('Runtime migration mismatch');
    const {rows}=await pool.query("SELECT current_database() AS db,current_user AS actor,rolsuper,rolcreatedb,rolcreaterole,rolreplication,rolbypassrls,has_schema_privilege(current_user,'public','CREATE') AS ddl,has_table_privilege(current_user,'schema_migrations','INSERT') AS migration_insert,has_table_privilege(current_user,'schema_migrations','UPDATE') AS migration_update,has_table_privilege(current_user,'schema_migrations','DELETE') AS migration_delete,has_table_privilege(current_user,'users','SELECT') AS users_read,has_table_privilege(current_user,'users','UPDATE') AS users_write FROM pg_roles WHERE rolname=current_user");
    const {db,actor,users_read,users_write,...forbidden}=rows[0];
    if(db!==database||actor!==role||!users_read||!users_write||Object.values(forbidden).some(Boolean))throw Error('Recovered runtime privileges unsafe');
    // Real SELECT and an actual denied DDL statement, not just metadata.
    await pool.query('SELECT count(*) FROM users');
    const client=await pool.connect();
    try{
      await client.query('BEGIN');
      let denied=false;
      try{await client.query('CREATE TABLE public.nr_recovery_ddl_probe(id int)');}catch(error){denied=error.code==='42501';}
      await client.query('ROLLBACK');
      if(!denied)throw Error('Runtime DDL was not denied');
    }finally{client.release();}
  }finally{await pool.end();}
}
try{
  if(process.platform!=='win32'||process.argv.length!==6||!['backup','rehearse','restore','restore-recover','restore-portable'].includes(operation)||!directory||!pgBin||!provisionFile)throw Error('Invalid operation');
  const current=parseEnv(await readFile(provisionFile,'utf8'));
  const owner=connection(current.NR_OWNER_URL,'nusariksa_owner','nusariksa');
  const superUrl=connection(current.NR_SUPER_URL,'postgres','postgres');
  if(owner.port!==superUrl.port)throw Error('Dedicated cluster ports differ');
  admin=new pg.Pool({connectionString:superUrl.href,connectionTimeoutMillis:10000});
  const identity=(await admin.query("SELECT current_database() AS db, inet_server_addr()::text AS host, inet_server_port() AS port, current_setting('server_version_num')::int AS version")).rows[0];
  if(identity.db!=='postgres'||identity.host!=='127.0.0.1/32'&&identity.host!=='127.0.0.1'||identity.port!==Number(superUrl.port)||identity.version<170000||identity.version>=180000)throw Error('Invalid cluster');
  if(['restore','restore-recover','restore-portable'].includes(operation)){
    const runtime=connection(current.NR_RUNTIME_URL,'nusariksa_app','nusariksa');
    if(runtime.port!==superUrl.port)throw Error('Dedicated cluster ports differ');
    const params={admin,superUrl,owner,runtime,directory,provisionFile,run,verifyRuntime,databaseUrl,assertRecoveryIsolation,portable:operation==='restore-portable'};
    if(operation!=='restore-recover')await activeRestore(params);
    else await recoverActiveRestore(params);
  }else{
  liveIdentity=await liveDatabaseIdentity(admin);
  if(operation==='backup'){
    await run('pg_dump',['--format=custom','--file='+join(directory,'database.dump')],owner,'nusariksa');
    console.log('PASS: logical backup created.');
  }else{
    // Restore only a generated, new database; never use --clean or --create.
    const id=randomBytes(12).toString('hex'),password=randomBytes(32).toString('hex');
    recoveryId=id;
    const names=recoveryNames(id);
    name=names.candidate;role=names.owner;runtimeRole=names.runtime;
    // The archive is restored as a new non-superuser with no rights to the live database.
    await admin.query("CREATE ROLE "+role+" LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '"+password+"'");
    roleCreated=true;
    await admin.query('CREATE DATABASE '+name+' OWNER '+role+' TEMPLATE template0');
    created=true;
    await admin.query('REVOKE ALL ON DATABASE '+name+' FROM PUBLIC');
    const runtimePassword=randomBytes(32).toString('hex');
    await admin.query("CREATE ROLE "+runtimeRole+" LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '"+runtimePassword+"'");
    runtimeCreated=true;
    await assertRecoveryIsolation(admin,role,runtimeRole,name);
    const u=databaseUrl(superUrl,role,password,name);
    await run('pg_restore',['--no-owner','--no-acl','--single-transaction','--exit-on-error','--dbname='+name,join(directory,'database.dump')],u,name);
    target=new pg.Pool({connectionString:u.href,connectionTimeoutMillis:10000});
    // Load keys only from the protected backup, never print them.
    const saved=parseEnv(await readFile(join(directory,'application.env'),'utf8'));
    const keys=configureEvidenceKeys({legacyKey:saved.EVIDENCE_ENCRYPTION_KEY,keysJson:saved.EVIDENCE_KEYRING,activeId:saved.EVIDENCE_ACTIVE_KEY_ID});
    if(!keys||typeof saved.MFA_ENCRYPTION_KEY!=='string')throw Error('Backup keys missing');
    const report=await verifyRecoveredDatabase(target,keys);
    const mfaKey=readMfaKey(saved.MFA_ENCRYPTION_KEY);
    try{
      const mfa=await verifyStoredTotpSecrets(target,mfaKey);
      console.log('PASS: isolated restore; migrations='+report.migrations+' evidence='+(report.evidence.assessment+report.evidence.padk)+' mfa='+mfa.factors+' pending='+mfa.enrollments);
    }finally{mfaKey.fill(0);}
    // Reconstruct the intended runtime ACL on the isolated target, with a new
    // temporary runtime account rather than granting access to the live role.
    await target.query('REVOKE CREATE ON SCHEMA public FROM PUBLIC');
    await target.query('GRANT USAGE ON SCHEMA public TO '+runtimeRole);
    await target.query('GRANT SELECT,INSERT,UPDATE,DELETE ON ALL TABLES IN SCHEMA public TO '+runtimeRole);
    await target.query('REVOKE INSERT,UPDATE,DELETE ON schema_migrations FROM '+runtimeRole);
    await target.query('GRANT USAGE,SELECT ON ALL SEQUENCES IN SCHEMA public TO '+runtimeRole);
    await target.query('GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO '+runtimeRole);
    await admin.query('GRANT CONNECT ON DATABASE '+name+' TO '+runtimeRole);
    await verifyRuntime(superUrl,runtimeRole,runtimePassword,name,report.migrations);
    await target.end();target=null;
    // Create a second empty database that plays the role of the old active slot.
    // No operation may rename, overwrite, stop or connect to the real live DB.
    const layout=await recoveryLayout(admin,id);
    candidateOid=layout[name]?.oid;
    if(!candidateOid||Object.keys(layout).length!==1)throw Error('Unexpected candidate layout');
    await admin.query('CREATE DATABASE '+names.active+' OWNER '+role+' TEMPLATE template0');
    slotCreated=true;
    await admin.query('REVOKE ALL ON DATABASE '+names.active+' FROM PUBLIC');
    oldOid=(await recoveryLayout(admin,id))[names.active]?.oid;
    if(!oldOid)throw Error('Recovery slot identity unavailable');
    const oldSlot=new pg.Pool({connectionString:databaseUrl(superUrl,role,password,names.active).href,connectionTimeoutMillis:10000});
    try{
      await oldSlot.query('CREATE TABLE public.nr_recovery_marker (marker text NOT NULL)');
      await oldSlot.query("INSERT INTO public.nr_recovery_marker VALUES ('original-disposable-slot')");
    }finally{await oldSlot.end();}
    const session=await admin.connect();
    try{
      const args={candidateOid,oldOid};
      await swapRecoverySlots(session,id,{...args,direction:'activate',abort:true});
      await swapRecoverySlots(session,id,{...args,direction:'activate'});
      await verifyRuntime(superUrl,runtimeRole,runtimePassword,names.active,report.migrations);
      await swapRecoverySlots(session,id,{...args,direction:'rollback'});
      await verifyRuntime(superUrl,runtimeRole,runtimePassword,name,report.migrations);
      await assertRecoveryLayout(session,id,{[name]:candidateOid,[names.active]:oldOid});
    }finally{session.release();}
    const original=new pg.Pool({connectionString:databaseUrl(superUrl,role,password,names.active).href,connectionTimeoutMillis:10000});
    try{
      const {rows}=await original.query('SELECT marker FROM public.nr_recovery_marker');
      if(rows.length!==1||rows[0].marker!=='original-disposable-slot')throw Error('Original recovery slot changed');
    }finally{await original.end();}
    if(await liveDatabaseIdentity(admin)!==liveIdentity)throw Error('Live database identity changed');
    console.log('PASS: isolated runtime privileges, interrupted cutover, activation and rollback verified.');
  }
  }
}catch{console.error('Backup or recovery operation failed.');process.exitCode=1;}
finally{
  if(target)await target.end().catch(()=>{process.exitCode=1;});
  if(created)try{
    // After a failed swap, identify the two databases by generated names and
    // captured OIDs. Never clean up an unknown name, owner or database identity.
    const names=recoveryNames(recoveryId),layout=await recoveryLayout(admin,recoveryId);
    if(slotCreated){
      const allowed=new Set([candidateOid,oldOid]);
      if(!candidateOid||!oldOid||Object.values(layout).some(x=>!allowed.has(x.oid)))throw Error('Uncertain recovery cleanup identity');
    }else if(Object.keys(layout).some(x=>x!==name)||(candidateOid&&layout[name]?.oid!==candidateOid))throw Error('Uncertain recovery cleanup identity');
    for(const item of Object.keys(layout)){
      if(![names.candidate,names.active,names.previous].includes(item))throw Error('Invalid cleanup name');
      await admin.query('DROP DATABASE '+item);
    }
    created=false;
  }catch{console.error('Isolated recovery database cleanup failed.');process.exitCode=1;}
  if(!created){
    if(runtimeCreated)try{await admin.query('DROP ROLE '+runtimeRole);}catch{console.error('Isolated recovery runtime role cleanup failed.');process.exitCode=1;}
    if(roleCreated)try{await admin.query('DROP ROLE '+role);}catch{console.error('Isolated recovery role cleanup failed.');process.exitCode=1;}
  }
  if(admin){
    try{
      if(liveIdentity&&await liveDatabaseIdentity(admin)!==liveIdentity)throw Error('Live database identity changed');
      if(recoveryId&&!created){
        const n=recoveryNames(recoveryId);
        const layout=await recoveryLayout(admin,recoveryId);
        const roles=await admin.query('SELECT rolname FROM pg_roles WHERE rolname=ANY($1::text[])',[[n.owner,n.runtime]]);
        if(Object.keys(layout).length||roles.rowCount)throw Error('Recovery residue remains');
        console.log('PASS: recovery objects removed; live database identity preserved.');
      }
    }catch{console.error('Recovery final identity check failed.');process.exitCode=1;}
    await admin.end();
  }
}
