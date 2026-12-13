import {validAppPort,validDbPort} from '../apps/api/src/windows-ports.js';
import {loadWindowsTransportConfig} from '../apps/api/src/windows-transport-config.js';
import {validateGatewayConfig,createGatewayClientPolicy} from '../apps/api/src/gateway-config.js';

try{
  if(process.argv.length!==5||!validAppPort(process.argv[3])||!validDbPort(process.argv[4]))throw new Error('Configuration directory and installed ports required');
  const localPort=Number(process.argv[3]),dbPort=Number(process.argv[4]);
  const {config}=await loadWindowsTransportConfig(process.argv[2],localPort,dbPort);
  const checked=validateGatewayConfig(config,localPort);
  if(checked.mode==='lan'&&!createGatewayClientPolicy(config)(checked.bindAddress))
    throw new Error('Server address must be included for local readiness');
  console.log(JSON.stringify(checked));
}catch{
  console.error('Server configuration preflight failed.');
  process.exitCode=1;
}
