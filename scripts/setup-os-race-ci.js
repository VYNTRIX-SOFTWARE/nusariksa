// Separate processes and a dedicated synthetic database. No setup listener.
import assert from 'node:assert/strict';
import {fork} from 'node:child_process';
import {once} from 'node:events';
import {fileURLToPath} from 'node:url';
import {createPool} from '../apps/api/src/database.js';
import {runMigrations} from '../apps/api/src/migrations.js';
import {bootstrapWithSetupAuthorization} from '../apps/api/src/bootstrap.js';
import {issueSetupAuthorization} from '../apps/api/src/setup-authorization.js';

if(process.env.GITHUB_ACTIONS!=='true'||process.env.RUNNER_ENVIRONMENT!=='github-hosted'||process.env.NR_SETUP_CI!=='1')
  throw new Error('Disposable setup OS fixture required');
const url=new URL(process.env.DATABASE_URL);
if(url.protocol!=='postgresql:'||url.hostname!=='127.0.0.1'||url.port!=='5432'||
  url.pathname!=='/nusariksa_setup_os_ci'||url.search||url.hash)
  throw new Error('Unexpected OS race fixture database');
const pool=createPool();
const setup={institutionName:'BPR OS Race CI',institutionKind:'BPR',
  email:'os-race@example.test',password:'Synthetic-os-race-fixture-2026'};
const timeout=()=>AbortSignal.timeout(15000);
async function send(message){
  await new Promise((resolve,reject)=>process.send(message,error=>error?reject(error):resolve()));
}
async function worker(){
  const id=process.argv[3];
  assert.ok(['a','b'].includes(id)&&process.connected);
  const authorization=issueSetupAuthorization();
  const gate=once(process,'message',{signal:timeout()});
  await send({kind:'ready',pid:process.pid});
  const [message]=await gate;
  assert.deepEqual(message,{kind:'start'});
  const candidate={...setup,email:id+'@example.test'};
  let result;
  try{
    const created=await bootstrapWithSetupAuthorization(pool,candidate,authorization,authorization.code);
    await assert.rejects(bootstrapWithSetupAuthorization(pool,candidate,authorization,authorization.code),e=>e.code==='CLOSED');
    result={kind:'result',outcome:'committed',userId:created.userId,email:created.email,replayDenied:true};
  }catch(error){
    if(!/already been completed or database is not empty/.test(error.message))throw error;
    result={kind:'result',outcome:'denied-existing'};
  }
  await pool.end();
  await send(result);
  process.disconnect();
}
async function parent(){
  const children=[];
  try{
    await runMigrations(pool);
    const counts=async()=> (await pool.query('SELECT (SELECT count(*)::int FROM institutions) AS institutions, (SELECT count(*)::int FROM users) AS users, (SELECT count(*)::int FROM role_change_events) AS events')).rows[0];
    assert.deepEqual(await counts(),{institutions:0,users:0,events:0});
    for(const id of ['a','b']){
      const child=fork(fileURLToPath(import.meta.url),['--worker',id],{stdio:['ignore','ignore','ignore','ipc']});
      children.push({child,ready:once(child,'message',{signal:timeout()}),
        exit:once(child,'exit',{signal:AbortSignal.timeout(30000)})});
    }
    const ready=await Promise.all(children.map(c=>c.ready));
    assert.ok(ready.every(([m],i)=>m.kind==='ready'&&m.pid===children[i].child.pid&&m.pid!==process.pid));
    assert.notEqual(ready[0][0].pid,ready[1][0].pid);
    const results=children.map(c=>once(c.child,'message',{signal:timeout()}));
    for(const {child} of children)child.send({kind:'start'});
    const messages=(await Promise.all(results)).map(([m])=>m);
    const exits=await Promise.all(children.map(c=>c.exit));
    assert.deepEqual(exits,[[0,null],[0,null]]);
    assert.ok(messages.every(m=>m.kind==='result'));
    const wins=messages.filter(m=>m.outcome==='committed');
    assert.equal(wins.length,1);
    assert.equal(messages.filter(m=>m.outcome==='denied-existing').length,1);
    assert.equal(wins[0].replayDenied,true);
    assert.deepEqual(await counts(),{institutions:1,users:1,events:1});
    const roles=await pool.query('SELECT user_id,role,assigned_by FROM user_roles');
    assert.deepEqual(roles.rows,[{user_id:wins[0].userId,role:'SUPER_ADMIN',assigned_by:wins[0].userId}]);
    const fresh=issueSetupAuthorization();
    await assert.rejects(bootstrapWithSetupAuthorization(pool,setup,fresh,fresh.code),/already been completed or database is not empty/);
    console.log('PASS: two separate OS processes, one committed initial administrator, replay and fresh authorization denied after bootstrap.');
  }finally{
    for(const {child} of children)if(child.exitCode===null&&!child.killed)child.kill();
    await pool.end();
  }
}
if(process.argv[2]==='--worker')await worker();
else{
  assert.equal(process.argv.length,2);
  await parent();
}
