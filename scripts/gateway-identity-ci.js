// Read-only configuration/identity tests; no sockets, trust-store or firewall changes.
import assert from 'node:assert/strict';
import {spawnSync} from 'node:child_process';
import {mkdtemp,readFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {validateGatewayIdentity} from '../apps/api/src/gateway-config.js';

if(process.env.GITHUB_ACTIONS!=='true')throw new Error('Disposable CI fixture required');
const dir=await mkdtemp(join(tmpdir(),'nr-gateway-identity-'));
const config={mode:'lan',origin:'https://nusariksa.example.test:8443',
  bindAddress:'192.168.10.20',clientNetworks:['192.168.10.0/24']};
async function fixture(name,{cn='nusariksa.example.test',san,ca=false,eku='serverAuth'}={}){
  const cert=join(dir,name+'.pem'),key=join(dir,name+'.key');
  const args=['req','-x509','-newkey','rsa:2048','-nodes','-days','1',
    '-subj','/CN='+cn,'-keyout',key,'-out',cert,
    '-addext','basicConstraints=critical,CA:'+(ca?'TRUE':'FALSE'),
    '-addext','extendedKeyUsage='+eku];
  if(san)args.push('-addext','subjectAltName='+san);
  const result=spawnSync('openssl',args,{stdio:'ignore',timeout:20000});
  assert.equal(result.status,0,'Synthetic certificate generation failed');
  return {certificate:await readFile(cert),privateKey:await readFile(key)};
}
const rejected=(identity,override=config)=>assert.throws(
  ()=>validateGatewayIdentity(override,identity),/Invalid gateway configuration/);
try{
  const valid=await fixture('valid',{san:'DNS:nusariksa.example.test'});
  const result=validateGatewayIdentity(config,valid);
  assert.equal(result.host,'nusariksa.example.test');
  assert.ok(Date.parse(result.validUntil)>Date.now());
  const wrong=await fixture('wrong',{san:'DNS:other.example.test'});
  rejected(wrong);
  rejected({...valid,privateKey:wrong.privateKey});
  rejected({...valid,now:Date.now()+172800000});
  rejected({...valid,now:Date.now()-172800000});
  rejected(await fixture('cn-only'));
  rejected(await fixture('wildcard',{san:'DNS:*.example.test'}));
  rejected(await fixture('ca',{san:'DNS:nusariksa.example.test',ca:true}));
  rejected(await fixture('client',{san:'DNS:nusariksa.example.test',eku:'clientAuth'}));
  const ip=await fixture('ip',{cn:'192.168.10.20',san:'IP:192.168.10.20'});
  const ipConfig={...config,origin:'https://192.168.10.20:8443'};
  assert.equal(validateGatewayIdentity(ipConfig,ip).host,'192.168.10.20');
  rejected(valid,ipConfig);
  rejected(ip,config);
  console.log('PASS: gateway identity preflight; DNS/IP SAN, key match, validity, leaf and server EKU, no wildcard/CN fallback.');
}finally{
  await rm(dir,{recursive:true,force:true});
}
