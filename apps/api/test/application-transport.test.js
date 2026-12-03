import assert from 'node:assert/strict';
import {test} from 'node:test';
import {once} from 'node:events';
import {createServer as createHttpServer} from 'node:http';
import {createApplicationTransport} from '../src/application-transport.js';

test('default local transport uses one loopback HTTP listener and canonical origin',async t=>{
  const transport=createApplicationTransport({applicationOptions:{checkReadiness:async()=>true}});
  t.after(async()=>{if(transport.server.listening){const closed=once(transport.server,'close');transport.server.close();transport.server.closeAllConnections();await closed;}});
  const address=await transport.start();
  assert.equal(address.address,'127.0.0.1');assert.equal(address.port,3000);
  const res=await fetch('http://127.0.0.1:3000/ready');
  assert.equal(res.status,200);assert.deepEqual(await res.json(),{status:'ready'});
});
test('invalid LAN identity and ambiguous local configuration fail before listening',()=>{
  const lan={mode:'lan',origin:'https://192.168.10.20:8443',
    bindAddress:'192.168.10.20',clientNetworks:['192.168.10.0/24']};
  assert.throws(()=>createApplicationTransport({config:lan,identity:{certificate:'invalid',privateKey:'invalid'}}),/Invalid gateway configuration/);
  assert.throws(()=>createApplicationTransport({config:{mode:'local',origin:'https://example.test'}}),/Invalid gateway configuration/);
  assert.throws(()=>createApplicationTransport({identity:{}}),/Local mode does not accept TLS identity/);
});
test('occupied local port fails closed without alternate listener',async t=>{
  const occupied=createHttpServer();
  occupied.listen(3000,'127.0.0.1');await once(occupied,'listening');
  t.after(async()=>{const closed=once(occupied,'close');occupied.close();await closed;});
  const transport=createApplicationTransport();
  await assert.rejects(transport.start(),error=>error.code==='EADDRINUSE');
  assert.equal(transport.server.listening,false);
});
