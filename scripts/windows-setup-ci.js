import {validDbPort} from '../apps/api/src/windows-ports.js';
// Synthetic administrator in a disposable installed CI database only.
import assert from 'node:assert/strict';
import {createPool} from '../apps/api/src/database.js';
import {inspectReleaseDatabase} from '../apps/api/src/runtime-readiness.js';
import {bootstrapWithSetupAuthorization} from '../apps/api/src/bootstrap.js';
import {issueSetupAuthorization} from '../apps/api/src/setup-authorization.js';

if(process.platform!=='win32'||process.env.GITHUB_ACTIONS!=='true'||process.env.RUNNER_ENVIRONMENT!=='github-hosted'||process.env.NR_SETUP_CI!=='1')
  throw new Error('Hosted Windows setup fixture required');
const u=new URL(process.env.NR_OWNER_URL);
if(u.protocol!=='postgresql:'||u.hostname!=='127.0.0.1'||!validDbPort(u.port)||
  u.username!=='nusariksa_owner'||u.pathname!=='/nusariksa'||u.search||u.hash||!/^[a-f0-9]{64}$/.test(u.password))
  throw new Error('Dedicated fixture owner required');
const pool=createPool(u.href);
try{
  await inspectReleaseDatabase(pool);
  const auth=issueSetupAuthorization();
  const setup={institutionName:'BPR Synthetic Windows CI',institutionKind:'BPR',
    email:'windows-setup-ci@example.test',password:'Windows-setup-fixture-only-2026'};
  const result=await bootstrapWithSetupAuthorization(pool,setup,auth,auth.code);
  await assert.rejects(bootstrapWithSetupAuthorization(pool,setup,auth,auth.code),e=>e.code==='CLOSED');
  const roles=await pool.query('SELECT user_id,role FROM user_roles');
  assert.deepEqual(roles.rows,[{user_id:result.userId,role:'SUPER_ADMIN'}]);
  console.log('PASS: installed database bootstrap with one-time authorization and replay rejection.');
}finally{await pool.end();}
