// Actual HTTPS listener, restricted to the disposable GitHub-hosted runner.
// No Windows firewall, trust-store change, production data or certificate bypass.
import assert from 'node:assert/strict';
import {networkInterfaces,tmpdir} from 'node:os';
import {mkdtemp,readFile,rm} from 'node:fs/promises';
import {spawnSync} from 'node:child_process';
import {join} from 'node:path';
import {request as httpsRequest} from 'node:https';
import {connect as tlsConnect} from 'node:tls';
import {createPool} from '../apps/api/src/database.js';
import {createReadinessProbe} from '../apps/api/src/runtime-readiness.js';
import {validateGatewayConfig} from '../apps/api/src/gateway-config.js';
import {createApplicationTransport} from '../apps/api/src/application-transport.js';

if(process.env.GITHUB_ACTIONS!=='true'||process.env.RUNNER_ENVIRONMENT!=='github-hosted')
  throw new Error('Disposable hosted CI required');
const db=new URL(process.env.DATABASE_URL);
if(db.hostname!=='127.0.0.1'||db.port!=='5432'||db.pathname!=='/nusariksa_setup_ci')
  throw new Error('Dedicated setup fixture required');
const port=18443;
let config;
for(const iface of Object.values(networkInterfaces()).flat()){
  if(iface.internal||iface.family!=='IPv4')continue;
  const candidate={mode:'lan',origin:'https://'+iface.address+':'+port,
    bindAddress:iface.address,clientNetworks:[iface.address+'/32']};
  try{validateGatewayConfig(candidate);config=candidate;break;}catch{/* select private interface */}
}
assert.ok(config,'CI runner requires a private IPv4 address');
const dir=await mkdtemp(join(tmpdir(),'nr-lan-gateway-'));
const pool=createPool();
let gateway,denied;
function close(g){
  if(!g?.server.listening)return Promise.resolve();
  return new Promise((resolve,reject)=>{g.server.close(error=>error?reject(error):resolve());g.server.closeAllConnections();});
}
try{
  const cert=join(dir,'leaf.pem'),key=join(dir,'leaf.key');
  const result=spawnSync('openssl',['req','-x509','-newkey','rsa:2048','-nodes','-days','1',
    '-subj','/CN='+config.bindAddress,'-keyout',key,'-out',cert,
    '-addext','basicConstraints=critical,CA:FALSE','-addext','extendedKeyUsage=serverAuth',
    '-addext','subjectAltName=IP:'+config.bindAddress],{stdio:'ignore',timeout:20000});
  assert.equal(result.status,0);
  const identity={certificate:await readFile(cert),privateKey:await readFile(key)};
  const observed=[];
  const limiter={allow(address){observed.push(address);return true;},failure(){},success(){}};
  const options={authDb:pool,checkReadiness:createReadinessProbe(pool),loginLimiter:limiter};
  gateway=createApplicationTransport({config,identity,applicationOptions:options});
  const bound=await gateway.start();
  assert.equal(bound.address,config.bindAddress);assert.equal(bound.port,port);
  function call(origin,path,{method='GET',headers={},body,trust=true}={}){
    return new Promise((resolve,reject)=>{
      const payload=body===undefined?undefined:JSON.stringify(body);
      const req=httpsRequest(origin+path,{method,agent:false,ca:trust?identity.certificate:undefined,
        headers:{...(payload?{'Content-Type':'application/json','Content-Length':Buffer.byteLength(payload)}:{}),...headers},
        timeout:10000},res=>{
        const chunks=[];res.on('data',chunk=>chunks.push(chunk));
        res.on('end',()=>resolve({status:res.statusCode,headers:res.headers,body:Buffer.concat(chunks).toString('utf8')}));
        res.on('error',reject);
      });
      req.on('timeout',()=>req.destroy(new Error('HTTPS request timeout')));
      req.on('error',reject);req.end(payload);
    });
  }
  await assert.rejects(call(config.origin,'/ready',{trust:false}),error=>
    ['DEPTH_ZERO_SELF_SIGNED_CERT','SELF_SIGNED_CERT_IN_CHAIN','UNABLE_TO_VERIFY_LEAF_SIGNATURE'].includes(error.code));
  const ready=await call(config.origin,'/ready');
  assert.equal(ready.status,200);assert.deepEqual(JSON.parse(ready.body),{status:'ready'});
  assert.match(ready.headers['strict-transport-security'],/max-age=/);
  const home=await call(config.origin,'/');
  assert.equal(home.status,200);assert.match(home.headers['content-type'],/text\/html/);
  // Node HTTPS derives TLS identity from an overridden Host header. Test
  // that rejection separately, then send the malformed HTTP authority only
  // after a verified TLS connection to the configured IP/SAN.
  await assert.rejects(call(config.origin,'/ready',{headers:{Host:'other.example.test'}}),
    error=>error.code==='ERR_TLS_CERT_ALTNAME_INVALID');
  const invalidAuthority=await new Promise((resolve,reject)=>{
    const socket=tlsConnect({host:config.bindAddress,port,ca:identity.certificate,
      rejectUnauthorized:true});
    const chunks=[];
    socket.setTimeout(10000,()=>socket.destroy(new Error('TLS authority test timeout')));
    socket.on('error',reject);
    socket.on('data',chunk=>chunks.push(chunk));
    socket.on('end',()=>resolve(Buffer.concat(chunks).toString('utf8')));
    socket.once('secureConnect',()=>{
      if(!socket.authorized){socket.destroy(new Error('TLS identity verification failed'));return;}
      socket.write('GET /ready HTTP/1.1\r\nHost: other.example.test\r\nConnection: close\r\n\r\n');
    });
  });
  assert.match(invalidAuthority,/^HTTP\/1\.1 403 /);
  assert.equal((await call(config.origin,'/ready',{headers:{'X-Forwarded-For':'192.168.1.1'}})).status,403);
  const account=(await pool.query('SELECT email FROM users')).rows[0];
  assert.ok(['first@example.test','second@example.test'].includes(account.email));
  const login={email:account.email,password:'Synthetic-setup-test-only-2026'};
  assert.equal((await call(config.origin,'/auth/login',{method:'POST',body:login})).status,403);
  assert.equal((await call(config.origin,'/auth/login',{method:'POST',headers:{Origin:'http://localhost:3000'},body:login})).status,403);
  assert.equal((await call(config.origin,'/auth/session')).status,401);
  const logged=await call(config.origin,'/auth/login',{method:'POST',headers:{Origin:config.origin},body:login});
  assert.equal(logged.status,200);assert.equal(JSON.parse(logged.body).authenticated,true);
  const cookie=logged.headers['set-cookie'][0];
  assert.match(cookie,/^__Host-nusariksa_session=/);
  for(const flag of ['Secure','HttpOnly','SameSite=Strict','Path=/'])assert.ok(cookie.includes(flag));
  assert.deepEqual(observed,[config.bindAddress]);
  const sessionHeaders={Cookie:cookie.split(';')[0]};
  assert.equal((await call(config.origin,'/auth/session',{headers:sessionHeaders})).status,200);
  const logout=await call(config.origin,'/auth/logout',{method:'POST',headers:{...sessionHeaders,Origin:config.origin}});
  assert.equal(logout.status,200);
  assert.equal((await call(config.origin,'/auth/session',{headers:sessionHeaders})).status,401);
  const disallowed=config.bindAddress==='10.0.0.1'?'10.0.0.2/32':'10.0.0.1/32';
  const deniedConfig={...config,origin:'https://'+config.bindAddress+':18444',clientNetworks:[disallowed]};
  denied=createApplicationTransport({config:deniedConfig,identity,applicationOptions:options});
  await denied.start();
  assert.equal((await call(deniedConfig.origin,'/ready')).status,403);
  console.log('PASS: actual HTTPS gateway; private binding, client CIDR, untrusted TLS rejected, canonical host/origin, proxy spoofing denied, login/session/logout, Secure cookie, real peer IP.');
}finally{
  try{await close(denied);await close(gateway);}
  finally{await pool.end();await rm(dir,{recursive:true,force:true});}
}
