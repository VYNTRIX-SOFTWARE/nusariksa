import test from 'node:test';
import assert from 'node:assert/strict';
import {parseEnv} from 'node:util';
import {buildPortableEnvironment,environmentHash,choosePortableEnvironment} from './portable-restore-config.js';
const url='postgresql://nusariksa_app:'+ 'a'.repeat(64)+'@127.0.0.1:55432/nusariksa';
const target={DATABASE_URL:url,APP_ORIGIN:'http://localhost:3000',PORT:'3000'};
const source={DATABASE_URL:'source-secret',APP_ORIGIN:'https://old.example.test',EVIDENCE_KEYRING:JSON.stringify({v1:'b'.repeat(64)}),EVIDENCE_ACTIVE_KEY_ID:'v1',MFA_ENCRYPTION_KEY:Buffer.alloc(32,7).toString('base64'),NODE_OPTIONS:'malicious',EVIDENCE_ENCRYPTION_KEY:'c'.repeat(64)};
test('portable recovery transfers keys only and keeps destination identity',()=>{
  const out=parseEnv(buildPortableEnvironment(target,source,url));
  assert.equal(out.DATABASE_URL,url);
  assert.equal(out.APP_ORIGIN,target.APP_ORIGIN);
  assert.equal(out.PORT,'3000');
  assert.equal(out.EVIDENCE_KEYRING,source.EVIDENCE_KEYRING);
  assert.equal(out.MFA_ENCRYPTION_KEY,source.MFA_ENCRYPTION_KEY);
  assert.equal(out.EVIDENCE_ENCRYPTION_KEY,source.EVIDENCE_ENCRYPTION_KEY);
  assert.equal(out.NODE_OPTIONS,undefined);
});
test('portable recovery rejects unknown destination settings and invalid keys',()=>{
  assert.throws(()=>buildPortableEnvironment({...target,NODE_OPTIONS:'x'},source,url));
  assert.throws(()=>buildPortableEnvironment(target,{...source,EVIDENCE_ACTIVE_KEY_ID:'missing'},url));
  assert.throws(()=>buildPortableEnvironment(target,{...source,MFA_ENCRYPTION_KEY:'bad'},url));
});
test('portable journal selects original or committed keys and rejects unexpected state',()=>{
  const original=Buffer.from('original'),replacement=Buffer.from('replacement'),unknown=Buffer.from('unknown');
  const meta={originalHash:environmentHash(original),replacementHash:environmentHash(replacement)};
  assert.equal(choosePortableEnvironment(meta,original,replacement,false),original);
  assert.equal(choosePortableEnvironment(meta,original,replacement,true),replacement);
  assert.equal(choosePortableEnvironment(meta,replacement,null,true),replacement);
  for(const args of [[replacement,null,false],[original,null,true],[unknown,replacement,true],[original,unknown,true]])assert.throws(()=>choosePortableEnvironment(meta,...args));
});

test('portable recovery retains alternate destination ports',()=>{
 const alternate=url.replace(':55432/',':55433/');
 const out=parseEnv(buildPortableEnvironment({...target,DATABASE_URL:alternate,PORT:'3001',APP_ORIGIN:'http://localhost:3001'},source,alternate));
 assert.equal(out.DATABASE_URL,alternate);assert.equal(out.PORT,'3001');assert.equal(out.APP_ORIGIN,'http://localhost:3001');
});
