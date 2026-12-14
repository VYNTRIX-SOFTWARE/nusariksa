import assert from 'node:assert/strict';
import {spawn,spawnSync} from 'node:child_process';
import {copyFile,mkdtemp,readFile,readdir,rm,writeFile} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {once} from 'node:events';
import {createServer as createHttpsServer,get as httpsGet} from 'node:https';

const LOCAL='http://localhost:3000';
const CONFIG='http://tauri.localhost';

function windows(command,args){
  const result=spawnSync(command,args,{encoding:'utf8',windowsHide:true,timeout:30000});
  if(result.status!==0)throw new Error('CI helper failed: '+command);
  return result.stdout.trim();
}
async function getTarget(browser,predicate){
  return browser.waitFor(async()=>{
    if(browser.child.exitCode!==null)throw new Error('Desktop exited.');
    let response;
    try{
      response=await fetch('http://127.0.0.1:'+browser.port+'/json/list',{signal:AbortSignal.timeout(2000)});
    }catch(error){
      throw new Error('CDP loopback unavailable: '+(error.cause?.code??error.name));
    }
    if(!response.ok)throw new Error('CDP HTTP '+response.status);
    const targets=await response.json();
    return targets.find(t=>t.type==='page'&&t.webSocketDebuggerUrl&&predicate(t));
  },'WebView2 target',30000);
}
async function attach(browser,predicate){
  const target=await getTarget(browser,predicate);
  const socket=new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((resolve,reject)=>{
    const timer=setTimeout(()=>reject(new Error('WebView2 socket timeout')),10000);
    socket.addEventListener('open',()=>{clearTimeout(timer);resolve();},{once:true});
    socket.addEventListener('error',()=>{clearTimeout(timer);reject(new Error('WebView2 socket unavailable'));},{once:true});
  });
  const cdp=new browser.Cdp(socket);
  browser.connections.push(cdp);
  await cdp.command('Runtime.enable');
  await cdp.command('Page.enable');
  return cdp;
}
async function launch(options){
  if(process.platform!=='win32'||process.env.GITHUB_ACTIONS!=='true'||process.env.NR_DESKTOP_E2E_STANDARD_USER!=='1')throw new Error('Disposable standard-user Windows CI required.');
  const profile=await mkdtemp(join(tmpdir(),'nr-webview-test-'));
  const port=await options.openPort();
  // Microsoft WebView2 supports CDP through process-local environment arguments.
  // Never set machine-wide registry policy, disable certificate checks, or ship this harness as an executable.
  const env={...process.env,WEBVIEW2_USER_DATA_FOLDER:join(profile,'profile'),
    WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS:'--remote-debugging-port='+port+' --remote-debugging-address=127.0.0.1'};
  delete env.DATABASE_URL;
  delete env.NR_OWNER_URL;
  delete env.NR_SUPER_URL;
  delete env.NR_RUNTIME_URL;
  delete env.EVIDENCE_KEYRING;
  delete env.MFA_ENCRYPTION_KEY;
  const child=spawn(options.exe,[],{env,stdio:'ignore',windowsHide:false});
  const browser={...options,child,profile,port,connections:[]};
  try{
    await getTarget(browser,t=>t.url.startsWith(CONFIG+'/'));
    // netstat is available to the standard user; no elevated CIM/network cmdlets required.
    const listeners=windows('netstat.exe',['-ano']).split(/\r?\n/)
      .map(line=>line.trim().split(/\s+/))
      .filter(fields=>fields[0]==='TCP'&&fields[3]==='LISTENING'&&fields[1]?.endsWith(':'+port));
    assert.ok(listeners.length>0&&listeners.every(fields=>['127.0.0.1:'+port,'[::1]:'+port].includes(fields[1])),'CDP must be loopback only');
    browser.config=await attach(browser,t=>t.url.startsWith(CONFIG+'/'));
    const ready=options.manager
      ?"document.readyState === 'complete' && document.getElementById('mode')?.textContent === 'Mode instalasi: standalone' && document.getElementById('database')?.textContent === 'Berjalan' && !!window.__TAURI__"
      :"document.readyState === 'complete' && document.getElementById('connection')?.dataset.initialized === 'true' && !document.getElementById('connect').disabled && !!window.__TAURI__";
    await browser.waitFor(()=>browser.config.evaluate(ready),options.manager?'initialized native Manager':'initialized native connection form',30000);
    return browser;
  }catch(error){
    console.error('Desktop startup diagnostic: pid='+child.pid+' exit='+child.exitCode+' port='+port+'; '+error.message);
    await stopDesktop(browser);throw error;
  }
}
async function submit(browser,address){
  const state=await browser.config.evaluate("(()=>{const form=document.getElementById('connection');const button=document.getElementById('connect');if(form.dataset.initialized!=='true'||button.disabled)return false;document.getElementById('address').value="+JSON.stringify(address)+";form.requestSubmit();return button.disabled;})()");
  assert.equal(state,true,'connection submit handler must start the native probe');
}
async function expectFailure(browser,address,needle){
  await submit(browser,address);
  try{
    await browser.waitFor(()=>browser.config.evaluate("!document.getElementById('connect').disabled && document.getElementById('status').textContent.includes("+JSON.stringify(needle)+")"),'connection rejected',30000);
  }catch(error){
    const state=await browser.config.evaluate("({status:document.getElementById('status').textContent,disabled:document.getElementById('connect').disabled,initialized:document.getElementById('connection').dataset.initialized})").catch(e=>({cdpError:e.message}));
    console.error('Connection rejection diagnostic: '+JSON.stringify(state));
    throw error;
  }
  const response=await fetch('http://127.0.0.1:'+browser.port+'/json/list',{signal:AbortSignal.timeout(2000)});
  assert.ok(response.ok);
  const targets=await response.json();
  assert.ok(!targets.some(t=>{try{return t.type==='page'&&new URL(t.url).origin===new URL(address).origin;}catch{return false;}}),'rejected origin must not open a workspace');
}
async function connect(browser,address){
  await submit(browser,address);
  browser.cdp=await attach(browser,t=>{try{return new URL(t.url).origin===new URL(address).origin;}catch{return false;}});
  await browser.cdp.until("document.readyState === 'complete'",'workspace loaded');
  return browser.cdp;
}
async function closeWorkspace(browser){
  // Send a native WM_CLOSE to the visible window, not an injected native IPC command.
  const ok=windows('powershell.exe',['-NoProfile','-NonInteractive','-Command',
    '(Get-Process -Id '+browser.child.pid+').CloseMainWindow()']);
  assert.match(ok,/^True$/i);
  await browser.waitFor(()=>browser.child.exitCode!==null,'desktop exits on workspace close',15000);
  assert.equal(browser.child.exitCode,0,'closing the app must exit normally');
}
export async function launchDesktop(base,options){
  assert.equal(base,LOCAL);
  let browser=await launch(options);
  try{
    assert.equal(await browser.config.evaluate("document.getElementById('connection-details').hidden"),false);
    assert.match(await browser.config.evaluate("document.getElementById('status').textContent"),/belum siap/);
    await expectFailure(browser,'http://192.0.2.1:3000','HTTPS');
    await expectFailure(browser,base,'belum siap');
    options.enableReady();
    await connect(browser,base);
    await browser.cdp.until("document.getElementById('login-screen') && !document.getElementById('login-screen').hidden",'real login page');
    await closeWorkspace(browser);
    await stopDesktop(browser);
    browser=await launch(options);
    browser.cdp=await attach(browser,t=>{try{return new URL(t.url).origin===base;}catch{return false;}});
    await browser.cdp.until("document.getElementById('login-screen') && !document.getElementById('login-screen').hidden",'automatic login page on relaunch');
    assert.equal(await browser.config.evaluate("document.getElementById('connection-details').hidden"),true);
    assert.equal(await browser.config.evaluate("window.__TAURI__.core.invoke('saved_origin')"),base);
    console.log('WebView2 PASS: automatic startup, not-ready fallback, saved origin and clean desktop exit.');
    return browser;
  }catch(error){await stopDesktop(browser);throw error;}
}
export async function checkManagerDesktop(options){
  const browser=await launch({...options,manager:true});
  try{
    const c=browser.config;
    assert.equal(await c.evaluate("document.getElementById('application').textContent"),'Berhenti');
    const state=await c.evaluate("window.__TAURI__.core.invoke('manager_status').then(JSON.parse)");
    assert.deepEqual(state,{mode:'standalone',application:'Stopped',database:'Running'});
    const denied=await c.evaluate("(async()=>{const i=window.__TAURI__.core.invoke;return await Promise.all([i('saved_origin'),i('manager_action',{action:'powershell'}),i('plugin:window|close')].map(p=>p.then(()=>false,()=>true)))})()");
    assert.deepEqual(denied,[true,true,true]);
    assert.equal(await c.evaluate("window.open('https://example.test','_blank')===null"),true);
    await c.evaluate("location.assign('http://127.0.0.1:3000/');true");
    await browser.delay(500);
    assert.equal(await c.evaluate('location.origin'),CONFIG);
    console.log('PASS: native standard-user Manager UI, service status and IPC/navigation isolation.');
  }finally{await stopDesktop(browser);}
}
export async function checkDesktopIsolation(browser,base){
  const c=browser.cdp;
  const result=await c.evaluate("(async()=>{const invoke=window.__TAURI__?.core?.invoke;if(!invoke)return [true,true,true,true,true];return await Promise.all([invoke('saved_origin'),invoke('connect_server',{address:'https://example.test'}),invoke('plugin:window|close'),invoke('manager_status'),invoke('manager_action',{action:'status'})].map(p=>p.then(()=>false,()=>true)))})()");
  assert.deepEqual(result,[true,true,true,true,true]);
  // Exercise actual navigation and popup policy without reaching any external host.
  const other='http://127.0.0.1:'+new URL(base).port+'/';
  assert.equal(await c.evaluate("window.open("+JSON.stringify(other)+",'_blank')===null"),true);
  await c.evaluate("location.assign("+JSON.stringify(other)+");true");
  await browser.delay(700);
  assert.equal(await c.evaluate('location.origin'),base);
  console.log('WebView2 PASS: workspace native IPC, cross-origin navigation and popup denied.');
}
export async function checkDesktopDownloads(browser,{waitFor}){
  const c=browser.cdp,dir=join(browser.profile,'downloads');
  // CDP sets the destination only in this isolated test; product download UI is unchanged.
  await c.command('Page.setDownloadBehavior',{behavior:'allow',downloadPath:dir});
  await c.evaluate("document.getElementById('pdk-workpaper-download').click()");
  const pdf=await waitFor(async()=>{
    const names=await readdir(dir).catch(()=>[]);
    for(const name of names.filter(n=>n.endsWith('.pdf'))){
      const content=await readFile(join(dir,name)).catch(()=>null);
      if(content&&content.subarray(0,5).toString()==='%PDF-'&&content.includes(Buffer.from('%%EOF')))return content;
    }
  },'actual PDF download',20000);
  assert.ok(pdf.length>100);
  await c.evaluate("document.getElementById('pdk-export-csv').click()");
  const csv=await waitFor(async()=>{
    const names=await readdir(dir).catch(()=>[]);
    for(const name of names.filter(n=>n.endsWith('.csv'))){
      const content=await readFile(join(dir,name),'utf8').catch(()=>null);
      if(content&&content.length>20&&!content.startsWith('<!doctype'))return content;
    }
  },'actual CSV download',20000);
  assert.ok(csv.includes('Validasi pemilik kontrol')||csv.includes('PADK')||csv.includes('Peringkat'));
  console.log('WebView2 PASS: actual PDF and CSV bytes written by download.');
}
export async function stopDesktop(browser){
  if(!browser)return;
  for(const c of browser.connections??[])c.close();
  if(browser.child.exitCode===null){
    const exit=once(browser.child,'exit').catch(()=>null);
    browser.child.kill();
    await Promise.race([exit,browser.delay(3000)]);
    if(browser.child.exitCode===null)browser.child.kill('SIGKILL');
  }
  await rm(browser.profile,{recursive:true,force:true,maxRetries:5,retryDelay:300}).catch(()=>{});
}
// Independently prove the same loopback TLS listener is reachable with the exact CA.
// This probe does not change Windows trust or the desktop validation settings.
async function fixtureReadiness(origin,ca){
  return new Promise((resolve,reject)=>{
    const req=httpsGet(origin+'/ready',{ca,timeout:5000},res=>{
      let body='';
      res.setEncoding('utf8');
      res.on('data',chunk=>{body+=chunk;});
      res.on('end',()=>{try{assert.equal(res.statusCode,200);assert.equal(body,'{"status":"ready"}');resolve();}catch(error){reject(error);}});
      res.on('error',reject);
    });
    req.on('timeout',()=>req.destroy(new Error('TLS fixture preflight timeout')));
    req.on('error',reject);
  });
}
export async function checkDesktopTls(options,phase){
  assert.ok(['untrusted','trusted','removed'].includes(phase));
  assert.ok(process.env.NR_DESKTOP_TLS_DIR,'Administrator-provisioned CI TLS fixture required');
  const dir=process.env.NR_DESKTOP_TLS_DIR;
  let server,browser,requests=0,handshakes=0;
  try{
    // The administrator generates one synthetic chain; the standard user never edits trust.
    server=createHttpsServer({key:await readFile(join(dir,'leaf.key')),cert:await readFile(join(dir,'leaf.pem'))},(req,res)=>{
      requests++;
      if(req.url==='/ready'){res.writeHead(200,{'Content-Type':'application/json'});res.end('{"status":"ready"}');}
      else{res.writeHead(200,{'Content-Type':'text/html; charset=utf-8','Content-Security-Policy':"default-src 'none'"});res.end('<!doctype html><title>NusaRiksa test</title><p id="tls-fixture">Synthetic HTTPS fixture</p>');}
    });
    server.on('connection',()=>{handshakes++;});
    server.listen(0,'127.0.0.1');await once(server,'listening');
    const origin='https://127.0.0.1:'+server.address().port;
    const ca=await readFile(join(dir,'root.pem'));
    await fixtureReadiness(origin,ca);
    browser=await launch(options);
    const priorRequests=requests,priorConnections=handshakes;
    if(phase==='trusted'){
      await connect(browser,origin);
      await browser.cdp.until("document.getElementById('tls-fixture')?.textContent==='Synthetic HTTPS fixture'",'trusted TLS fixture in actual webview');
      console.log('WebView2 PASS: trusted Windows CA accepted by native probe and webview.');
      await stopDesktop(browser);
      browser=undefined;
      // Use the exact installed executable and the same markers emitted by
      // the Client installer, without changing the host installation mode.
      const clientDir=await mkdtemp(join(tmpdir(),'nr-client-startup-'));
      try {
        const exe=join(clientDir,'NusaRiksa.exe');
        await copyFile(options.exe,exe);
        await writeFile(join(clientDir,'installation-mode.txt'),'client');
        await writeFile(join(clientDir,'client-origin.txt'),origin);
        browser=await launch({...options,exe});
        browser.cdp=await attach(browser,t=>{try{return new URL(t.url).origin===origin;}catch{return false;}});
        await browser.cdp.until("document.getElementById('tls-fixture')?.textContent==='Synthetic HTTPS fixture'",'automatic client startup from installed origin');
        assert.equal(await browser.config.evaluate("document.getElementById('connection-details').hidden"),true);
        assert.equal(await browser.config.evaluate("document.getElementById('local').hidden"),true);
        assert.equal(await browser.config.evaluate("window.__TAURI__.core.invoke('saved_origin')"),origin);
        console.log('WebView2 PASS: configured Client automatically opens trusted HTTPS server.');
      } finally {
        try{if(browser)await stopDesktop(browser);}
        finally{browser=undefined;await rm(clientDir,{recursive:true,force:true,maxRetries:5,retryDelay:300});}
      }
    }else{
      await expectFailure(browser,origin,'sertifikat HTTPS tidak dipercaya');
      assert.ok(handshakes>priorConnections,'native probe must reach the TLS listener');
      assert.equal(requests,priorRequests,'untrusted origin must receive no HTTP request');
      await fixtureReadiness(origin,ca);
      console.log('WebView2 PASS: '+phase+' certificate rejected by native probe; live listener verified before and after, no HTTP request accepted.');
    }
  }finally{
    try{if(browser)await stopDesktop(browser);}
    finally{if(server){const closed=once(server,'close');server.close();server.closeAllConnections();await closed;}}
  }
}

