import {assertSupportedNodeVersion} from '../apps/api/src/node-runtime-policy.js';
import {configureWindowsEnvironment} from '../apps/api/src/windows-service-environment.js';
import {loadWindowsTransportConfig} from '../apps/api/src/windows-transport-config.js';
import {join,resolve} from 'node:path';

let pool,shutdown,removeSignals;
let stage='runtime';
try{
  assertSupportedNodeVersion();
  if(process.platform!=='win32'||process.argv.length!==2||!process.env.ProgramData)
    throw new Error('Windows service configuration required');
  const directory=resolve(join(process.env.ProgramData,'NusaRiksa','config'));
  stage='protected-environment';
  const env=await configureWindowsEnvironment(directory);
  stage='protected-transport';
  const {config,identity}=await loadWindowsTransportConfig(directory,Number(env.PORT),Number(new URL(env.DATABASE_URL).port));
  // Import the application and PostgreSQL client only after removing inherited
  // application/PG variables. The selected URL is passed explicitly.
  stage='application-initialization';
  const {createPool}=await import('../apps/api/src/database.js');
  const {createReadinessProbe}=await import('../apps/api/src/runtime-readiness.js');
  const {createApplicationTransport}=await import('../apps/api/src/application-transport.js');
  const {createServiceShutdown,installShutdownSignals}=await import('../apps/api/src/service-lifecycle.js');
  pool=createPool(env.DATABASE_URL);
  const transport=createApplicationTransport({config,identity,localPort:Number(env.PORT),applicationOptions:{
    authDb:pool,checkReadiness:createReadinessProbe(pool),
  }});
  shutdown=createServiceShutdown({server:transport.server,pool});
  stage='listener';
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
}catch(error){
  const code=['EACCES','EPERM','EADDRINUSE','EADDRNOTAVAIL','ENOENT'].includes(error?.code)?error.code:'UNSPECIFIED';
  console.error('Application service startup failed; stage='+stage+'; code='+code+'.');
  process.exitCode=1;
  if(removeSignals)removeSignals();
  try{if(shutdown)await shutdown();else if(pool)await pool.end();}catch{/* fail closed */}
}
