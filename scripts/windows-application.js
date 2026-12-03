import {createPool} from '../apps/api/src/database.js';
import {createReadinessProbe} from '../apps/api/src/runtime-readiness.js';
import {createApplicationTransport} from '../apps/api/src/application-transport.js';
import {loadWindowsTransportConfig} from '../apps/api/src/windows-transport-config.js';
import {createServiceShutdown,installShutdownSignals} from '../apps/api/src/service-lifecycle.js';
import {assertSupportedNodeVersion} from '../apps/api/src/node-runtime-policy.js';
import {join,resolve} from 'node:path';

let pool,shutdown,removeSignals;
try{
  assertSupportedNodeVersion();
  if(process.platform!=='win32'||process.argv.length!==2||!process.env.ProgramData)
    throw new Error('Windows service configuration required');
  const directory=resolve(join(process.env.ProgramData,'NusaRiksa','config'));
  const {config,identity}=await loadWindowsTransportConfig(directory);
  const db=new URL(process.env.DATABASE_URL);
  if(db.protocol!=='postgresql:'||db.hostname!=='127.0.0.1'||db.port!=='55432'||
    db.username!=='nusariksa_app'||db.pathname!=='/nusariksa'||db.search||db.hash||
    !/^[a-f0-9]{64}$/.test(db.password))throw new Error('Dedicated local runtime database required');
  pool=createPool(db.href);
  const transport=createApplicationTransport({config,identity,applicationOptions:{
    authDb:pool,checkReadiness:createReadinessProbe(pool),
  }});
  shutdown=createServiceShutdown({server:transport.server,pool});
  await transport.start();
  removeSignals=installShutdownSignals(shutdown,{onError:()=>{
    console.error('Application service shutdown failed.');process.exitCode=1;
  }});
  transport.server.on('error',()=>{
    console.error('Application service transport failed.');
    process.exitCode=1;
    removeSignals();
    shutdown().catch(()=>{process.exitCode=1;});
  });
  console.log('Application service started in '+config.mode+' mode.');
}catch{
  console.error('Application service startup failed. Check protected configuration, certificate, port and database.');
  process.exitCode=1;
  if(removeSignals)removeSignals();
  try{if(shutdown)await shutdown();else if(pool)await pool.end();}catch{/* fail closed */}
}
