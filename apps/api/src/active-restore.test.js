import test from 'node:test';
import assert from 'node:assert/strict';
import {restoreLayout,recoveryDecision} from './active-restore.js';
import {recoveryNames} from './recovery-cutover.js';
const j={id:'a'.repeat(24),oldOid:'101',candidateOid:'102'},n=recoveryNames(j.id);
const row=(datname,oid,connectable=true,owner='nusariksa_owner')=>({datname,oid,connectable,owner});
test('active restore distinguishes original and committed layouts by OID',()=>{
  const original=[row('nusariksa','101'),row(n.candidate,'102')];
  const active=[row('nusariksa','102'),row(n.previous,'101',false)];
  assert.equal(restoreLayout(j,original),'original');
  assert.equal(restoreLayout(j,active),'activated');
  assert.equal(recoveryDecision('activated',false),'rollback');
  assert.equal(recoveryDecision('activated',true),'keep');
  assert.equal(recoveryDecision('original',false),'keep');
  assert.throws(()=>recoveryDecision('original',true));
});
test('active restore fails closed for wrong OIDs, ownership and connectability',()=>{
  for(const rows of [[row('nusariksa','999'),row(n.candidate,'102')],[row('nusariksa','102'),row(n.previous,'101')],[row('nusariksa','101'),row(n.candidate,'102',true,'postgres')],[row('nusariksa','101')]])assert.throws(()=>restoreLayout(j,rows));
});
