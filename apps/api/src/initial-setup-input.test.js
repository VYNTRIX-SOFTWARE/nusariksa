import test from 'node:test';
import assert from 'node:assert/strict';
import {parseInitialSetupInput} from './initial-setup-input.js';
const code='a'.repeat(64);
const fixture={institutionName:'BPR Uji',institutionKind:'BPR',email:'admin@example.test',
  password:'Password-baru-unik',confirmation:'Password-baru-unik',code};
const encode=v=>Buffer.from(JSON.stringify(v)).toString('base64');
test('initial setup pipe requires the unique local activation code and a different confirmed password',()=>{
  const result=parseInitialSetupInput(encode(fixture),code);
  assert.equal(result.password,fixture.password);
  assert.equal(result.email,fixture.email);
  assert.equal(Object.hasOwn(result,'code'),false);
  for(const value of [
    {...fixture,code:'b'.repeat(64)},
    {...fixture,password:code,confirmation:code},
    {...fixture,confirmation:'different'},
    {...fixture,password:'123',confirmation:'123'},
    {...fixture,extra:'not allowed'},
  ])assert.throws(()=>parseInitialSetupInput(encode(value),code));
  assert.throws(()=>parseInitialSetupInput('!invalid!',code));
});
