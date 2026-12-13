import {validDbPort} from '../apps/api/src/windows-ports.js';
// Hosted Windows acceptance fixture only. Simulates durable interrupted states
// using the real installed service and database; not a power-loss test.
import {readFile} from 'node:fs/promises';
import {parseEnv} from 'node:util';
import {join} from 'node:path';
import pg from 'pg';
import {recoveryNames} from '../apps/api/src/recovery-cutover.js';
if(process.platform!=='win32'||process.env.GITHUB_ACTIONS!=='true'||process.env.RUNNER_ENVIRONMENT!=='github-hosted'||process.argv.length!==5)throw Error('Hosted fixture only');
const [provision,journal,phase]=process.argv.slice(2);
if(!['mark','postcommit','fresh','rollback'].includes(phase))throw Error('Invalid fixture phase');
const j=JSON.parse(await readFile(join(journal,'prepared.json'),'utf8'));
const n=recoveryNames(j.id);
if(!/^[0-9]+$/.test(j.oldOid)||!/^[0-9]+$/.test(j.candidateOid)||j.oldOid===j.candidateOid)throw Error('Invalid fixture OIDs');
const env=parseEnv(await readFile(provision,'utf8'));
function checked(value,actor,database){
  const u=new URL(value);
  if(u.protocol!=='postgresql:'||u.hostname!=='127.0.0.1'||!validDbPort(u.port)||u.username!==actor||u.pathname!=='/'+database||u.search||u.hash||!/^[0-9a-f]{64}$/.test(u.password))throw Error('Invalid fixture connection');
  return u.href;
}
const admin=new pg.Pool({connectionString:checked(env.NR_SUPER_URL,'postgres','postgres'),connectionTimeoutMillis:10000});
const live=new pg.Pool({connectionString:checked(env.NR_OWNER_URL,'nusariksa_owner','nusariksa'),connectionTimeoutMillis:10000});
try{
  const rows=(await admin.query("SELECT d.datname,d.oid::text AS oid,d.datallowconn AS connectable,r.rolname AS owner FROM pg_database d JOIN pg_roles r ON r.oid=d.datdba WHERE d.datname=ANY($1::text[])",[['nusariksa',n.candidate,n.previous]])).rows;
  const by=Object.fromEntries(rows.map(x=>[x.datname,x]));
  const isRollback=phase==='rollback';
  const other=isRollback?n.candidate:n.previous;
  if(rows.length!==2||rows.some(x=>x.owner!=='nusariksa_owner')||by.nusariksa?.oid!==(isRollback?j.oldOid:j.candidateOid)||by.nusariksa.connectable!==true||by[other]?.oid!==(isRollback?j.candidateOid:j.oldOid)||by[other].connectable!==isRollback)throw Error('Unexpected recovered database identity');
  if(phase==='mark'){
    const result=await live.query("UPDATE institutions SET name='Recovery Fixture BPR postcommit' WHERE name='Recovery Fixture BPR'");
    if(result.rowCount!==1)throw Error('Fixture marker update failed');
  }
  const expected=phase==='fresh'?'Recovery Fixture BPR':'Recovery Fixture BPR postcommit';
  const result=await live.query("SELECT name FROM institutions WHERE name IN ('Recovery Fixture BPR','Recovery Fixture BPR postcommit')");
  if(result.rowCount!==1||result.rows[0].name!==expected)throw Error('Recovery marker mismatch');
  console.log('PASS: active restore fault state '+phase+'; exact OIDs and data verified.');
}finally{await live.end();await admin.end();}
