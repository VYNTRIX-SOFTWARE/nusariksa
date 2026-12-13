import test from 'node:test';
import assert from 'node:assert/strict';
import {isolateWindowsEnvironment} from './windows-service-environment.js';
const config={
 DATABASE_URL:'postgresql://nusariksa_app:'+'a'.repeat(64)+'@127.0.0.1:55432/nusariksa',
 PORT:'3000',APP_ORIGIN:'http://localhost:3000',
 EVIDENCE_KEYRING:JSON.stringify({v1:'b'.repeat(64)}),EVIDENCE_ACTIVE_KEY_ID:'v1',MFA_ENCRYPTION_KEY:Buffer.alloc(32,1).toString('base64')
};
const text=Object.entries(config).map(([k,v])=>k+"='"+v+"'").join('\n');
test('Windows protected settings override inherited application and PG variables without touching unrelated environment',()=>{
 const inherited={DATABASE_URL:'postgresql://other.invalid/db',PORT:'9999',APP_ORIGIN:'https://other.invalid',EVIDENCE_ENCRYPTION_KEY:'wrong',EVIDENCE_KEYRING:'wrong',MFA_ENCRYPTION_KEY:'wrong',PGHOST:'other.invalid',PGSSLMODE:'require',pguser:'other',OTHER_APP:'unchanged'};
 const result=isolateWindowsEnvironment(text,inherited);
 assert.deepEqual({...result},config);
 assert.deepEqual(inherited,{OTHER_APP:'unchanged',...config});
});
test('Windows service never uses inherited credentials when protected configuration is incomplete',()=>{
 const inherited={DATABASE_URL:config.DATABASE_URL,PORT:'1234'};
 const before={...inherited};
 for(const malformed of [text.replace(/^DATABASE_URL=.*\n/,''),text+'\nNODE_OPTIONS=--require=unexpected',text.replace('127.0.0.1','other.invalid'),text.replace("PORT='3000'","PORT='1234'")]){
   assert.throws(()=>isolateWindowsEnvironment(malformed,inherited),/Invalid protected application environment/);
   assert.deepEqual(inherited,before);
 }
});

test('alternate installed ports remain isolated and origin must match',()=>{
 const alternate=text.replace(':55432/',':55433/').replaceAll('3000','3001');
 const result=isolateWindowsEnvironment(alternate,{});
 assert.equal(result.PORT,'3001');
 assert.equal(result.APP_ORIGIN,'http://localhost:3001');
 assert.throws(()=>isolateWindowsEnvironment(alternate.replace('localhost:3001','localhost:3002'),{}));
 assert.throws(()=>isolateWindowsEnvironment(alternate.replace(':55433/',':55532/'),{}));
});
