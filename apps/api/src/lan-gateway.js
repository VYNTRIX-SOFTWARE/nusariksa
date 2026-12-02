import {createServer as createHttpsServer} from 'node:https';
import {validateGatewayConfig,validateGatewayIdentity,createGatewayClientPolicy} from './gateway-config.js';
import {createRequestHandler} from './server.js';

// The TLS listener directly invokes the existing business request handler.
// There is no internal HTTP proxy, alternate cleartext endpoint or forwarded IP.
export function createGatewayRequestPolicy(config){
  const checked=validateGatewayConfig(config);
  if(checked.mode!=='lan')throw new Error('LAN mode required');
  const allowedClient=createGatewayClientPolicy(config);
  const host=new URL(checked.origin).host;
  return request=>{
    if(request.socket?.encrypted!==true||request.socket.localAddress!==checked.bindAddress||
      !allowedClient(request.socket.remoteAddress))return false;
    const headers=request.headers??{};
    if(headers.host!==host||Object.keys(headers).some(name=>
      name==='forwarded'||name==='x-real-ip'||name==='via'||name.startsWith('x-forwarded-')))return false;
    if(!Array.isArray(request.rawHeaders)||
      request.rawHeaders.filter((_,i)=>i%2===0&&request.rawHeaders[i].toLowerCase()==='host').length!==1)return false;
    const target=request.url;
    if(typeof target!=='string'||!target.startsWith('/')||target.startsWith('//')||
      /[\\\u0000-\u0020\u007f]/.test(target))return false;
    if(!['GET','HEAD','POST','PUT','PATCH','DELETE'].includes(request.method))return false;
    if(!['GET','HEAD'].includes(request.method)&&
      (headers.origin!==checked.origin||headers['sec-fetch-site']==='cross-site'))return false;
    return true;
  };
}

export function createLanGateway({config,identity,applicationOptions={}}={}){
  const checked=validateGatewayConfig(config);
  if(checked.mode!=='lan')throw new Error('LAN mode required');
  validateGatewayIdentity(config,identity);
  const allowed=createGatewayRequestPolicy(config);
  const handler=createRequestHandler({...applicationOptions,appOrigin:checked.origin});
  function deny(response){
    response.writeHead(403,{'Content-Type':'application/json; charset=utf-8',
      'Cache-Control':'no-store','X-Content-Type-Options':'nosniff','Connection':'close'});
    response.end('{"error":"Forbidden"}');
  }
  async function handle(request,response){
    if(!allowed(request)){deny(response);return;}
    response.setHeader('Strict-Transport-Security','max-age=86400');
    try{await handler(request,response);}
    catch{
      if(!response.headersSent){
        response.writeHead(503,{'Content-Type':'application/json; charset=utf-8','Cache-Control':'no-store'});
        response.end('{"error":"Unavailable"}');
      }else response.destroy();
    }
  }
  const server=createHttpsServer({cert:identity.certificate,key:identity.privateKey,minVersion:'TLSv1.2'},handle);
  server.headersTimeout=15000;
  server.requestTimeout=120000;
  server.maxHeadersCount=64;
  server.on('checkContinue',(request,response)=>{
    if(!allowed(request)){deny(response);return;}
    response.writeContinue();
    void handle(request,response);
  });
  server.on('upgrade',(_request,socket)=>socket.destroy());
  server.on('connect',(_request,socket)=>socket.destroy());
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
