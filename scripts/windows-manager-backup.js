import {spawn} from 'node:child_process';
import {join} from 'node:path';
import {randomBytes} from 'node:crypto';
import {readFile} from 'node:fs/promises';
import {parseEnv} from 'node:util';
import pg from 'pg';
import {configureEvidenceKeys} from '../apps/api/src/evidence-keyring.js';
import {verifyRecoveredDatabase} from '../apps/api/src/recovery-verification.js';
import {readMfaKey,verifyStoredTotpSecrets} from '../apps/api/src/totp-mfa.js';

const [operation,directory,pgBin,provisionFile]=process.argv.slice(2);
function connection(raw,user,database){
  const u=new URL(raw);
  if(u.protocol!=='postgresql:'||u.hostname!=='127.0.0.1'||u.port!=='55432'||u.username!==user||
    u.pathname!=='/'+database||u.search||u.hash||!/^[0-9a-f]{64}$/.test(u.password))throw Error('Invalid connection');
  return u;
}
function run(tool,args,u,database){
  return new Promise((resolve,reject)=>{
    const child=spawn(join(pgBin,tool+'.exe'),args,{windowsHide:true,stdio:'ignore',
      env:{SystemRoot:process.env.SystemRoot,PATH:pgBin,PGHOST:'127.0.0.1',PGPORT:'55432',
        PGUSER:u.username,PGPASSWORD:u.password,PGDATABASE:database,PGCONNECT_TIMEOUT:'10',PGSSLMODE:'disable'}});
    child.once('error',reject);child.once('close',code=>code===0?resolve():reject(Error('PostgreSQL command failed')));
  });
}
let admin,target,created=false,roleCreated=false,name,role;
try{
  if(process.platform!=='win32'||process.argv.length!==6||!['backup','rehearse'].includes(operation)||!directory||!pgBin||!provisionFile)throw Error('Invalid operation');
  const current=parseEnv(await readFile(provisionFile,'utf8'));
  const owner=connection(current.NR_OWNER_URL,'nusariksa_owner','nusariksa');
  const superUrl=connection(current.NR_SUPER_URL,'postgres','postgres');
  admin=new pg.Pool({connectionString:superUrl.href,connectionTimeoutMillis:10000});
  const identity=(await admin.query("SELECT current_database() AS db, inet_server_addr()::text AS host, inet_server_port() AS port, current_setting('server_version_num')::int AS version")).rows[0];
  if(identity.db!=='postgres'||identity.host!=='127.0.0.1/32'&&identity.host!=='127.0.0.1'||identity.port!==55432||identity.version<170000||identity.version>=180000)throw Error('Invalid cluster');
  if(operation==='backup'){
    await run('pg_dump',['--format=custom','--file='+join(directory,'database.dump')],owner,'nusariksa');
    console.log('PASS: logical backup created.');
  }else{
    // Restore only a generated, new database; never use --clean or --create.
    const id=randomBytes(12).toString('hex'),password=randomBytes(32).toString('hex');
    name='nusariksa_recovery_'+id;role='nr_recovery_'+id;
    // The archive is restored as a new non-superuser with no rights to the live database.
    await admin.query("CREATE ROLE "+role+" LOGIN NOINHERIT NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS PASSWORD '"+password+"'");
    roleCreated=true;
    await admin.query('CREATE DATABASE '+name+' OWNER '+role+' TEMPLATE template0');
    created=true;
    await admin.query('REVOKE CONNECT ON DATABASE '+name+' FROM PUBLIC');
    const u=new URL(superUrl);u.pathname='/'+name;u.username=role;u.password=password;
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
  }
}catch{console.error('Backup or isolated restore failed.');process.exitCode=1;}
finally{
  if(target)await target.end().catch(()=>{process.exitCode=1;});
  if(created)try{await admin.query('DROP DATABASE '+name);created=false;}catch{console.error('Isolated recovery database cleanup failed.');process.exitCode=1;}
  if(roleCreated&&!created)try{await admin.query('DROP ROLE '+role);}catch{console.error('Isolated recovery role cleanup failed.');process.exitCode=1;}
  if(admin)await admin.end();
}
