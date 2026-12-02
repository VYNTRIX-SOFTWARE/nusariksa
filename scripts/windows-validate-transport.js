import {loadWindowsTransportConfig} from '../apps/api/src/windows-transport-config.js';
import {validateGatewayConfig,createGatewayClientPolicy} from '../apps/api/src/gateway-config.js';

try{
  if(process.argv.length!==3)throw new Error('Configuration directory required');
  const {config}=await loadWindowsTransportConfig(process.argv[2]);
  const checked=validateGatewayConfig(config);
  if(checked.mode==='lan'&&!createGatewayClientPolicy(config)(checked.bindAddress))
    throw new Error('Server address must be included for local readiness');
  console.log(JSON.stringify(checked));
}catch{
  console.error('Server configuration preflight failed.');
  process.exitCode=1;
}
