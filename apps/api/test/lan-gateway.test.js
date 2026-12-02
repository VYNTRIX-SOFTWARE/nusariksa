import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createGatewayRequestPolicy,createLanGateway} from '../src/lan-gateway.js';

const config={mode:'lan',origin:'https://nusariksa.example.test:8443',
  bindAddress:'192.168.10.20',clientNetworks:['192.168.10.0/24','10.20.30.40/32']};
const host='nusariksa.example.test:8443';
function request(overrides={}){
  return {method:'GET',url:'/ready',socket:{encrypted:true,localAddress:config.bindAddress,
    remoteAddress:'192.168.10.30'},headers:{host},rawHeaders:['Host',host],...overrides};
}
const allow=createGatewayRequestPolicy(config);
test('gateway requires TLS on the selected local address and actual peer in the configured subnet',()=>{
  assert.equal(allow(request()),true);
  for(const remoteAddress of ['192.168.11.30','127.0.0.1','8.8.8.8','::ffff:192.168.10.30',undefined]){
    assert.equal(allow(request({socket:{encrypted:true,localAddress:config.bindAddress,remoteAddress}})),false);
  }
  assert.equal(allow(request({socket:{encrypted:false,localAddress:config.bindAddress,remoteAddress:'192.168.10.30'}})),false);
  assert.equal(allow(request({socket:{encrypted:true,localAddress:'192.168.10.21',remoteAddress:'192.168.10.30'}})),false);
  assert.equal(allow(request({socket:{encrypted:true,localAddress:config.bindAddress,remoteAddress:'10.20.30.40'}})),true);
});
test('gateway rejects untrusted proxy headers and ambiguous authority or request target',()=>{
  for(const name of ['forwarded','x-forwarded-for','x-forwarded-host','x-forwarded-proto','x-forwarded-port','x-real-ip','via'])
    assert.equal(allow(request({headers:{host,[name]:'untrusted'}})),false);
  assert.equal(allow(request({headers:{host:'other.example.test'}})),false);
  assert.equal(allow(request({rawHeaders:['Host',host,'HOST',host]})),false);
  assert.equal(allow(request({rawHeaders:[]})),false);
  for(const url of ['https://nusariksa.example.test:8443/ready','//other.example.test/','/bad\\path','/bad path','*'])
    assert.equal(allow(request({url})),false);
  for(const method of ['CONNECT','TRACE','OPTIONS'])
    assert.equal(allow(request({method})),false);
});
test('gateway requires canonical origin on writes and preserves same-origin requests',()=>{
  for(const method of ['POST','PUT','PATCH','DELETE']){
    assert.equal(allow(request({method,headers:{host,origin:config.origin}})),true);
    assert.equal(allow(request({method})),false);
    assert.equal(allow(request({method,headers:{host,origin:'http://localhost:3000'}})),false);
    assert.equal(allow(request({method,headers:{host,origin:config.origin,'sec-fetch-site':'cross-site'}})),false);
  }
});
test('gateway construction rejects local mode and invalid identity before binding',()=>{
  assert.throws(()=>createLanGateway({config:{mode:'local'}}),/LAN mode required/);
  assert.throws(()=>createLanGateway({config,identity:{certificate:'invalid',privateKey:'invalid'}}),/Invalid gateway configuration/);
});
