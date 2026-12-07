import test from 'node:test';
import assert from 'node:assert/strict';
import {recoveryNames,swapRecoverySlots,assertRecoveryLayout} from './recovery-cutover.js';
const id='a'.repeat(24),n=recoveryNames(id);
function fixture(){
  let data={[n.active]:'1',[n.candidate]:'2'},snapshot;
  const calls=[];
  return {calls,get data(){return data;},async query(sql,args){
    calls.push(sql);
    if(sql==='BEGIN')snapshot={...data};
    if(sql==='ROLLBACK')data={...snapshot};
    if(sql.startsWith('SELECT current_database'))return {rows:[{db:'postgres'}]};
    if(sql.startsWith('SELECT d.datname'))return {rows:Object.entries(data).filter(([name])=>args[0].includes(name)).map(([datname,oid])=>({datname,oid,owner:n.owner,connectable:true}))};
    const m=sql.match(/^ALTER DATABASE (\w+) RENAME TO (\w+)$/);
    if(m){assert.ok(data[m[1]]);assert.equal(data[m[2]],undefined);data[m[2]]=data[m[1]];delete data[m[1]];}
    return {rows:[]};
  }};
}
test('isolated recovery swap abort, activate and rollback preserve both database identities',async()=>{
  const db=fixture(),args={candidateOid:'2',oldOid:'1'};
  await swapRecoverySlots(db,id,{...args,direction:'activate',abort:true});
  assert.deepEqual(db.data,{[n.active]:'1',[n.candidate]:'2'});
  await swapRecoverySlots(db,id,{...args,direction:'activate'});
  assert.deepEqual(db.data,{[n.active]:'2',[n.previous]:'1'});
  await swapRecoverySlots(db,id,{...args,direction:'rollback'});
  assert.deepEqual(db.data,{[n.active]:'1',[n.candidate]:'2'});
});
test('recovery cutover refuses live names and unexpected OIDs before any rename',async()=>{
  const db=fixture();
  assert.throws(()=>recoveryNames('nusariksa'));
  await assert.rejects(swapRecoverySlots(db,'nusariksa',{candidateOid:'2',oldOid:'1',direction:'activate'}));
  await assert.rejects(swapRecoverySlots(db,id,{candidateOid:'3',oldOid:'1',direction:'activate'}));
  assert.ok(!db.calls.some(x=>x.startsWith('ALTER DATABASE')));
  await assert.rejects(assertRecoveryLayout(db,id,{[n.active]:'1'}));
});
