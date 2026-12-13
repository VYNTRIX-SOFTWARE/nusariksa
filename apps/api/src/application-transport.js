import {createServer} from './server.js';
import {createLanGateway} from './lan-gateway.js';
import {validateGatewayConfig} from './gateway-config.js';

// Select exactly one business listener. The Windows provisioner must supply
// validated, protected configuration and TLS identity for LAN mode.
export function createApplicationTransport({config={mode:'local'},identity,applicationOptions={},localPort=3000}={}){
  const checked=validateGatewayConfig(config,localPort);
  if(checked.mode==='lan'){
    return createLanGateway({config,identity,applicationOptions});
  }
  if(identity!==undefined)throw new Error('Local mode does not accept TLS identity');
  const server=createServer({...applicationOptions,appOrigin:checked.origin});
  function start(){
    return new Promise((resolve,reject)=>{
      const failed=error=>{server.off('listening',listening);reject(error);};
      const listening=()=>{server.off('error',failed);resolve(server.address());};
      server.once('error',failed);server.once('listening',listening);
      try{server.listen({host:checked.bindAddress,port:checked.port,exclusive:true});}
      catch(error){server.off('error',failed);server.off('listening',listening);reject(error);}
    });
  }
  return {server,start};
}
