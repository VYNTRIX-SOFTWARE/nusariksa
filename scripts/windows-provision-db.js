import {validDbPort} from '../apps/api/src/windows-ports.js';
import pg from 'pg';
import {runMigrations} from '../apps/api/src/migrations.js';
import {inspectReleaseDatabase} from '../apps/api/src/runtime-readiness.js';

// Only a newly initialized, dedicated loopback cluster is accepted.
function connection(value,user,db){
  const u=new URL(value);
  if(u.protocol!=='postgresql:'||u.hostname!=='127.0.0.1'||!validDbPort(u.port)
    ||u.username!==user||u.pathname!=='/'+db||u.search||u.hash
    ||!/^[0-9a-f]{64}$/.test(u.password))throw new Error('Invalid provisioning connection');
  return u;
}
let admin,owner,runtime;
let stage='validate-connections';
try{
  const superUrl=connection(process.env.NR_SUPER_URL,'postgres','postgres');
  const ownerUrl=connection(process.env.NR_OWNER_URL,'nusariksa_owner','nusariksa');
  const appUrl=connection(process.env.NR_RUNTIME_URL,'nusariksa_app','nusariksa');
  if(new Set([superUrl.port,ownerUrl.port,appUrl.port]).size!==1)throw new Error('Dedicated cluster ports differ');
  if(new Set([superUrl.password,ownerUrl.password,appUrl.password]).size!==3)throw new Error('Credentials must differ');
  stage='connect-cluster';
  admin=new pg.Pool({connectionString:superUrl.href});
  const version=await admin.query("SELECT current_setting('server_version_num')::int AS version");
  if(version.rows[0].version<170000||version.rows[0].version>=180000)throw new Error('PostgreSQL 17 required');
  const existing=await admin.query("SELECT datname FROM pg_database WHERE datname NOT IN ('postgres','template0','template1')");
  if(existing.rowCount!==0)throw new Error('Database cluster is not empty');
  const roles=await admin.query("SELECT rolname FROM pg_roles WHERE rolname IN ('nusariksa_owner','nusariksa_app')");
  if(roles.rowCount!==0)throw new Error('Existing roles');
  // Both passwords were constrained to hex above; no SQL metacharacters.
  stage='create-roles';
  await admin.query("CREATE ROLE nusariksa_owner LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD '"+ownerUrl.password+"'");
  await admin.query("CREATE ROLE nusariksa_app LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION PASSWORD '"+appUrl.password+"'");
  stage='create-database';
  await admin.query('CREATE DATABASE nusariksa OWNER nusariksa_owner');
  await admin.query('REVOKE CONNECT ON DATABASE nusariksa FROM PUBLIC');
  await admin.query('GRANT CONNECT ON DATABASE nusariksa TO nusariksa_app');
  owner=new pg.Pool({connectionString:ownerUrl.href});
  stage='migrate';
  await runMigrations(owner);
  stage='grant-runtime';
  await owner.query('REVOKE CREATE ON SCHEMA public FROM PUBLIC');
  await owner.query('GRANT USAGE ON SCHEMA public TO nusariksa_app');
  await owner.query('GRANT SELECT,INSERT,UPDATE,DELETE ON ALL TABLES IN SCHEMA public TO nusariksa_app');
  await owner.query('REVOKE INSERT,UPDATE,DELETE ON schema_migrations FROM nusariksa_app');
  await owner.query('GRANT USAGE,SELECT ON ALL SEQUENCES IN SCHEMA public TO nusariksa_app');
  await owner.query('GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO nusariksa_app');
  stage='verify-runtime';
  runtime=new pg.Pool({connectionString:appUrl.href});
  const result=await inspectReleaseDatabase(runtime);
  const privileges=await runtime.query("SELECT rolsuper,rolcreatedb,rolcreaterole,has_schema_privilege(current_user,'public','CREATE') AS ddl,has_table_privilege(current_user,'schema_migrations','UPDATE') AS migration_write FROM pg_roles WHERE rolname=current_user");
  if(Object.values(privileges.rows[0]).some(Boolean))throw new Error('Runtime privileges unsafe');
  console.log(JSON.stringify({status:'PASS',...result}));
}catch(error){
  const code=typeof error?.code==='string'&&/^[A-Z0-9]{5}$/.test(error.code)?error.code:'UNKNOWN';
  console.log(JSON.stringify({status:'FAIL',stage,code}));
  process.exitCode=1;
}finally{
  for(const pool of [runtime,owner,admin])if(pool)await pool.end();
}