export async function checkDesktopLan(options){
  assert.equal(process.env.GITHUB_ACTIONS,'true');
  const origin=process.env.NR_DESKTOP_LAN_ORIGIN;
  const url=new URL(origin);
  assert.equal(url.protocol,'https:');assert.equal(url.origin,origin);
  assert.match(url.hostname,/^(?:10\.|192\.168\.|172\.(?:1[6-9]|2[0-9]|3[01])\.)/);
  let browser;
  try{
    browser=await launch(options);
    const c=await connect(browser,origin);
    await c.until("document.getElementById('login-screen') && !document.getElementById('login-screen').hidden",'installed LAN login page');
    await checkDesktopIsolation(browser,origin);
    await c.evaluate("document.getElementById('login-email').value='windows-setup-ci@example.test';"+
      "document.getElementById('login-password').value='Windows-setup-fixture-only-2026';"+
      "document.getElementById('login-form').requestSubmit()");
    await c.until("document.getElementById('app-screen') && !document.getElementById('app-screen').hidden",'installed LAN administrator login');
    assert.equal(await c.evaluate("fetch('/auth/session').then(r=>r.status)"),200);
    await c.evaluate("document.getElementById('logout-button').click()");
    await c.until("document.getElementById('login-screen') && !document.getElementById('login-screen').hidden",'installed LAN logout');
    assert.equal(await c.evaluate("fetch('/auth/session').then(r=>r.status)"),401);
    console.log('WebView2 PASS: installed Windows HTTPS service, standard-user TLS trust, login/session/logout via runtime role.');
  }finally{if(browser)await stopDesktop(browser);}
}
