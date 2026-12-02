// Disposable CI database only. Never run against an institution database.
import assert from 'node:assert/strict';
import {createPool} from '../apps/api/src/database.js';
import {runMigrations} from '../apps/api/src/migrations.js';
import {bootstrapWithSetupAuthorization} from '../apps/api/src/bootstrap.js';
import {issueSetupAuthorization} from '../apps/api/src/setup-authorization.js';
import {verifyPassword} from '../apps/api/src/passwords.js';

if(process.env.GITHUB_ACTIONS!=='true'||process.env.NR_SETUP_CI!=='1')
  throw new Error('Dedicated CI fixture required');
const url=new URL(process.env.DATABASE_URL);
if(url.protocol!=='postgresql:'||url.hostname!=='127.0.0.1'||url.port!=='5432'
  ||url.pathname!=='/nusariksa_setup_ci'||url.search||url.hash)
  throw new Error('Unexpected CI fixture database');
const pools=[createPool(),createPool()];
const setup={institutionName:'BPR Synthetic Setup CI',institutionKind:'BPR',
  email:'first@example.test',password:'Synthetic-setup-test-only-2026'};
try {
  await runMigrations(pools[0]);
  const counts=async()=> (await pools[0].query(
    'SELECT (SELECT count(*)::int FROM institutions) AS institutions, '+
    '(SELECT count(*)::int FROM users) AS users, '+
    '(SELECT count(*)::int FROM role_change_events) AS events')).rows[0];
  assert.deepEqual(await counts(),{institutions:0,users:0,events:0});
  // Independently issued authorization and independent pools model two callers.
  const tokens=[issueSetupAuthorization(),issueSetupAuthorization()];
  await assert.rejects(bootstrapWithSetupAuthorization(pools[0],
    {...setup,password:'short'},tokens[0],tokens[0].code),/Invalid initial setup/);
  assert.deepEqual(await counts(),{institutions:0,users:0,events:0});
  const result=await Promise.allSettled(tokens.map((auth,i)=>
    bootstrapWithSetupAuthorization(pools[i],
      {...setup,email:i===0?setup.email:'second@example.test'},auth,auth.code)));
  const wins=result.map((r,i)=>({r,i})).filter(x=>x.r.status==='fulfilled');
  const losses=result.filter(r=>r.status==='rejected');
  assert.equal(wins.length,1);
  assert.equal(losses.length,1);
  assert.match(losses[0].reason.message,/already been completed or database is not empty/);
  assert.deepEqual(await counts(),{institutions:1,users:1,events:1});
  const winner=wins[0];
  const account=(await pools[0].query(
    'SELECT id,email,password_hash,status FROM users')).rows[0];
  assert.equal(account.id,winner.r.value.userId);
  assert.equal(account.email,winner.r.value.email);
  assert.equal(account.status,'active');
  assert.equal(await verifyPassword(setup.password,account.password_hash),true);
  const roles=await pools[0].query('SELECT user_id,role,assigned_by FROM user_roles');
  assert.deepEqual(roles.rows,[{user_id:account.id,role:'SUPER_ADMIN',assigned_by:account.id}]);
  const audit=await pools[0].query('SELECT actor_user_id,target_user_id,role,action,source FROM role_change_events');
  assert.deepEqual(audit.rows,[{actor_user_id:account.id,target_user_id:account.id,role:'SUPER_ADMIN',action:'GRANT',source:'BOOTSTRAP'}]);
  const catalogs=await pools[0].query("SELECT count(*)::int AS total FROM control_catalogs WHERE origin='builtin'");
  assert.equal(catalogs.rows[0].total,2);
  await assert.rejects(bootstrapWithSetupAuthorization(pools[0],setup,
    tokens[winner.i],tokens[winner.i].code),e=>e.code==='CLOSED');
  const fresh=issueSetupAuthorization();
  await assert.rejects(bootstrapWithSetupAuthorization(pools[1],setup,fresh,fresh.code),
    /already been completed or database is not empty/);
  assert.deepEqual(await counts(),{institutions:1,users:1,events:1});
  console.log('PASS: isolated PostgreSQL bootstrap race; one committed administrator, rollback on invalid data, replay denied, independent authorization denied after setup.');
}finally{
  await Promise.all(pools.map(pool=>pool.end()));
}
