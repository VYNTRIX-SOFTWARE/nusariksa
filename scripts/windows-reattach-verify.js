import {validDbPort,validLocalOrigin} from '../apps/api/src/windows-ports.js';
// Read-only verification before application service registration.
import {readFile} from 'node:fs/promises';
import {parseEnv} from 'node:util';
import pg from 'pg';
import {configureEvidenceKeys} from '../apps/api/src/evidence-keyring.js';
import {verifyRecoveredDatabase} from '../apps/api/src/recovery-verification.js';
import {readMfaKey,verifyStoredTotpSecrets} from '../apps/api/src/totp-mfa.js';
import {inspectReleaseDatabase} from '../apps/api/src/runtime-readiness.js';
let owner,runtime,mfa,keys;
function connection(raw,actor){
  const u=new URL(raw);
  if(u.protocol!=='postgresql:'||u.hostname!=='127.0.0.1'||!validDbPort(u.port)||u.username!==actor||u.pathname!=='/nusariksa'||u.search||u.hash||!/^[0-9a-f]{64}$/.test(u.password))throw Error('Invalid retained connection');
  return u.href;
}
try{
  if(process.platform!=='win32'||process.argv.length!==4)throw Error('Invalid retained inspection');
  const provision=parseEnv(await readFile(process.argv[2],'utf8'));
  const env=parseEnv(await readFile(process.argv[3],'utf8'));
  const ownerUrl=connection(provision.NR_OWNER_URL,'nusariksa_owner'),runtimeUrl=connection(provision.NR_RUNTIME_URL,'nusariksa_app');
  if(env.DATABASE_URL!==runtimeUrl||!validLocalOrigin(env.APP_ORIGIN,env.PORT)||new URL(ownerUrl).port!==new URL(runtimeUrl).port)throw Error('Unexpected retained configuration');
  keys=configureEvidenceKeys({legacyKey:env.EVIDENCE_ENCRYPTION_KEY,keysJson:env.EVIDENCE_KEYRING,activeId:env.EVIDENCE_ACTIVE_KEY_ID});
  if(!keys)throw Error('Missing evidence keys');
  mfa=readMfaKey(env.MFA_ENCRYPTION_KEY);
  owner=new pg.Pool({connectionString:ownerUrl,connectionTimeoutMillis:10000});
  runtime=new pg.Pool({connectionString:runtimeUrl,connectionTimeoutMillis:10000});
  const {rows}=await owner.query("SELECT current_database() AS db,current_user AS actor,pg_get_userbyid(datdba) AS owner FROM pg_database WHERE datname=current_database()");
  if(rows.length!==1||rows[0].db!=='nusariksa'||rows[0].actor!=='nusariksa_owner'||rows[0].owner!=='nusariksa_owner')throw Error('Retained identity mismatch');
  const report=await verifyRecoveredDatabase(owner,keys);
  await verifyStoredTotpSecrets(owner,mfa);
  const readiness=await inspectReleaseDatabase(runtime);
  const acl=(await runtime.query("SELECT rolsuper,rolcreatedb,rolcreaterole,rolreplication,rolbypassrls,has_schema_privilege(current_user,'public','CREATE') AS ddl,has_table_privilege(current_user,'schema_migrations','INSERT') AS mi,has_table_privilege(current_user,'schema_migrations','UPDATE') AS mu,has_table_privilege(current_user,'schema_migrations','DELETE') AS md FROM pg_roles WHERE rolname=current_user")).rows;
  if(readiness.migrations!==report.migrations||acl.length!==1||Object.values(acl[0]).some(Boolean))throw Error('Unsafe retained runtime');
  await runtime.query('SELECT count(*) FROM users');
  console.log('PASS: retained schema, evidence, MFA and runtime access verified.');
}catch{console.error('Retained database compatibility verification failed.');process.exitCode=1;}
finally{
  if(mfa)mfa.fill(0);
  if(Buffer.isBuffer(keys))keys.fill(0);
  else if(keys?.keys){for(const key of Object.values(keys.keys))key.fill(0);if(keys.legacyKey)keys.legacyKey.fill(0);}
  for(const pool of [runtime,owner])if(pool)await pool.end();
}
