import assert from 'node:assert/strict';
import {test} from 'node:test';
import {validateGatewayConfig,validateGatewayIdentity} from '../src/gateway-config.js';

const lan={mode:'lan',origin:'https://nusariksa.example.test:8443',
  bindAddress:'192.168.10.20',clientNetworks:['192.168.10.0/24','10.20.30.4/32']};
const reject=value=>assert.throws(()=>validateGatewayConfig(value),/Invalid gateway configuration/);
test('local mode preserves existing standalone configuration and opens no network policy',()=>{
  assert.deepEqual(validateGatewayConfig({mode:'local'}),{mode:'local',origin:'http://localhost:3000',
    bindAddress:'127.0.0.1',port:3000,clientNetworks:[]});
  reject({mode:'local',bindAddress:'0.0.0.0'});
});
test('LAN mode requires explicit origin, private bind and bounded canonical client networks',()=>{
  assert.deepEqual(validateGatewayConfig(lan),{...lan,port:8443});
  assert.equal(validateGatewayConfig({...lan,origin:'https://192.168.10.20'}).port,443);
  assert.equal(validateGatewayConfig({...lan,bindAddress:'172.31.0.1'}).bindAddress,'172.31.0.1');
  for(const bindAddress of ['0.0.0.0','127.0.0.1','::','::1','8.8.8.8','169.254.1.1','172.32.0.1','192.168.01.20'])
    reject({...lan,bindAddress});
});
test('rejects insecure, ambiguous and conflicting origins',()=>{
  for(const origin of ['http://nusariksa.example.test','https://localhost','https://a.localhost',
    'https://nusariksa','https://nusariksa.example.test/','https://nusariksa.example.test/path',
    'https://user@nusariksa.example.test','https://nusariksa.example.test?x=1',
    'https://nusariksa.example.test#x','https://nusariksa.example.test:3000',
    'https://nusariksa.example.test:55432','https://nusariksa.example.test:80',
    'https://8.8.8.8','https://192.168.10.21','https://NusaRiksa.example.test',
    'https://[::1]','https://nusariksa.example.test:443'])
    reject({...lan,origin});
});
test('rejects broad, malformed, overlapping and non-private client network policies',()=>{
  for(const clientNetworks of [[],['0.0.0.0/0'],['10.0.0.0/7'],['172.0.0.0/8'],
    ['192.168.10.1/24'],['192.168.10.0/024'],['192.168.10.0/33'],['8.8.8.8/32'],
    ['127.0.0.0/8'],['192.168.10.0/24','192.168.10.1/32'],
    ['192.168.10.0/24','192.168.10.0/24'],new Array(17).fill('10.0.0.1/32'),
    '192.168.10.0/24'])
    reject({...lan,clientNetworks});
});
test('unknown fields and malformed identity fail closed without leaking certificate material',()=>{
  reject({...lan,unexpected:true});reject(null);reject({});reject({...lan,mode:'network'});
  assert.throws(()=>validateGatewayIdentity(lan,{certificate:'invalid certificate',privateKey:'invalid key'}),
    error=>error.message==='Invalid gateway configuration');
  assert.throws(()=>validateGatewayIdentity({mode:'local'}),/Invalid gateway configuration/);
});
