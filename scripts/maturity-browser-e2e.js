// Chromium E2E for the single-tenant internal maturity maker-checker workflow.
// No browser-testing dependency: use Chrome DevTools Protocol on Node 24.
import assert from 'node:assert/strict';
import {launchDesktop,stopDesktop,checkDesktopDownloads,checkDesktopIsolation,checkDesktopTls,checkDesktopLan,checkManagerDesktop} from './desktop-webview-e2e.js';
import {spawn,spawnSync} from 'node:child_process';
import {once} from 'node:events';
import {mkdtemp,readFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {createServer as createNetServer} from 'node:net';
import {createPool} from '../apps/api/src/database.js';
import {buildMaturityReportInTransaction} from '../apps/api/src/maturity-report-pdf.js';
import {runMigrations} from '../apps/api/src/migrations.js';
import {hashPassword} from '../apps/api/src/passwords.js';
import {createServer} from '../apps/api/src/server.js';
import {changePasswordInTransaction} from '../apps/api/src/change-password.js';
import {createPendingAccountInTransaction,activatePendingAccountInTransaction,
  listAccounts} from '../apps/api/src/user-accounts.js';
import {applyRoleChangeInTransaction} from '../apps/api/src/role-management.js';
import {createPadkPreparationInTransaction,savePadkPreparationInTransaction} from '../apps/api/src/padk-preparations.js';
import {createAssessmentInTransaction,createReadyAssessmentInTransaction,
  startAssessmentInTransaction} from '../apps/api/src/assessments.js';
import {createAssetInTransaction,updateAssetInTransaction,archiveAssetInTransaction}
  from '../apps/api/src/ti-assets.js';
import {createRiskInTransaction,updateRiskInTransaction,archiveRiskInTransaction}
  from '../apps/api/src/ti-risks.js';
import {createIncidentInTransaction,updateIncidentInTransaction,
  appendIncidentTimelineInTransaction,archiveIncidentInTransaction}
  from '../apps/api/src/ti-incidents.js';
import {createFindingInTransaction,updateFindingInTransaction,submitFindingInTransaction,
  reviewFindingInTransaction,archiveFindingInTransaction} from '../apps/api/src/ti-findings.js';
import {createVendorInTransaction,updateVendorInTransaction,archiveVendorInTransaction,
  createContractInTransaction,updateContractInTransaction,archiveContractInTransaction,
  addServiceReviewInTransaction} from '../apps/api/src/ti-vendors.js';
import {createRecoveryPlanInTransaction,updateRecoveryPlanInTransaction,
 archiveRecoveryPlanInTransaction,addRecoveryExerciseInTransaction}
 from '../apps/api/src/ti-recovery.js';
import {writeAssessmentResultInTransaction} from '../apps/api/src/assessment-results.js';
import {assignCatalogInTransaction} from '../apps/api/src/control-catalogs.js';
import {savePadkIndicatorNoteInTransaction} from '../apps/api/src/padk-preparation-indicators.js';
import {submitPadkDraftInTransaction,reviewPadkDraftInTransaction} from '../apps/api/src/padk-draft-review.js';
import {uploadPadkEvidenceInTransaction} from '../apps/api/src/padk-evidence.js';
import {recordMappingReviewInTransaction} from '../apps/api/src/padk-crosswalk-reviews.js';
import {
  MfaError,base32Decode,totpForStep,mfaStatus,
  startTotpEnrollment,confirmTotpEnrollmentInTransaction,
  startMfaLogin,verifyMfaLoginInTransaction,
} from '../apps/api/src/totp-mfa.js';
import {
  createMaturityModelInTransaction,addMaturityDomainInTransaction,
  setMaturityLevelInTransaction,publishMaturityVersionInTransaction,
} from '../apps/api/src/maturity-models.js';
import {
  setMaturityPolicyInTransaction,createMaturityAssessmentInTransaction,
  rateMaturityDomainInTransaction,getMaturityAssessmentInTransaction,
  listMaturityAssessments,listMaturityDomainHistory,
} from '../apps/api/src/maturity-assessments.js';
import {
  submitMaturityAssessmentInTransaction,reviewMaturityAssessmentInTransaction,
  listMaturityReviewHistory,listPendingMaturityReviews,
} from '../apps/api/src/maturity-assessment-reviews.js';

const delay=ms=>new Promise(resolve=>setTimeout(resolve,ms));
const waitFor=async(action,label,timeout=14000)=>{
  const until=Date.now()+timeout;
  let last=null;
  while(Date.now()<until){
    try{const result=await action();if(result)return result;}catch(error){last=error;}
    await delay(90);
  }
  throw new Error('Timeout: '+label+(last?' ('+last.message+')':''));
};
async function openPort(){
  const net=createNetServer();
  net.listen(0,'127.0.0.1');await once(net,'listening');
  const port=net.address().port;
  net.close();await once(net,'close');
  return port;
}
function chromePath(){
  for(const candidate of [process.env.CHROME_BIN,'google-chrome-stable','google-chrome','chromium','chromium-browser']){
    if(!candidate)continue;
    const found=spawnSync('which',[candidate],{encoding:'utf8'});
    if(found.status===0)return found.stdout.trim();
  }
  throw new Error('Chromium tidak ditemukan. Set CHROME_BIN atau pasang Chrome.');
}
class Cdp {
  constructor(socket){
    this.socket=socket;this.sequence=0;this.pending=new Map();this.errors=[];
    socket.addEventListener('message',event=>{
      let packet;
      try{packet=JSON.parse(event.data);}catch{return;}
      if(packet.method==='Runtime.consoleAPICalled'&&packet.params?.type==='error')
        this.errors.push(packet.params.args?.map(x=>x.description??x.value??'').join(' ')??'unknown error');
      if(!packet.id)return;
      const pending=this.pending.get(packet.id);
      if(!pending)return;
      clearTimeout(pending.timer);this.pending.delete(packet.id);
      if(packet.error)pending.reject(new Error(packet.error.message));
      else pending.resolve(packet.result);
    });
    socket.addEventListener('close',()=>{
      for(const pending of this.pending.values()){
        clearTimeout(pending.timer);pending.reject(new Error('Browser connection closed'));
      }
      this.pending.clear();
    });
  }
  command(method,params={}){
    const id=++this.sequence;
    return new Promise((resolve,reject)=>{
      const timer=setTimeout(()=>{
        this.pending.delete(id);reject(new Error('CDP timeout: '+method));
      },14000);
      this.pending.set(id,{resolve,reject,timer});
      this.socket.send(JSON.stringify({id,method,params}));
    });
  }
  async evaluate(expression){
    const response=await this.command('Runtime.evaluate',{
      expression,returnByValue:true,awaitPromise:true,userGesture:true,
    });
    if(response.exceptionDetails)
      throw new Error(response.exceptionDetails.text);
    return response.result?.value;
  }
  async until(expression,label){
    return waitFor(()=>this.evaluate(expression),label);
  }
  close(){this.socket.close();}
}
async function launchChromiumAttempt(){
  const profile=await mkdtemp(join(tmpdir(),'nusariksa-chromium-'));
  const child=spawn(chromePath(),[
    '--headless=new','--no-sandbox','--disable-dev-shm-usage',
    '--disable-gpu','--no-first-run','--no-default-browser-check',
    '--remote-debugging-port=0','--user-data-dir='+profile,'about:blank',
  ],{stdio:['ignore','ignore','pipe']});
  let stderr='';
  child.stderr.on('data',buf=>{stderr=(stderr+buf.toString()).slice(-2000);});
  try{
    const port=await waitFor(async()=>{
      const contents=await readFile(join(profile,'DevToolsActivePort'),'utf8');
      const value=Number(contents.split('\n')[0]);
      return Number.isSafeInteger(value)&&value>0?value:null;
    },'Chromium DevToolsActivePort',20000);
    const target=await waitFor(async()=>{
      const response=await fetch('http://127.0.0.1:'+port+'/json/list');
      const pages=await response.json();
      return pages.find(page=>page.type==='page'&&page.webSocketDebuggerUrl);
    },'Chromium page');
    const ws=new WebSocket(target.webSocketDebuggerUrl);
    await new Promise((resolve,reject)=>{
      ws.addEventListener('open',resolve,{once:true});
      ws.addEventListener('error',reject,{once:true});
    });
    const cdp=new Cdp(ws);
    await cdp.command('Page.enable');
    await cdp.command('Runtime.enable');
    return {cdp,child,profile};
  }catch(error){
    child.kill('SIGKILL');
    await delay(150);
    await rm(profile,{recursive:true,force:true}).catch(()=>{});
    throw new Error(error.message+'\n'+stderr);
  }
}
async function launchChromium(){
  let previousError;
  for(let attempt=1;attempt<=2;attempt++){
    try{return await launchChromiumAttempt();}
    catch(error){
      previousError=error;
      if(attempt===1){
        process.stderr.write('Chromium belum berhasil dimulai; mengulangi peluncuran dengan profil baru.\n');
        await delay(650);
      }
    }
  }
  throw previousError;
}
async function stopChromium(browser){
  if(!browser)return;
  browser.cdp.close();
  const stopped=browser.child.exitCode!==null;
  if(!stopped){
    const exit=once(browser.child,'exit').catch(()=>null);
    browser.child.kill('SIGTERM');
    await Promise.race([exit,delay(2500)]);
    if(browser.child.exitCode===null)browser.child.kill('SIGKILL');
  }
  await delay(100);
  await rm(browser.profile,{recursive:true,force:true}).catch(()=>{});
}
async function seed(db){
  await db.query("INSERT INTO institutions(name,kind) VALUES('Bank Uji Browser','BPR')");
  const password='LocalE2eTestOnly_2026';
  const hashed=await hashPassword(password);
  const result=await db.query(
    "INSERT INTO users(email,status,password_hash) VALUES "+
    "('browser-maker@example.test','active',$1),"+
    "('browser-reviewer@example.test','active',$1),"+
    "('browser-viewer@example.test','active',$1),"+
    "('browser-admin@example.test','active',$1) RETURNING id,email",[hashed],
  );
  const users=Object.fromEntries(result.rows.map(u=>[u.email.split('@')[0].split('-')[1],u.id]));
  await db.query(
    "INSERT INTO user_roles(user_id,role) VALUES "+
    "($1,'IT_OFFICER'),($2,'REVIEWER'),($3,'VIEWER'),($4,'SUPER_ADMIN')",
    [users.maker,users.reviewer,users.viewer,users.admin],
  );
  const builtin=await db.query('SELECT ensure_referenced_control_catalog($1) AS version_id',[users.admin]);
  assert.ok(builtin.rows[0].version_id);
  const generalAssessment=await createAssessmentInTransaction(db,{
    actorId:users.maker,title:'Asesmen Kontrol TI Baseline 2026',
    periodStart:'2026-01-01',periodEnd:'2026-12-31',
  });
  const model=await createMaturityModelInTransaction(db,{
    actorId:users.maker,code:'BROWSER_MAT',title:'Maturitas internal browser',
    methodologyReference:'Rubrik internal untuk E2E tanpa klaim OJK',
  });
  const versionId=model.currentVersion.id;
  const domains=[];
  for(const [code,title] of [['GOV_E2E','Tata Kelola TI'],['SEC_E2E','Keamanan TI']]){
    const domain=await addMaturityDomainInTransaction(db,{
      actorId:users.maker,versionId,code,title,
    });
    domains.push(domain.id);
    for(let level=0;level<=5;level++)
      await setMaturityLevelInTransaction(db,{
        actorId:users.maker,domainId:domain.id,level,
        criterion:'Kriteria uji browser pada Level '+level+' untuk domain '+code+'.',
      });
  }
  await setMaturityPolicyInTransaction(db,{
    actorId:users.maker,versionId,method:'minimum',
  });
  await publishMaturityVersionInTransaction(db,{actorId:users.maker,versionId});
  const assessment=await createMaturityAssessmentInTransaction(db,{
    actorId:users.maker,modelVersionId:versionId,title:'Uji maker checker browser',
    periodStart:'2026-01-01',periodEnd:'2026-12-31',
  });
  for(const [index,domainId] of domains.entries())
    await rateMaturityDomainInTransaction(db,{
      actorId:users.maker,assessmentId:assessment.id,domainId,
      level:index+1,expectedRevision:0,
      justification:'Hasil awal diperiksa melalui browser dengan data uji internal.',
    });
  return {password,assessmentId:assessment.id,generalAssessmentId:generalAssessment.id,domains};
}
async function runBrowser(base,db,fixture,desktopOptions){
  const browser=desktopOptions?await launchDesktop(base,{Cdp,waitFor,delay,openPort,...desktopOptions}):await launchChromium();
  const c=browser.cdp;
  const evalJs=js=>c.evaluate(js);
  const until=(js,label)=>c.until(js,label);
  async function login(role){
    await until("document.getElementById('login-screen') && !document.getElementById('login-screen').hidden",'login screen');
    await evalJs("document.getElementById('login-email').value='browser-"+role+"@example.test';"+
      "document.getElementById('login-password').value="+JSON.stringify(fixture.password)+";"+
      "document.getElementById('login-form').requestSubmit()");
    await until("document.getElementById('app-screen') && !document.getElementById('app-screen').hidden",'app after '+role+' login');
  }
  async function openMaturity(){
    try{
      await until("document.getElementById('maturity-assessments-menu') && !document.getElementById('maturity-assessments-menu').hidden",'maturity navigation');
    }catch(error){
      const diagnostic=await evalJs("(async()=>({loginVisible:!document.getElementById('login-screen').hidden,appVisible:!document.getElementById('app-screen').hidden,notice:document.getElementById('app-notice').textContent,loginError:document.getElementById('login-error').textContent,permissions:await fetch('/auth/permissions').then(async r=>({status:r.status,body:await r.text()})),assessments:await fetch('/assessments').then(async r=>({status:r.status,body:await r.text()})),missing:['ma-review-form','ma-review-queue-panel','ma-review-state','ma-review-queue','ma-submit','ma-review-history'].filter(id=>!document.getElementById(id)),menuHidden:document.getElementById('maturity-assessments-menu')?.hidden}))()");
      throw new Error(error.message+' | browser: '+JSON.stringify(diagnostic)+' | console: '+c.errors.join(' | '));
    }
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('maturity-assessments-menu').click()");
    try{
      await until("document.getElementById('ma-detail') && !document.getElementById('ma-detail').hidden",'maturity details');
    }catch(error){
      const info=await evalJs("(async()=>({pageHidden:document.getElementById('page-maturity-assessments').hidden,message:document.getElementById('ma-message').textContent,selected:document.getElementById('ma-assessment-select').value,options:[...document.getElementById('ma-assessment-select').options].map(x=>x.textContent),list:await fetch('/maturity-assessments').then(async r=>({status:r.status,body:await r.text()})),detail:await fetch('/maturity-assessments/'+document.getElementById('ma-assessment-select').value).then(async r=>({status:r.status,body:await r.text()}))}))()");
      throw new Error(error.message+' | maturity: '+JSON.stringify(info));
    }
  }
  async function openPadk(){
    await until("!document.getElementById('padk-preparations-menu').hidden",'PADK preparation navigation');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('padk-preparations-menu').click()");
    await until("!document.getElementById('page-padk-preparations').hidden",'PADK preparation workspace');
  }
  async function logout(){
    await evalJs("document.getElementById('logout-button').click()");
    await until("document.getElementById('login-screen') && !document.getElementById('login-screen').hidden",'logout');
  }
  try{
    if(desktopOptions)await checkDesktopIsolation(browser,base);
    else await c.command('Page.navigate',{url:base+'/'});
    // A real first-use flow: admin invitation, user activation, role assignment, first PADK form.
    // Password is masked by default and user can toggle visibility without submitting.
    await until("document.getElementById('login-screen') && !document.getElementById('login-screen').hidden",
      'login screen ready for visibility control');
    await until("document.querySelector('.brand-light .brand-lockup').complete && "+
      "document.querySelector('.brand-light .brand-lockup').naturalWidth>0",
      'logo resmi layar masuk berhasil dimuat');
    assert.equal(await evalJs("document.querySelector('.sidebar-brand .brand-lockup').getAttribute('src')"),
      '/assets/brand/nusariksa-primary.svg');
    assert.equal(await evalJs("document.querySelector('link[rel=icon]').getAttribute('href')"),
      '/assets/brand/nusariksa-icon.svg');
    assert.equal(await evalJs("document.getElementById('login-password').type"),'password');
    await evalJs("document.querySelector('[data-password-toggle=login-password]').click()");
    assert.equal(await evalJs("document.getElementById('login-password').type"),'text');
    await evalJs("document.querySelector('[data-password-toggle=login-password]').click()");
    assert.equal(await evalJs("document.getElementById('login-password').type"),'password');
    await login('admin');
    // Test-only automation for accessible assessment dialogs (other native
    // confirmation prompts are intentionally unaffected).
    await evalJs("window.__nrActionDialogCount=0;"+
      "window.__nrActionDialogObserver=new MutationObserver(()=>{"+
      "const dlg=document.getElementById('nr-action-dialog');"+
      "if(dlg?.open){window.__nrActionDialogCount++;"+
      "document.getElementById('nr-action-accept')?.click();}});"+
      "window.__nrActionDialogObserver.observe(document.body,{childList:true,subtree:true});");
    await until("!document.getElementById('admin-setup-menu').hidden",
      'administrator setup navigation');
    await evalJs("document.getElementById('first-run-action').click()");
    await until("!document.getElementById('page-admin-onboarding').hidden",
      'administrator onboarding screen');
    // Admin user list is loaded asynchronously; submitting while disabled is intentionally ignored.
    await until("!document.getElementById('admin-invite-submit').disabled",
      'administrator invitation form is ready');
    await evalJs("document.getElementById('admin-invite-email').value='browser-newstaff@example.test';"+
      "document.getElementById('admin-invite-form').requestSubmit()");
    await until("!document.getElementById('admin-invite-result').hidden",
      'one-time invitation created');
    const inviteToken=await evalJs("document.getElementById('admin-invite-token').textContent");
    assert.match(inviteToken,/^[A-Za-z0-9_-]{43}$/);
    await logout();
    await evalJs("document.getElementById('activation-open').click()");
    await until("!document.getElementById('activation-form').hidden",
      'account activation visible');
    assert.equal(await evalJs("document.getElementById('login-welcome').hidden"),true);
    assert.equal(await evalJs("document.getElementById('login-help').hidden"),true);
    assert.equal(await evalJs("document.getElementById('activation-password-step').hidden"),true);
    await evalJs("document.getElementById('activation-token').value='bad';"+
      "document.getElementById('activation-token').dispatchEvent(new Event('input',{bubbles:true}));"+
      "document.getElementById('activation-next').click()");
    assert.equal(await evalJs("document.getElementById('activation-token-status').textContent.includes('3 dari 43')"),true);
    assert.equal(await evalJs("document.getElementById('activation-message').textContent.includes('43 karakter')"),true);
    assert.equal(await evalJs("document.getElementById('activation-token-step').hidden"),false);
    await evalJs("document.getElementById('activation-token').value="+JSON.stringify(inviteToken)+";"+
      "document.getElementById('activation-token').dispatchEvent(new Event('input',{bubbles:true}));"+
      "document.getElementById('activation-next').click()");
    assert.equal(await evalJs("document.getElementById('activation-token-status').dataset.validity"),'valid');
    assert.equal(await evalJs("document.getElementById('activation-token-step').hidden"),true);
    assert.equal(await evalJs("document.getElementById('activation-password-step').hidden"),false);
    assert.equal(await evalJs("document.getElementById('activation-submit').disabled"),true);
    await evalJs("document.getElementById('activation-password').value="+JSON.stringify(fixture.password)+";"+
      "document.getElementById('activation-password').dispatchEvent(new Event('input',{bubbles:true}));"+
      "document.getElementById('activation-confirm').value='NotTheSamePassword';"+
      "document.getElementById('activation-confirm').dispatchEvent(new Event('input',{bubbles:true}))");
    assert.equal(await evalJs("document.getElementById('activation-submit').disabled"),true);
    assert.equal(await evalJs("document.getElementById('activation-confirm').getAttribute('aria-invalid')"),'true');
    await evalJs("document.getElementById('activation-confirm').value="+JSON.stringify(fixture.password)+";"+
      "document.getElementById('activation-confirm').dispatchEvent(new Event('input',{bubbles:true}));"+
      "document.querySelector('[data-password-toggle=activation-password]').click()");
    assert.equal(await evalJs("document.getElementById('activation-password').type"),'text');
    assert.equal(await evalJs("document.getElementById('activation-submit').disabled"),false);
    await evalJs("document.getElementById('activation-form').requestSubmit()");
    await until("!document.getElementById('activation-success').hidden",
      'invited staff activated');
    assert.equal(await evalJs("document.getElementById('login-welcome').hidden"),false);
    await login('newstaff');
    await until("document.getElementById('dashboard-access') && !document.getElementById('dashboard-access').hidden",
      'staff blocked from assessment before role');
    assert.equal(await evalJs("document.getElementById('padk-preparations-menu').hidden"),true);
    await logout();
    assert.equal(await evalJs("document.getElementById('activation-success').hidden"),true);
    await login('admin');
    await evalJs("document.getElementById('admin-setup-menu').click()");
    await until("document.getElementById('admin-users-list').textContent.includes('browser-newstaff@example.test')",
      'new staff visible for role grant');
    await evalJs("(()=>{const row=[...document.querySelectorAll('.onboard-user-row')]"+
      ".find(x=>x.textContent.includes('browser-newstaff@example.test'));"+
      "const select=row.querySelector('select');select.value='IT_OFFICER';"+
      "row.querySelector('button').click();})()");
    await until("document.getElementById('admin-users-list').textContent.includes('IT_OFFICER')",
      'IT officer role granted');
    await logout();
    await login('newstaff');
    await until("!document.getElementById('first-run-card').hidden",
      'new staff starting point visible');
    await evalJs("document.getElementById('first-run-action').click()");
    await until("!document.getElementById('page-padk-preparations').hidden",
      'first PADK workspace reachable from CTA');
    await until("!document.getElementById('pdk-first-run').hidden",
      'first assessment empty state visible');
    assert.equal(await evalJs("document.querySelectorAll('#page-padk-preparations #pdk-create-toggle').length"),1);
    assert.equal(await evalJs("document.querySelector('#page-padk-preparations .pdk-user-journey').closest('#pdk-detail').hidden"),true);
    await until("!document.getElementById('pdk-create-toggle').disabled",'PADK list ready');
    await evalJs("document.getElementById('pdk-create-toggle').click()");
    assert.equal(await evalJs("document.getElementById('pdk-create-dialog').open"),true);
    assert.equal(await evalJs("document.activeElement.id"),'pdk-category');
    await c.command('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
    assert.equal(await evalJs("document.getElementById('pdk-create-dialog').getBoundingClientRect().width<=innerWidth"),true);
    assert.equal(await evalJs("getComputedStyle(document.querySelector('#pdk-create-form .workspace-date-grid')).gridTemplateColumns.split(' ').length"),1);
    await c.command('Emulation.clearDeviceMetricsOverride');
    assert.equal(await evalJs("document.getElementById('pdk-category').value"),'');
    assert.equal(await evalJs("document.getElementById('pdk-period-end').value.endsWith('-12-31')"),true);
    assert.equal(await evalJs("document.getElementById('pdk-period-start').value.endsWith('-01-01')"),true);
    assert.equal(await evalJs("document.getElementById('pdk-title').value.includes('Penilaian Maturitas Keamanan Siber')"),true);
    await evalJs("document.getElementById('pdk-category').value='2';"+
      "document.getElementById('pdk-category').dispatchEvent(new Event('change',{bubbles:true}))");
    assert.equal(await evalJs("document.getElementById('pdk-category-help').textContent.includes('60 indikator')"),true);
    await evalJs("document.getElementById('pdk-title').value='Nama khusus lembaga';"+
      "document.getElementById('pdk-title').dispatchEvent(new Event('input',{bubbles:true}));"+
      "document.getElementById('pdk-period-end').value='2027-12-31';"+
      "document.getElementById('pdk-period-end').dispatchEvent(new Event('change',{bubbles:true}))");
    assert.equal(await evalJs("document.getElementById('pdk-title').value"),'Nama khusus lembaga');
    await evalJs("document.getElementById('pdk-title-suggest').click()");
    assert.equal(await evalJs("document.getElementById('pdk-title').value.endsWith('2027')"),true);
    await evalJs("document.getElementById('pdk-create-cancel').click()");
    assert.equal(await evalJs("document.getElementById('pdk-create-dialog').open"),false);
    assert.equal(await evalJs("document.activeElement.id"),'pdk-create-toggle');
    await evalJs("document.getElementById('pdk-create-toggle').click()");
    assert.equal(await evalJs("document.getElementById('pdk-category').value"),'');
    await c.command('Input.dispatchKeyEvent',{type:'keyDown',key:'Escape',code:'Escape',windowsVirtualKeyCode:27});
    await c.command('Input.dispatchKeyEvent',{type:'keyUp',key:'Escape',code:'Escape',windowsVirtualKeyCode:27});
    await until("!document.getElementById('pdk-create-dialog').open",'Escape closes PADK creation dialog');
    await logout();
    await login('maker');

    // Akun yang sudah aktif mendapat rubrik NusaRiksa terbit tanpa konfigurasi manual.
    // Form penilaian memilih metodologi tersebut secara otomatis.
    await until("!document.getElementById('maturity-assessments-menu').hidden",
      'menu penilaian maturitas');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('maturity-assessments-menu').click()");
    await until("!document.getElementById('ma-create-toggle').hidden",
      'tombol buat penilaian maturitas');
    await evalJs("document.getElementById('ma-create-toggle').click()");
    await until("document.getElementById('ma-create-model').selectedOptions[0]?.textContent.includes('NUSARIKSA_INTERNAL') && "+
      "!!document.getElementById('ma-create-version').value",
      'rubrik maturitas internal terpilih otomatis');
    assert.equal(await evalJs("document.getElementById('ma-create-title').value.includes('Penilaian Maturitas TI Internal')"),true);
    const defaultVersion=await evalJs("document.getElementById('ma-create-version').value");
    const defaultCount=await db.query(
      'SELECT count(*)::int AS domains FROM maturity_domains WHERE version_id=$1',
      [defaultVersion],
    );
    assert.equal(defaultCount.rows[0].domains,6);
    assert.equal(await evalJs("document.getElementById('ma-create-start').value.length"),10);
    assert.equal(await evalJs("document.getElementById('ma-create-end').value.length"),10);

    await until("!document.getElementById('recovery-menu').hidden",'recovery navigation');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('recovery-menu').click()");
    await until("!document.getElementById('ti-recovery-create').hidden",'recovery create action');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('ti-recovery-create').click()");
    await until("document.getElementById('ti-recovery-dialog').open",'recovery plan dialog');
    assert.equal(await evalJs("document.querySelectorAll('#ti-recovery-form .recovery-form-section').length"),4);
    assert.equal(await evalJs("document.getElementById('ti-recovery-field-rto').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-recovery-field-rpo').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-recovery-field-owner').value"),'');
    await evalJs("document.getElementById('ti-recovery-template').value='cbs';"+
      "document.getElementById('ti-recovery-use-template').click()");
    assert.equal(await evalJs("document.getElementById('ti-recovery-field-service').value.includes('Core Banking')"),true);
    assert.equal(await evalJs("document.getElementById('ti-recovery-field-rto').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-recovery-field-rpo').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-recovery-field-owner').value"),'');
    await evalJs("document.getElementById('ti-recovery-field-plan-code').value='BCP-BROWSER-01';"+
      "document.getElementById('ti-recovery-field-service').value='Layanan CBS dan transaksi';"+
      "document.getElementById('ti-recovery-field-scenario').value='Server basis data utama tidak tersedia selama jam layanan.';"+
      "document.getElementById('ti-recovery-field-impact').value='Transaksi dan pembukuan nasabah tidak dapat diproses.';"+
      "document.getElementById('ti-recovery-field-activation').value='Aktivasi setelah konfirmasi gangguan dari petugas TI.';"+
      "document.getElementById('ti-recovery-field-owner').value='Petugas TI';"+
      "document.getElementById('ti-recovery-field-steps').value='Identifikasi sumber gangguan, pulihkan data, verifikasi layanan, dan rekonsiliasi.';"+
      "document.getElementById('ti-recovery-field-rto').value='180';"+
      "document.getElementById('ti-recovery-field-rpo').value='60';"+
      "document.getElementById('ti-recovery-form').requestSubmit()");
    await until("!document.getElementById('ti-recovery-detail').hidden && "+
      "document.getElementById('ti-recovery-values').textContent.includes('BCP-BROWSER-01')",
      'recovery plan persisted');
    const recoveryRow=await db.query("SELECT id,rto_minutes,rpo_minutes FROM ti_recovery_plans WHERE plan_code='BCP-BROWSER-01'");
    assert.equal(recoveryRow.rowCount,1);assert.equal(recoveryRow.rows[0].rto_minutes,180);
    assert.equal(await evalJs("document.getElementById('ti-recovery-detail-summary').textContent.includes('Layanan CBS dan transaksi')"),true);
    assert.equal(await evalJs("document.querySelectorAll('#ti-recovery-values .recovery-detail-section').length"),3);
    assert.equal(await evalJs("document.querySelector('#ti-recovery-list .recovery-record-action')!==null"),true);
    await evalJs("document.getElementById('ti-recovery-add-exercise').click()");
    await until("document.getElementById('ti-recovery-exercise-dialog').open",'recovery exercise dialog');
    assert.equal(await evalJs("document.querySelectorAll('#ti-recovery-exercise-form .recovery-form-section').length"),3);
    assert.equal(await evalJs("document.getElementById('ti-recovery-test-date').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-recovery-test-type').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-recovery-test-outcome').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-recovery-exercise-form').checkValidity()"),false);
    await evalJs("document.getElementById('ti-recovery-test-date').value='2026-01-15';"+
      "document.getElementById('ti-recovery-test-type').value='restore';"+
      "document.getElementById('ti-recovery-test-rto').value='120';"+
      "document.getElementById('ti-recovery-test-rpo').value='30';"+
      "document.getElementById('ti-recovery-test-outcome').value='passed';"+
      "document.getElementById('ti-recovery-test-outcome').dispatchEvent(new Event('change'));"+
      "document.getElementById('ti-recovery-test-summary').value='Data sintetis dipulihkan dan diuji melalui prosedur validasi.';"+
      "document.getElementById('ti-recovery-test-evidence').value='BA-UJI-BROWSER-01';"+
      "document.getElementById('ti-recovery-exercise-form').requestSubmit()");
    await until("document.getElementById('ti-recovery-exercises').textContent.includes('BA-UJI-BROWSER-01')",
      'recovery exercise persisted');
    assert.equal(await evalJs("document.getElementById('ti-recovery-next-step').textContent.includes('1 catatan pengujian')"),true);
    assert.equal((await db.query("SELECT count(*)::int n FROM ti_recovery_exercises WHERE plan_id=$1",
      [recoveryRow.rows[0].id])).rows[0].n,1);
    await evalJs("window.confirm=()=>true;document.getElementById('ti-recovery-archive').click()");
    await until("document.getElementById('ti-recovery-values').textContent.includes('BCP-BROWSER-01') && "+
      "document.getElementById('ti-recovery-archive').hidden",
      'recovery plan archived');
    await until("!document.getElementById('vendor-menu').hidden",'vendor management navigation');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('vendor-menu').click()");
    await until("!document.getElementById('ti-vendors-create').hidden",'vendor creation action');
    await until("document.getElementById('ti-vendors-active-count').textContent==='0'",
      'vendor attention overview loaded');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('ti-vendors-create').click()");
    await until("document.getElementById('ti-vendors-dialog').open",'new vendor dialog');
    assert.equal(await evalJs("document.getElementById('ti-vendor-code').value"),'AUTO');
    await evalJs("document.getElementById('ti-vendor-code').value='VND-BROWSER-01';"+
      "document.getElementById('ti-vendor-name').value='Penyedia layanan pengujian CBS';"+
      "document.getElementById('ti-vendor-category').value='core_banking';"+
      "document.getElementById('ti-vendor-criticality').value='high';"+
      "document.getElementById('ti-vendor-pic').value='Petugas TI';"+
      "document.getElementById('ti-vendors-form').requestSubmit()");
    await until("!document.getElementById('ti-vendors-detail').hidden && "+
      "document.getElementById('ti-vendors-detail-values').textContent.includes('VND-BROWSER-01')",
      'vendor persisted and detail opened');
    const vendorRow=await db.query("SELECT id FROM ti_vendors WHERE vendor_code='VND-BROWSER-01'");
    assert.equal(vendorRow.rowCount,1);
    const vendorStart=new Date(Date.now()-60*86400000).toISOString().slice(0,10);
    const vendorReviewStart=new Date(Date.now()-30*86400000).toISOString().slice(0,10);
    const vendorEnd=new Date(Date.now()+20*86400000).toISOString().slice(0,10);
    await until("!document.getElementById('ti-vendors-save').disabled",'vendor creation finished');
    await evalJs("document.getElementById('ti-vendors-add-contract').click()");
    await until("document.getElementById('ti-vendors-contract-dialog').open",'vendor contract dialog');
    assert.equal(await evalJs("document.getElementById('ti-vendor-contract-code').value"),'AUTO');
    await evalJs("document.getElementById('ti-vendor-contract-code').value='CTR-BROWSER-01';"+
      "document.getElementById('ti-vendor-contract-service').value='Layanan CBS dan SLA';"+
      "document.getElementById('ti-vendor-contract-reference').value='PKS-TEST-2026';"+
      "document.getElementById('ti-vendor-contract-start').value="+JSON.stringify(vendorStart)+";"+
      "document.getElementById('ti-vendor-contract-end').value="+JSON.stringify(vendorEnd)+";"+
      "document.getElementById('ti-vendor-contract-uptime').value='99.5';"+
      "document.getElementById('ti-vendor-contract-response').value='4';"+
      "document.getElementById('ti-vendors-contract-form').requestSubmit()");
    await until("!document.getElementById('ti-vendors-contract-detail').hidden && "+
      "document.getElementById('ti-vendors-contract-values').textContent.includes('CTR-BROWSER-01')",
      'contract persisted with service and SLA');
    assert.equal(await evalJs("document.getElementById('ti-vendors-contract-values').textContent.includes('Berakhir dalam 30 hari')"),true);
    await until("document.getElementById('ti-vendors-expiring-count').textContent==='1' && "+
      "document.getElementById('ti-vendors-alert-list').textContent.includes('CTR-BROWSER-01')",
      'upcoming contract appears in attention list');
    const contractRow=await db.query("SELECT id,vendor_id,sla_uptime_target FROM ti_vendor_contracts "+
      "WHERE contract_code='CTR-BROWSER-01'");
    assert.equal(contractRow.rowCount,1);
    assert.equal(contractRow.rows[0].vendor_id,vendorRow.rows[0].id);
    assert.equal(Number(contractRow.rows[0].sla_uptime_target),99.5);
    await until("!document.getElementById('ti-vendors-contract-save').disabled",'contract creation finished');
    await evalJs("document.getElementById('ti-vendors-add-review').click()");
    await until("document.getElementById('ti-vendors-review-dialog').open",'service review dialog');
    await evalJs("document.getElementById('ti-vendor-review-start').value="+
      JSON.stringify(vendorReviewStart)+";"+
      "document.getElementById('ti-vendor-review-end').value="+
      JSON.stringify(new Date().toISOString().slice(0,10))+";"+
      "document.getElementById('ti-vendor-review-uptime').value='99.2';"+
      "document.getElementById('ti-vendor-review-response').value='6';"+
      "document.getElementById('ti-vendor-review-summary').value='Waktu respons dan ketersediaan perlu perbaikan dan verifikasi vendor.';"+
      "document.getElementById('ti-vendors-review-form').requestSubmit()");
    await until("document.getElementById('ti-vendors-reviews').textContent.includes('Di bawah target numerik')",
      'vendor SLA review saved and compared');
    const vendorReviews=await db.query('SELECT sla_result FROM ti_vendor_service_reviews WHERE contract_id=$1',
      [contractRow.rows[0].id]);
    assert.equal(vendorReviews.rowCount,1);
    assert.equal(vendorReviews.rows[0].sla_result,'below_targets');
    await until("document.getElementById('ti-vendors-unevaluated-count').textContent==='0'",
      'vendor review removed from unevaluated count');
    await until("!document.getElementById('ti-vendors-review-save').disabled && "+
      "document.querySelector('#ti-vendors-alert-list button')",
      'vendor review mutation and detail reload finished');
    await evalJs("document.querySelector('dialog.nr-record-detail-dialog[open]')?.close();"+
      "document.querySelector('#ti-vendors-alert-list button').click()");
    await until("document.querySelector('[data-record-detail-id=ti-vendors-detail]').open && "+
      "!document.getElementById('ti-vendors-contract-detail').hidden && "+
      "!document.getElementById('ti-vendors-edit-contract').hidden && "+
      "!document.getElementById('ti-vendors-contract-save').disabled && "+
      "document.getElementById('ti-vendors-contract-values').textContent.includes('CTR-BROWSER-01')",
      'alert deep-link opens actionable vendor and contract detail');
    await evalJs("document.getElementById('ti-vendors-edit-contract').click()");
    await until("document.getElementById('ti-vendors-contract-dialog').open",'end contract dialog');
    await evalJs("document.getElementById('ti-vendor-contract-status').value='ended';"+
      "document.getElementById('ti-vendors-contract-form').requestSubmit()");
    await until("document.getElementById('ti-vendors-contract-values').textContent.includes('Diakhiri')",
      'vendor contract ended');
    await until("!document.getElementById('ti-vendors-archive-contract').disabled",'contract update finished');
    await evalJs("window.confirm=()=>true;document.getElementById('ti-vendors-archive-contract').click()");
    await until("document.getElementById('ti-vendors-contract-values').textContent.includes('Diarsipkan')",
      'vendor contract archive retains reviews');
    await until("!document.getElementById('ti-vendors-archive').disabled",'contract archival finished');
    await evalJs("window.confirm=()=>true;document.getElementById('ti-vendors-archive').click()");
    await until("document.getElementById('ti-vendors-detail-values').textContent.includes('Diarsipkan')",
      'vendor archived with contracts and reviews');
    assert.equal((await db.query('SELECT count(*)::int n FROM ti_vendor_change_events WHERE vendor_id=$1',
      [vendorRow.rows[0].id])).rows[0].n,5);
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('asset-menu').click()");
    // Real inventory browser journey: create, persist, edit, filter, archive, audit.
    await until("!document.getElementById('asset-menu').hidden",'asset register navigation');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('asset-menu').click()");
    await until("!document.getElementById('ti-assets-create').hidden",'asset register create ready');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('ti-assets-create').click()");
    await until("document.getElementById('ti-assets-dialog').open",'asset creation form');
    assert.equal(await evalJs("document.querySelectorAll('#ti-assets-form .asset-form-section').length"),3);
    assert.equal(await evalJs("document.getElementById('ti-asset-suggest-code').hidden"),true);
    assert.equal(await evalJs("document.getElementById('ti-asset-code').value"),'AUTO');
    assert.equal(await evalJs("document.getElementById('ti-asset-code').readOnly"),true);
    assert.equal(await evalJs("document.getElementById('ti-asset-kind').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-asset-criticality').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-assets-form').checkValidity()"),false);
    await until("document.getElementById('ti-asset-title').getAttribute('aria-invalid')==='true' && "+
      "!!document.getElementById('ti-asset-title-validation')",'field-level error is visible');
    // Earlier E2E flows automatically approve confirmation dialogs. Disable
    // that observer here so this test exercises both real user decisions.
    await evalJs("window.__nrActionDialogObserver.disconnect()");
    await evalJs("document.getElementById('ti-asset-title').value='Draf sementara';"+
      "document.getElementById('ti-assets-cancel').click()");
    await until("document.getElementById('nr-action-dialog')?.open",'discard draft confirmation');
    assert.equal(await evalJs("document.getElementById('ti-assets-dialog').open"),true);
    await evalJs("document.querySelector('#nr-action-dialog .button-outline').click()");
    await until("!document.getElementById('nr-action-dialog') && "+
      "document.getElementById('ti-assets-dialog').open",'kept draft after cancelling discard');
    assert.equal(await evalJs("document.getElementById('ti-asset-title').value"),'Draf sementara');
    await evalJs("document.getElementById('ti-assets-cancel').click()");
    await until("document.getElementById('nr-action-dialog')?.open",'second discard request');
    await evalJs("document.getElementById('nr-action-accept').click()");
    await until("!document.getElementById('ti-assets-dialog').open",'discard confirmed');
    await evalJs("document.getElementById('ti-assets-create').click()");
    await until("document.getElementById('ti-assets-dialog').open",'asset creation reopened');
    await evalJs("window.__nrActionDialogObserver.observe(document.body,{childList:true,subtree:true})");
    await evalJs("document.getElementById('ti-asset-kind').value='server';"+
      "document.getElementById('ti-asset-kind').dispatchEvent(new Event('change'))");
    assert.equal(await evalJs("document.getElementById('ti-asset-kind-hint').textContent.includes('core banking')"),true);
    await evalJs("document.getElementById('ti-asset-criticality').value='high';"+
      "document.getElementById('ti-asset-criticality').dispatchEvent(new Event('change'))");
    assert.equal(await evalJs("document.getElementById('ti-asset-criticality-hint').textContent.includes('transaksi')"),true);
    await evalJs("document.getElementById('ti-asset-code').value='SRV-BROWSER-01';"+
      "document.getElementById('ti-asset-title').value='Server Browser Uji';"+
      "document.getElementById('ti-asset-owner').value='IT Internal';"+
      "document.getElementById('ti-asset-location').value='Ruang Server';"+
      "document.getElementById('ti-asset-criticality').value='high';"+
      "document.getElementById('ti-assets-form').requestSubmit()");
    await until("!document.getElementById('ti-assets-detail').hidden && "+
      "document.getElementById('ti-assets-detail-values').textContent.includes('SRV-BROWSER-01')",
      'asset persisted and detail visible');
    const assetId=(await db.query(
      "SELECT id FROM ti_assets WHERE asset_code='SRV-BROWSER-01'")).rows[0].id;
    assert.ok(assetId);
    assert.equal(await evalJs("document.getElementById('ti-assets-detail-summary').textContent.includes('Server Browser Uji')"),true);
    assert.equal(await evalJs("document.querySelector('#ti-assets-list .asset-record-action').textContent.includes('Lihat rincian')"),true);
    await until("!document.getElementById('ti-assets-save').disabled",'asset creation finished');
    await evalJs("document.getElementById('ti-assets-edit').click()");
    await until("document.getElementById('ti-assets-dialog').open",'asset editing form');
    await evalJs("document.getElementById('ti-asset-owner').value='Tim Sistem Informasi';"+
      "document.getElementById('ti-assets-form').requestSubmit()");
    await until("document.getElementById('ti-assets-detail-values').textContent.includes('Tim Sistem Informasi')",
      'asset edit persisted in browser');
    assert.equal((await db.query('SELECT revision,owner_name FROM ti_assets WHERE id=$1',[assetId])).rows[0].revision,2);
    await until("!document.getElementById('ti-assets-archive').disabled",'asset update finished');
    await evalJs("window.confirm=()=>true;document.getElementById('ti-assets-archive').click()");
    await until("document.getElementById('ti-assets-detail-values').textContent.includes('Diarsipkan')",
      'asset archived without deletion');
    assert.equal((await db.query('SELECT archived_at IS NOT NULL AS archived FROM ti_assets WHERE id=$1',
      [assetId])).rows[0].archived,true);
    assert.equal((await db.query('SELECT count(*)::int AS n FROM ti_asset_events WHERE asset_id=$1',
      [assetId])).rows[0].n,3);
    await evalJs("document.getElementById('ti-assets-status').value='archived';"+
      "document.getElementById('ti-assets-status').dispatchEvent(new Event('change'))");
    await until("document.querySelectorAll('#ti-assets-list .ti-asset-item').length===1",
      'archived assets filter');
    // Create one active asset to exercise the actual risk-to-asset foreign key in the browser.
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('ti-assets-create').click()");
    await until("document.getElementById('ti-assets-dialog').open",'second asset form');
    assert.equal(await evalJs("document.getElementById('ti-asset-criticality').value"),'');
    await evalJs("document.getElementById('ti-asset-code').value='SRV-RISK-E2E';"+
      "document.getElementById('ti-asset-kind').value='server';"+
      "document.getElementById('ti-asset-criticality').value='high';"+
      "document.getElementById('ti-asset-title').value='Server Aset Risiko Browser';"+
      "document.getElementById('ti-asset-owner').value='Bagian TI';"+
      "document.getElementById('ti-asset-location').value='Ruang Server';"+
      "document.getElementById('ti-assets-form').requestSubmit()");
    await until("document.getElementById('ti-assets-detail-values').textContent.includes('SRV-RISK-E2E')",
      'second asset persisted');
    const riskAsset=(await db.query("SELECT id FROM ti_assets WHERE asset_code='SRV-RISK-E2E'")).rows[0].id;
    await until("!document.getElementById('risk-menu').hidden",'risk register navigation');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('risk-menu').click()");
    await until("!document.getElementById('ti-risks-register-panel').hidden",
      'bank starter register shown first');
    assert.equal(await evalJs("document.getElementById('ti-risk-starting-panel').open"),false);
    await evalJs("document.getElementById('ti-risk-starting-panel').open=true");
    await until("document.querySelectorAll('#ti-risk-starting-list .risk-starting-item').length===40",
      '40 saved bank starter entries');
    assert.equal(await evalJs("document.getElementById('ti-risk-reference-panel').hidden"),true);
    assert.equal((await db.query("SELECT count(*)::int AS n FROM ti_risk_reference_register")).rows[0].n,40);
    assert.equal((await db.query("SELECT count(*)::int AS n FROM ti_risks")).rows[0].n,0);
    // Exercise the actual discard decision, rather than racing the global auto-accept observer.
    await evalJs("window.__nrActionDialogObserver.disconnect()");
    await evalJs("document.querySelector('#ti-risk-starting-list .risk-starting-item button').click()");
    await until("document.getElementById('ti-risks-dialog').open",
      'starter entry opens an unscored record');
    assert.equal(await evalJs("document.getElementById('ti-risk-title').value.length>0"),true);
    assert.equal(await evalJs("document.getElementById('ti-risk-code').value==='AUTO'"),true);
    assert.equal(await evalJs("document.getElementById('ti-risk-likelihood').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-risk-impact').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-risk-pic').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-risk-due-date').value"),'');
    await evalJs("document.getElementById('ti-risks-cancel').click()");
    await until("document.getElementById('nr-action-dialog')?.open",'risk draft discard confirmation');
    assert.equal(await evalJs("document.getElementById('ti-risks-dialog').open"),true);
    await evalJs("document.getElementById('nr-action-accept').click()");
    await until("!document.getElementById('nr-action-dialog') && "+
      "!document.getElementById('ti-risks-dialog').open",'risk draft discarded and dialogs closed');
    assert.equal((await db.query("SELECT count(*)::int AS n FROM ti_risks")).rows[0].n,0);
    await evalJs("window.__nrActionDialogObserver.observe(document.body,{childList:true,subtree:true})");
    await evalJs("document.getElementById('ti-risks-show-references').click()");
    await until("!document.getElementById('ti-risk-reference-panel').hidden",
      'reference catalog opened');
    assert.equal(await evalJs("document.querySelectorAll('#ti-risk-reference-list .risk-reference-item').length"),40);
    await evalJs("document.getElementById('ti-risks-show-register').click()");

    await until("!document.getElementById('ti-risks-register-panel').hidden && "+
      "document.getElementById('ti-risk-reference-panel').hidden && "+
      "!document.getElementById('ti-risks-dialog').open && !document.getElementById('nr-action-dialog') && "+
      "!document.getElementById('ti-risks-create').hidden && "+
      "!document.getElementById('ti-risks-create').disabled && "+
      "[...document.querySelectorAll('#ti-risk-asset-id option')].some(x=>x.value==="+
      JSON.stringify(riskAsset)+")",'risk form loads real active assets');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('ti-risks-create').click()");
    await until("document.getElementById('ti-risks-dialog').open",'new risk dialog');
    assert.equal(await evalJs("document.getElementById('ti-risk-code').value"),'AUTO');
    assert.equal(await evalJs("document.getElementById('ti-risk-likelihood').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-risk-impact').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-risk-due-date').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-risk-inherent-preview').textContent.includes('Belum dihitung')"),true);
    assert.equal(await evalJs("document.getElementById('ti-risks-form').checkValidity()"),false);
    await evalJs("document.getElementById('ti-risk-example').value='CBS_GANGGUAN';"+
      "document.getElementById('ti-risk-use-example').click()");
    assert.equal(await evalJs("document.getElementById('ti-risk-title').value.includes('core banking')"),true);
    assert.equal(await evalJs("document.getElementById('ti-risk-likelihood').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-risk-impact').value"),'');
    await evalJs("document.getElementById('ti-risk-code').value='RSK-E2E-01';"+
      "document.getElementById('ti-risk-title').value='Gangguan server saat transaksi';"+
      "document.getElementById('ti-risk-scenario').value='Kegagalan server dapat menghentikan transaksi harian pada BPR.';"+
      "document.getElementById('ti-risk-asset-id').value="+JSON.stringify(riskAsset)+";"+
      "document.getElementById('ti-risk-likelihood').value='4';"+
      "document.getElementById('ti-risk-impact').value='5';"+
      "document.getElementById('ti-risk-due-date').value='2027-01-31';"+
      "document.getElementById('ti-risk-pic').value='Petugas Infrastruktur';"+
      "document.getElementById('ti-risks-form').requestSubmit()");
    await until("!document.getElementById('ti-risks-detail').hidden && "+
      "document.getElementById('ti-risks-detail-values').textContent.includes('RSK-E2E-01')",
      'risk created and detail opened');
    const riskRow=await db.query("SELECT id,asset_id,likelihood*impact AS score,"+
      "residual_likelihood FROM ti_risks WHERE risk_code='RSK-E2E-01'");
    assert.equal(riskRow.rowCount,1);
    assert.equal(riskRow.rows[0].asset_id,riskAsset);
    assert.equal(riskRow.rows[0].score,20);
    assert.equal(riskRow.rows[0].residual_likelihood,null);
    assert.equal((await db.query("SELECT state FROM ti_risk_reference_register WHERE reference_code='CBS_GANGGUAN'")).rows[0].state,'adopted');
    assert.equal((await db.query("SELECT count(*)::int AS n FROM ti_risk_reference_register WHERE state='pending'")).rows[0].n,39);
    assert.equal(await evalJs("document.getElementById('ti-risks-detail-summary').textContent.includes('Gangguan server saat transaksi')"),true);
    assert.equal(await evalJs("document.getElementById('ti-risks-detail-values').textContent.includes('Penanganan dan PIC')"),true);
    assert.equal(await evalJs("document.querySelector('#ti-risks-list .risk-record-action').textContent.includes('Lihat penilaian')"),true);
    await until("!document.getElementById('ti-risks-save').disabled",'risk creation finished');
    await evalJs("document.getElementById('ti-risks-edit').click()");
    await until("document.getElementById('ti-risks-dialog').open",'risk edit dialog');
    await evalJs("document.getElementById('ti-risk-mitigation').value='Pengujian backup dan prosedur restore rutin.';"+
      "document.getElementById('ti-risk-residual-likelihood').value='2';"+
      "document.getElementById('ti-risk-residual-impact').value='3';"+
      "document.getElementById('ti-risk-status').value='mitigating';"+
      "document.getElementById('ti-risks-form').requestSubmit()");
    await until("document.getElementById('ti-risks-detail-values').textContent.includes('6/25')",
      'residual saved in risk detail');
    assert.equal((await db.query("SELECT revision FROM ti_risks WHERE risk_code='RSK-E2E-01'")).rows[0].revision,2);
    await until("!document.getElementById('finding-menu').hidden",'finding register navigation');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('finding-menu').click()");
    await until("!document.getElementById('ti-findings-create').hidden && "+
      "[...document.querySelectorAll('#ti-findings-list .ti-finding-row')].length===0",
      'finding creation ready');
    await until("document.getElementById('ti-findings-active-count').textContent==='0'",
      'empty finding action queue');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('ti-findings-create').click()");
    await until("document.getElementById('ti-findings-dialog').open",'finding form');
    assert.equal(await evalJs("document.querySelectorAll('#ti-findings-form .finding-form-section').length"),3);
    assert.equal(await evalJs("document.getElementById('ti-finding-results-section').hidden"),true);
    await evalJs("document.getElementById('ti-finding-results-toggle').click()");
    assert.equal(await evalJs("document.getElementById('ti-finding-results-section').hidden"),false);
    assert.equal(await evalJs("document.getElementById('ti-finding-priority').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-finding-source-type').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-findings-form').checkValidity()"),false);
    await evalJs("document.getElementById('ti-finding-title').value='Perbaikan prosedur pemulihan CBS'");
    assert.equal(await evalJs("document.getElementById('ti-finding-code').value==='AUTO'"),true);
    await evalJs("document.getElementById('ti-finding-source-type').value='risk';"+
      "document.getElementById('ti-finding-source-type').dispatchEvent(new Event('change'))");
    await until("[...document.querySelectorAll('#ti-finding-source option')].some(x=>x.value==="+
      JSON.stringify(riskRow.rows[0].id)+")",'actual risk available as finding source');
    await evalJs("document.getElementById('ti-finding-code').value='TEM-E2E-01';"+
      "document.getElementById('ti-finding-title').value='Perbaikan prosedur pemulihan CBS';"+
      "document.getElementById('ti-finding-description').value='Bukti uji pemulihan belum dilampirkan pada register risiko CBS.';"+
      "document.getElementById('ti-finding-priority').value='high';"+
      "document.getElementById('ti-finding-source').value="+JSON.stringify(riskRow.rows[0].id)+";"+
      "document.getElementById('ti-finding-pic').value='Petugas TI';"+
      "document.getElementById('ti-finding-due-date').value='2027-01-31';"+
      "document.getElementById('ti-finding-action-plan').value='Uji pemulihan CBS dan dokumentasi prosedur.';"+
      "document.getElementById('ti-finding-progress-note').value='Uji restore telah dilakukan bersama petugas operasional.';"+
      "document.getElementById('ti-finding-evidence-reference').value='Berita acara pengujian BA-2027-012 disimpan di arsip TI.';"+
      "document.getElementById('ti-findings-form').requestSubmit()");
    await until("!document.getElementById('ti-findings-detail').hidden && "+
      "document.getElementById('ti-findings-detail-values').textContent.includes('TEM-E2E-01')",
      'finding created and visible');
    await until("document.getElementById('ti-findings-mine-count').textContent==='1'",
      'maker finding work count');
    const findingRow=await db.query("SELECT id,risk_id,created_by,revision FROM ti_findings "+
      "WHERE finding_code='TEM-E2E-01'");
    assert.equal(findingRow.rowCount,1);
    assert.equal(findingRow.rows[0].risk_id,riskRow.rows[0].id);
    assert.equal(await evalJs("document.getElementById('ti-findings-detail-summary').textContent.includes('Perbaikan prosedur pemulihan CBS')"),true);
    assert.equal(await evalJs("document.querySelectorAll('#ti-findings-ready-checklist .finding-check-ready').length"),3);
    // Detail is rendered before its history request completes; the save handler remains busy
    // until that request finishes. Wait for the real actionable state, not a fixed delay.
    await until("!document.getElementById('ti-findings-submit').hidden && !document.getElementById('ti-findings-submit').disabled",
      'finding submission enabled after save and history load');
    assert.equal(await evalJs("document.getElementById('ti-findings-submit').disabled"),false);
    assert.equal(await evalJs("document.querySelector('#ti-findings-list .finding-record .ti-finding-open')!==null"),true);
    await evalJs("window.confirm=()=>true;document.getElementById('ti-findings-submit').click()");
    await until("document.getElementById('ti-findings-detail-values').textContent.includes('Menunggu pemeriksaan')",
      'finding submitted for independent review');
    await until("document.getElementById('ti-findings-mine-count').textContent==='0'",
      'submitted finding leaves maker work queue');
    assert.equal((await db.query("SELECT status,submission_cycle FROM ti_findings WHERE id=$1",
      [findingRow.rows[0].id])).rows[0].submission_cycle,1);
    // Incident workflow: link a real asset + risk, record response, resolve and archive.
    await until("!document.getElementById('incident-menu').hidden",'incident register navigation');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('incident-menu').click()");
    await until("!document.getElementById('ti-incidents-create').hidden && "+
      "[...document.querySelectorAll('#ti-incident-risk-id option')].some(x=>x.value==="+
      JSON.stringify(riskRow.rows[0].id)+")",'incident options from live risk register');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('ti-incidents-create').click()");
    await until("document.getElementById('ti-incidents-dialog').open",'incident form ready');
    await evalJs("document.getElementById('ti-incident-code').value='INC-E2E-01';"+
      "document.getElementById('ti-incident-title').value='Kegagalan layanan transaksi';"+
      "document.getElementById('ti-incident-description').value='Server core banking gagal merespons transaksi petugas pada jam operasional.';"+
      "document.getElementById('ti-incident-pic').value='Petugas TI Insiden';"+
      "document.getElementById('ti-incident-severity').value='high';"+
      "document.getElementById('ti-incident-risk-id').value="+JSON.stringify(riskRow.rows[0].id)+";"+
      "document.getElementById('ti-incident-risk-id').dispatchEvent(new Event('change'));" +
      "document.getElementById('ti-incidents-form').requestSubmit()");
    await until("document.querySelector('#ti-incidents-overview .incident-overview-item strong')?.textContent==='1'",
      'incident operations overview shows one unresolved incident');
    const exportResult=await evalJs("(async()=>{const button=document.getElementById('ti-incidents-export');"+
      "const resp=await fetch('/register-exports/incidents.csv');return {visible:!button.hidden,status:resp.status,"+
      "type:resp.headers.get('content-type'),text:(await resp.text()).slice(0,1000)}})()");
    assert.equal(exportResult.visible,true);
    assert.equal(exportResult.status,200);
    assert.match(exportResult.type,/text\/csv/);
    assert.ok(exportResult.text.includes('INC-E2E-01'));
    assert.ok(exportResult.text.includes('Kegagalan layanan transaksi'));
    await until("!document.getElementById('ti-incidents-detail').hidden && "+
      "document.getElementById('ti-incidents-detail-values').textContent.includes('INC-E2E-01')",
      'incident created and detail opened');
    const incident=await db.query("SELECT id,asset_id,risk_id,status,revision FROM ti_incidents "+
      "WHERE incident_code='INC-E2E-01'");
    assert.equal(incident.rowCount,1);
    assert.equal(incident.rows[0].asset_id,riskAsset);
    assert.equal(incident.rows[0].risk_id,riskRow.rows[0].id);
    assert.equal(incident.rows[0].status,'reported');
    await until("!document.getElementById('ti-incidents-timeline-save').disabled",'incident creation finished');
    await evalJs("document.getElementById('ti-incidents-note-type').value='CONTAINMENT';"+
      "document.getElementById('ti-incidents-note').value='Koneksi remote diputus sementara untuk investigasi gangguan CBS.';"+
      "document.getElementById('ti-incidents-timeline-form').requestSubmit()");
    await until("document.getElementById('ti-incidents-history').textContent.includes('Koneksi remote diputus')",
      'immutable incident containment chronology');
    assert.equal((await db.query('SELECT count(*)::int AS n FROM ti_incident_events WHERE incident_id=$1',
      [incident.rows[0].id])).rows[0].n,2);
    await until("!document.getElementById('ti-incidents-save').disabled",'incident mutation finished');
    await evalJs("document.getElementById('ti-incidents-edit').click()");
    await until("document.getElementById('ti-incidents-dialog').open",'investigate incident');
    await evalJs("document.getElementById('ti-incident-status').value='investigating';"+
      "document.getElementById('ti-incidents-form').requestSubmit()");
    await until("document.getElementById('ti-incidents-detail-values').textContent.includes('Investigasi')",
      'investigation persisted');
    await until("!document.getElementById('ti-incidents-save').disabled",'incident mutation finished');
    await evalJs("document.getElementById('ti-incidents-edit').click()");
    await until("document.getElementById('ti-incidents-dialog').open",'resolve incident');
    await evalJs("document.getElementById('ti-incident-root-cause').value='Layanan database gagal menjalankan koneksi';"+
      "document.getElementById('ti-incident-resolution').value='Service dipulihkan dan transaksi uji berhasil diproses';"+
      "document.getElementById('ti-incident-status').value='resolved';"+
      "document.getElementById('ti-incidents-form').requestSubmit()");
    await until("document.getElementById('ti-incidents-detail-values').textContent.includes('Dipulihkan')",
      'resolution with root cause persisted');
    await until("!document.getElementById('ti-incidents-save').disabled",'incident mutation finished');
    await evalJs("document.getElementById('ti-incidents-edit').click()");
    await until("document.getElementById('ti-incidents-dialog').open",'close incident');
    await evalJs("document.getElementById('ti-incident-status').value='closed';"+
      "document.getElementById('ti-incidents-form').requestSubmit()");
    await until("document.getElementById('ti-incidents-detail-values').textContent.includes('Ditutup')",
      'incident closed with audit');
    await until("!document.getElementById('ti-incidents-archive').disabled",'incident close finished');
    await evalJs("window.confirm=()=>true;document.getElementById('ti-incidents-archive').click()");
    await until("document.getElementById('ti-incidents-overview').textContent.includes('Diarsipkan')",
      'incident overview available after archival');
    await until("document.getElementById('ti-incidents-detail-values').textContent.includes('Diarsipkan')",
      'incident archived with persistent history');
    assert.equal((await db.query('SELECT count(*)::int AS n FROM ti_incident_events WHERE incident_id=$1',
      [incident.rows[0].id])).rows[0].n,6);
    // Pusat pekerjaan menggabungkan register dan membuka detail asli tanpa URL publik.
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('ti-work-menu').click()");
    await until("!document.getElementById('page-ti-work').hidden && "+
      "[...document.querySelectorAll('#ti-work-list .ti-work-code')].some(x=>x.textContent.includes('RSK-E2E-01'))",
      'cross-register attention center loads risk');
    assert.equal(await evalJs("document.querySelectorAll('#ti-work-groups .ti-work-stat').length"),5);
    // The sample contract was archived earlier, so it must not appear as active attention.
    assert.equal(await evalJs("document.getElementById('ti-work-list').textContent.includes('CTR-BROWSER-01')"),false);
    await evalJs("[...document.querySelectorAll('#ti-work-list .ti-work-row')]"+
      ".find(x=>x.textContent.includes('RSK-E2E-01')).querySelector('button').click()");
    await until("!document.getElementById('page-ti-risks').hidden && "+
      "!document.getElementById('ti-risks-detail').hidden && "+
      "document.getElementById('ti-risks-detail-summary').textContent.includes('RSK-E2E-01')",
      'opens real risk detail from the center');
    assert.equal(await evalJs("document.getElementById('ti-work-return-bar').hidden"),false);
    await evalJs("document.querySelector('dialog[data-record-detail-id=ti-risks-detail]').close();"+
      "document.getElementById('ti-work-return').click()");
    await until("!document.getElementById('page-ti-work').hidden && "+
      "document.getElementById('ti-work-return-bar').hidden && "+
      "[...document.querySelectorAll('#ti-work-list .ti-work-row')].some(x=>x.textContent.includes('RSK-E2E-01'))",
      'return to populated attention center');
    await evalJs("[...document.querySelectorAll('#ti-work-list .ti-work-row')]"+
      ".find(x=>x.textContent.includes('RSK-E2E-01')).querySelector('button').click()");
    await until("!document.getElementById('page-ti-risks').hidden && "+
      "document.getElementById('ti-risks-detail-summary').textContent.includes('RSK-E2E-01')",
      'risk detail reopened from center');

    await until("!document.getElementById('ti-risks-archive').disabled",'risk action available');
    await evalJs("window.confirm=()=>true;document.getElementById('ti-risks-archive').click()");
    await until("document.getElementById('ti-risks-detail-values').textContent.includes('Diarsipkan')",
      'risk archived with history');
    assert.equal((await db.query("SELECT count(*)::int n FROM ti_risk_events WHERE risk_id=$1",
      [riskRow.rows[0].id])).rows[0].n,3);
    await evalJs("document.getElementById('ti-risks-view').value='archived';"+
      "document.getElementById('ti-risks-view').dispatchEvent(new Event('change'))");
    await until("document.querySelectorAll('#ti-risks-list .ti-risk-list-item').length===1",
      'archived risk filter');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('assessment-menu').click()");
    await until("!document.getElementById('assessment-menu').hidden",'general assessment navigation');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('assessment-menu').click()");
    await until("!document.getElementById('assessment-create').hidden",'create assessment action');
    await evalJs("document.getElementById('assessment-create').click()");
    await until("document.getElementById('assessment-create-dialog').open",
      'one-click create form ready');
    assert.equal(await evalJs("document.getElementById('assessment-quick-start').checked"),true);
    await until("document.querySelectorAll('#assessment-create-control-list input[type=checkbox]').length===26 && "+
      "!document.getElementById('assessment-create-submit').disabled",
      '26 referenced controls available for explicit assessment selection');
    assert.equal(await evalJs("document.getElementById('assessment-create-control-count').textContent.includes('26 dari 26')"),true);
    await c.command('Emulation.setDeviceMetricsOverride',{width:1440,height:900,deviceScaleFactor:1,mobile:false});
    const scopeLayout=await evalJs(`(()=>{
      const dialog=document.getElementById('assessment-create-dialog').getBoundingClientRect();
      const list=document.getElementById('assessment-create-control-list').getBoundingClientRect();
      const rows=[...document.querySelectorAll('#assessment-create-control-list .assessment-control-choice')];
      const cb=rows[0].querySelector('input').getBoundingClientRect();
      const heading=rows[0].querySelector('strong').getBoundingClientRect();
      const footer=document.getElementById('assessment-create-submit').getBoundingClientRect();
      const body=document.querySelector('.assessment-create-body').getBoundingClientRect();
      return {
        wide:innerWidth<900||dialog.width>=Math.min(860,innerWidth-40),
        checkboxFits:cb.width>=14&&cb.width<=24,
        titleFits:heading.width>100&&heading.left>=cb.right&&heading.right<=list.right+1,
        rowsVisible:rows.filter(r=>{const b=r.getBoundingClientRect();return b.top>=Math.max(list.top,body.top)-1&&b.bottom<=Math.min(list.bottom,body.bottom)+1}).length,
        footerVisible:footer.top>=dialog.top&&footer.bottom<=dialog.bottom+1&&footer.bottom<=innerHeight
      };
    })()`);
    assert.equal(scopeLayout.wide,true,'assessment modal must use available desktop width');
    assert.equal(scopeLayout.checkboxFits,true,'checkbox must not consume full row width');
    assert.equal(scopeLayout.titleFits,true,'control title must fit beside checkbox');
    assert.ok(scopeLayout.rowsVisible>=2,'multiple controls must be visible at desktop size');
    assert.equal(scopeLayout.footerVisible,true,'submit must remain visible');
    await evalJs("document.getElementById('assessment-create-control-search').value='no-match-uat-xyz';document.getElementById('assessment-create-control-search').dispatchEvent(new Event('input'))");
    assert.equal(await evalJs("!document.getElementById('assessment-create-control-empty').hidden && document.getElementById('assessment-create-select-all').disabled && document.getElementById('assessment-create-control-count').textContent.includes('26 dari 26')"),true);
    await evalJs("document.getElementById('assessment-create-control-search').value='';document.getElementById('assessment-create-control-search').dispatchEvent(new Event('input'))");
    assert.equal(await evalJs("document.getElementById('assessment-create-control-empty').hidden && !document.getElementById('assessment-create-select-all').disabled"),true);
    await c.command('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
    const mobileScope=await evalJs(`(()=>{
      const dialog=document.getElementById('assessment-create-dialog');
      const body=dialog.querySelector('.assessment-create-body');
      const list=document.getElementById('assessment-create-control-list');
      list.scrollIntoView({block:'start'});
      const d=dialog.getBoundingClientRect(),l=list.getBoundingClientRect();
      const footer=document.getElementById('assessment-create-submit').getBoundingClientRect();
      const row=list.querySelector('.assessment-control-choice');
      const cb=row.querySelector('input').getBoundingClientRect(),title=row.querySelector('strong').getBoundingClientRect();
      return {fits:d.width<=innerWidth&&l.width<=d.width,
        titleFits:title.width>80&&title.left>=cb.right&&title.right<=l.right+1,
        footerVisible:footer.bottom<=d.bottom+1&&footer.bottom<=innerHeight,
        scrollable:body.scrollHeight>=body.clientHeight};
    })()`);
    assert.deepEqual(mobileScope,{fits:true,titleFits:true,footerVisible:true,scrollable:true});
    await c.command('Emulation.clearDeviceMetricsOverride');
    console.log('PASS: assessment modal desktop/mobile width, visible control titles, fixed checkbox sizing, persistent footer and filtered selection.');
    await evalJs("[...document.querySelectorAll('#assessment-create-control-list input[type=checkbox]')]"+
      ".slice(2).forEach(cb=>{cb.checked=false;cb.dispatchEvent(new Event('change',{bubbles:true}));})");
    assert.equal(await evalJs("document.getElementById('assessment-create-control-count').textContent.includes('2 dari 26')"),true);
    assert.match(await evalJs("document.getElementById('assessment-create-name').value"),
      /^Asesmen TI BPR\/BPRS [0-9]{4}$/);
    await evalJs("document.getElementById('assessment-create-name').value='Asesmen Satu Klik Browser';"+
      "document.getElementById('assessment-create-form').requestSubmit()");
    await until("!document.getElementById('page-workspace').hidden && "+
      "!document.getElementById('workspace-editor-content').hidden",
      'quick-start retains only two explicitly selected controls');
    assert.equal(await evalJs("document.getElementById('workspace-control-count').textContent"),'2 kontrol');
    assert.equal(await evalJs("document.getElementById('workspace-setup').hidden"),true);
    assert.equal(await evalJs("document.getElementById('workspace-rating').value"),'');
    const quickDb=await db.query(
      "SELECT a.id,a.status,count(aa.assessment_id)::int AS assignments "+
      "FROM assessments a LEFT JOIN assessment_catalog_assignments aa ON aa.assessment_id=a.id "+
      "WHERE a.title='Asesmen Satu Klik Browser' GROUP BY a.id");
    assert.equal(quickDb.rowCount,1);
    assert.equal(quickDb.rows[0].status,'in_progress');
    assert.equal(quickDb.rows[0].assignments,1);
    assert.equal((await db.query(
      'SELECT count(*)::int AS total FROM assessment_control_scope_items WHERE assessment_id=$1',
      [quickDb.rows[0].id])).rows[0].total,2);
    // Existing custom-catalog assessment workflow remains accessible.
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('assessment-menu').click()");
    await until("!![...document.querySelectorAll('#assessments-table [data-workspace-id]')].find(x=>x.dataset.workspaceId==="+
      JSON.stringify(fixture.generalAssessmentId)+")",
      'previous custom assessment remains accessible');
    await evalJs("[...document.querySelectorAll('#assessments-table [data-workspace-id]')].find(x=>x.dataset.workspaceId==="+
      JSON.stringify(fixture.generalAssessmentId)+").click()");
    await until("!document.getElementById('workspace-setup').hidden && "+
      "document.getElementById('workspace-catalog').value!==''",
      'recommended published baseline is selected');
    assert.equal(await evalJs("document.getElementById('workspace-catalog').selectedOptions[0].textContent.includes('KATALOG BAWAAN')"),true);
    assert.equal(await evalJs("document.getElementById('workspace-default-catalog-hint').textContent.includes('tidak dapat dibatalkan')"),true);
    assert.equal(await evalJs("document.getElementById('workspace-control-count').textContent"),'0 kontrol');
    await evalJs("window.confirm=()=>true;document.getElementById('workspace-attach').click()");
    try{
      await until("document.getElementById('workspace-control-count').textContent==='26 kontrol'",
        '26 baseline controls attached after user confirmation');
    }catch(error){
      const ui=await evalJs("({message:document.getElementById('workspace-message').textContent,"+
        "count:document.getElementById('workspace-control-count').textContent,"+
        "tag:document.getElementById('workspace-catalog-tag').textContent,"+
        "disabled:document.getElementById('workspace-attach').disabled,"+
        "value:document.getElementById('workspace-catalog').value})");
      const check=await db.query('SELECT count(*)::int AS n FROM assessment_catalog_assignments WHERE assessment_id=$1',
        [fixture.generalAssessmentId]);
      throw new Error(error.message+' | synthetic UI: '+JSON.stringify(ui)+
        ' | assignmentCount: '+check.rows[0].n);
    }
    assert.equal(await evalJs("document.getElementById('workspace-catalog-tag').textContent.includes('NUSARIKSA_TI_REFERENSI')"),true);
    assert.equal(await evalJs("document.getElementById('workspace-control-count').textContent"),'26 kontrol');
    assert.equal(await evalJs("document.querySelector('#page-workspace .workspace-grid').compareDocumentPosition(document.getElementById('workspace-review-panel')) & Node.DOCUMENT_POSITION_FOLLOWING"),4);
    await evalJs("document.getElementById('workspace-start').click()");
    await until("document.getElementById('workspace-setup').hidden && "+
      "!document.getElementById('workspace-editor-content').hidden",
      'general TI control assessment started');
    assert.equal(await evalJs("document.getElementById('workspace-control-position').textContent"),'KONTROL 01 / 26');
    assert.equal(await evalJs("document.getElementById('workspace-remaining-hint').textContent.includes('26 kontrol belum dinilai')"),true);
    // Full guided workflow on baseline control GOV_01; no compliance answer is preselected.
    assert.equal(await evalJs("document.getElementById('workspace-guidance').hidden"),false);
    assert.equal(await evalJs("document.getElementById('workspace-guide-regulation').textContent.includes('Pasal 3')"),true);
    assert.equal(await evalJs("document.querySelectorAll('#workspace-guide-evidence li').length"),2);
    assert.equal(await evalJs("document.getElementById('workspace-rating').value"),'');
    assert.equal(await evalJs("document.getElementById('workspace-note-helper').hidden"),false);
    await c.command('Emulation.setDeviceMetricsOverride',{width:1440,height:900,deviceScaleFactor:1,mobile:false});
    assert.equal(await evalJs("getComputedStyle(document.querySelector('.workspace-list-inner')).position"),'sticky');
    assert.equal(await evalJs("document.querySelector('.workspace-list-panel').getBoundingClientRect().height >= document.querySelector('.workspace-editor').getBoundingClientRect().height"),true);
    assert.equal(await evalJs("document.getElementById('workspace-controls').scrollHeight > document.getElementById('workspace-controls').clientHeight"),true);
    await c.command('Emulation.clearDeviceMetricsOverride');
    // Kesalahan catatan ditampilkan di field, bukan spanduk di atas halaman.
    await evalJs("document.getElementById('workspace-rating').value='non_compliant';"+
      "document.getElementById('workspace-rating').dispatchEvent(new Event('change',{bubbles:true}))");
    assert.equal(await evalJs("document.getElementById('workspace-note').getAttribute('aria-invalid')"),'true');
    assert.equal(await evalJs("document.getElementById('workspace-note-feedback').textContent.includes('minimal 10 karakter')"),true);
    await evalJs("document.getElementById('workspace-save').click()");
    assert.equal(await evalJs("document.activeElement?.id"),'workspace-note');
    assert.equal(await evalJs("document.getElementById('workspace-message').hidden"),true);
    await evalJs("document.getElementById('workspace-rating').value='';"+
      "document.getElementById('workspace-rating').dispatchEvent(new Event('change',{bubbles:true}))");
    assert.equal(await evalJs("document.getElementById('workspace-note').getAttribute('aria-invalid')"),'false');
    await evalJs("document.getElementById('workspace-note-helper').open=true;"+
      "document.getElementById('workspace-observed-condition').value='Belum ada SK penanggung jawab pengelolaan TI yang disahkan.';"+
      "document.getElementById('workspace-observed-evidence').value='Inventaris dokumen organisasi dan wawancara petugas.';"+
      "document.getElementById('workspace-observed-followup').value='Koordinasikan penyusunan SK dengan Direksi.';"+
      "document.getElementById('workspace-compose-note').click()");
    assert.equal(await evalJs("document.getElementById('workspace-note').value.includes('Kondisi aktual:')"),true);
    assert.equal(await evalJs("document.getElementById('workspace-note').value.includes('Bukti diperiksa:')"),true);
    assert.equal(await evalJs("document.getElementById('workspace-rating').value"),'');
    await evalJs("document.getElementById('workspace-rating').value='non_compliant';"+
      "document.getElementById('workspace-rating').dispatchEvent(new Event('change',{bubbles:true}));");
    assert.equal(await evalJs("document.getElementById('workspace-save-indicator').dataset.state"),'dirty');
    await evalJs("window.confirm=()=>false;document.getElementById('workspace-next').click()");
    assert.equal(await evalJs("document.getElementById('workspace-control-position').textContent"),'KONTROL 01 / 26');
    await evalJs("window.confirm=()=>true;document.getElementById('workspace-save-next').click()");
    await until("document.getElementById('workspace-control-position').textContent==='KONTROL 02 / 26'",
      'save-next selects next incomplete TI control');
    assert.equal(await evalJs("document.getElementById('workspace-save-indicator').dataset.state"),'pending');
    assert.equal(await evalJs("document.getElementById('workspace-remaining-hint').textContent.includes('25 kontrol belum dinilai')"),true);
    const savedGeneralControl=await db.query('SELECT r.rating,r.note,r.revision FROM assessment_control_results r '+
      'WHERE r.assessment_id=$1 ORDER BY r.updated_at DESC LIMIT 1',[fixture.generalAssessmentId]);
    assert.equal(savedGeneralControl.rowCount,1);
    assert.equal(savedGeneralControl.rows[0].rating,'non_compliant');
    assert.equal(savedGeneralControl.rows[0].revision,1);
    assert.match(savedGeneralControl.rows[0].note,/Kondisi aktual: Belum ada SK/);
    assert.match(savedGeneralControl.rows[0].note,/Bukti diperiksa: Inventaris dokumen/);
    await evalJs("document.getElementById('workspace-prev').click()");
    await until("document.getElementById('workspace-control-position').textContent==='KONTROL 01 / 26'",
      'navigate back to persisted result');
    assert.equal(await evalJs("document.getElementById('workspace-rating').value"),'non_compliant');
    assert.equal(await evalJs("document.getElementById('workspace-save-indicator').dataset.state"),'saved');
    assert.equal(await evalJs("document.getElementById('workspace-note').getAttribute('aria-invalid')"),'false');
    await c.command('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
    assert.equal(await evalJs("getComputedStyle(document.querySelector('#page-workspace .workspace-grid')).gridTemplateColumns.split(' ').length"),1);
    assert.equal(await evalJs("getComputedStyle(document.querySelector('.workspace-list-inner')).position"),'static');
    await c.command('Emulation.clearDeviceMetricsOverride');
    await openPadk();
    await until("!document.getElementById('pdk-create-toggle').hidden && !document.getElementById('pdk-create-toggle').disabled",'PADK create permission');
    await evalJs("document.getElementById('pdk-create-toggle').click()");
    await evalJs("document.getElementById('pdk-title').value='Persiapan PADK Browser 2026';"+
      "document.getElementById('pdk-category').value='1';"+
      "document.getElementById('pdk-period-start').value='2026-01-01';"+
      "document.getElementById('pdk-period-end').value='2026-12-31';"+
      "document.getElementById('pdk-create-form').requestSubmit()");
    await until("!document.getElementById('pdk-detail').hidden",'PADK created through UI');
    assert.equal(await evalJs("document.getElementById('pdk-create-dialog').open"),false);
    assert.equal(await evalJs("document.getElementById('pdk-list-view').hidden"),true);
    assert.equal(await evalJs("document.getElementById('pdk-create-toggle').hidden"),true);
    await until("document.getElementById('pdk-indicator-title').textContent.length>10 && "+
      "document.activeElement?.id==='pdk-indicator-heading'",
      'new draft focuses first indicator');
    assert.equal(await evalJs("document.getElementById('pdk-find-indicator').open"),false);
    assert.equal(await evalJs("document.getElementById('pdk-report-disclosure').open"),false);
    assert.equal(await evalJs("document.getElementById('pdk-review-disclosure').open"),false);
    assert.equal(await evalJs("document.getElementById('pdk-evidence-disclosure').open"),false);
    await until("document.getElementById('pdk-review-state').textContent.includes('Sedang dikerjakan')",
      'PADK draft status loaded');
    await until("document.getElementById('pdk-score-status').textContent.includes('Terisi 0 dari 80')",
      'PADK zero-rating preview loaded');
    await until("document.getElementById('pdk-evidence-coverage-count').textContent.includes('0 dari 80')",
      'PADK evidence coverage initially empty');
    assert.equal(await evalJs("document.getElementById('pdk-evidence-coverage-disclosure').hidden"),false);
    assert.equal(await evalJs("document.getElementById('pdk-score-composite').textContent.includes('belum dihitung')"),true);
    await evalJs("document.getElementById('pdk-notes').value='Inventarisasi perangkat dan pengelolaan risiko internal.';"+
      "document.getElementById('pdk-evidence-plan').value='Siapkan dokumen kebijakan dan log pemantauan.';"+
      "document.getElementById('pdk-notes').dispatchEvent(new Event('input',{bubbles:true}));"+
      "document.getElementById('pdk-note-form').requestSubmit()");
    await until("document.getElementById('pdk-message').textContent.includes('berhasil disimpan')",'PADK preparation persisted');
    await until("document.getElementById('pdk-indicator-list').options.length===81",
      '80 draft indicators listed');
    // Petugas mencari nomor hanya setelah membuka navigasi tambahan.
    await evalJs("document.querySelector('#pdk-find-indicator summary').click()");
    assert.equal(await evalJs("document.getElementById('pdk-find-indicator').open"),true);
    await evalJs("document.getElementById('pdk-indicator-search').value='2';"+
      "document.getElementById('pdk-indicator-search').dispatchEvent(new Event('input',{bubbles:true}))");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').options.length"),3);
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').value"),'1');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-match-count').textContent.includes('1 dari 80')"),true);
    await evalJs("document.getElementById('pdk-indicator-filter-reset').click();"+
      "document.getElementById('pdk-indicator-status-filter').value='complete';"+
      "document.getElementById('pdk-indicator-status-filter').dispatchEvent(new Event('change',{bubbles:true}))");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').options.length"),2);
    assert.equal(await evalJs("document.getElementById('pdk-indicator-match-count').textContent.includes('Tidak ada indikator')"),true);
    await evalJs("document.getElementById('pdk-indicator-filter-reset').click()");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').options.length"),81);
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').value"),'1');
    await until("document.querySelectorAll('#pdk-criteria-list .workspace-history-item').length===5",
      'PADK extracted Table 3 criteria visible');
    assert.equal(await evalJs("document.getElementById('pdk-criteria-source').textContent.includes('157')"),true);
    assert.equal(await evalJs("document.getElementById('pdk-criteria-status').textContent.includes('belum diverifikasi')"),true);
    assert.equal(await evalJs("document.querySelector('#pdk-criteria-list .pdk-criterion-card').open"),false);
    await evalJs("document.querySelector('#pdk-criteria-list .pdk-criterion-card summary').click()");
    assert.equal(await evalJs("document.querySelector('#pdk-criteria-list .pdk-criterion-card').open"),true);
    await evalJs("document.querySelector('#pdk-criteria-list .pdk-criterion-card button').click()");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-rank').value"),'1');
    await evalJs("document.getElementById('pdk-indicator-notes').value='Validasi pemilik kontrol dan kebijakan.';"+
      "document.getElementById('pdk-indicator-evidence').value='SOP TI dan notulen rapat manajemen.';"+
      "document.getElementById('pdk-indicator-rank').value='2';"+
      "document.getElementById('pdk-indicator-justification').value='Penilaian sementara: dokumen ada tetapi pelaksanaan belum dievaluasi menyeluruh.';"+
      "document.getElementById('pdk-indicator-rank').dispatchEvent(new Event('change',{bubbles:true}));"+
      "document.getElementById('pdk-indicator-form').requestSubmit()");
    await until("document.getElementById('pdk-indicator-message').textContent.includes('Jawaban draft tersimpan')",
      'PADK draft item note persisted');
    assert.equal(await evalJs("document.getElementById('pdk-evidence-disclosure').open"),true);
    await until("document.getElementById('pdk-score-status').textContent.includes('Terisi 1 dari 80')",
      'PADK preview refreshed on saved rank');
    assert.equal(await evalJs("document.getElementById('pdk-score-composite').textContent.includes('belum dihitung')"),true);
    await until("!document.getElementById('pdk-evidence-upload').hidden",
      'PADK evidence upload enabled after saving indicator');
    await evalJs("(()=>{const file=new File(['%PDF-1.4\\n1 0 obj\\n<<>>\\nendobj\\n%%EOF'], "+
      "'bukti-padk-browser.pdf',{type:'application/pdf'});"+
      "const dt=new DataTransfer();dt.items.add(file);"+
      "document.getElementById('pdk-evidence-file').files=dt.files;"+
      "document.getElementById('pdk-evidence-upload').requestSubmit();return true;})()");
    await until("document.getElementById('pdk-evidence-list').textContent.includes('bukti-padk-browser.pdf')",
      'PADK evidence uploaded and listed through browser');
    await until("document.getElementById('pdk-evidence-coverage-count').textContent.includes('1 dari 80')",
      'PADK evidence coverage updated after upload');
    assert.equal(await evalJs("document.getElementById('pdk-evidence-coverage-count').textContent.includes('1 dokumen')"),true);
    const savedEvidence=await db.query(
      "SELECT size_bytes,nonce,auth_tag,ciphertext FROM padk_indicator_evidence",
    );
    assert.equal(savedEvidence.rowCount,1);
    assert.equal(savedEvidence.rows[0].nonce.length,12);
    assert.ok(savedEvidence.rows[0].ciphertext.toString('utf8').includes('%PDF-')===false);
    const evidenceDownloaded=await evalJs("(async()=>{const link=document.querySelector('#pdk-evidence-list a');"+
      "const r=await fetch(link.href);const bytes=await r.text();"+
      "return {status:r.status,marker:bytes.startsWith('%PDF-1.4')}})()");
    assert.equal(evidenceDownloaded.status,200);
    assert.equal(evidenceDownloaded.marker,true);
    const workpaper=await evalJs("(async()=>{const link=document.getElementById('pdk-workpaper-download');const r=await fetch(link.href);const pdf=await r.text();return {visible:!link.hidden,status:r.status,type:r.headers.get('content-type'),disposition:r.headers.get('content-disposition'),hasPdf:pdf.startsWith('%PDF-1.4'),hasSavedNote:pdf.includes('Validasi pemilik kontrol dan kebijakan.'),hasDraftRank:pdf.includes('Peringkat sementara: 2'),hasReason:pdf.includes('Penilaian sementara: dokumen ada'),hasDraftMark:pdf.includes('BUKAN HASIL PENILAIAN PADK'),partial:pdf.includes('KOMPOSIT SIMULASI: BELUM TERSEDIA'),hasEvidenceSha:pdf.includes('SHA-256')}})()");
    assert.equal(workpaper.visible,true);
    assert.equal(workpaper.status,200);
    assert.equal(workpaper.type,'application/pdf');
    assert.match(workpaper.disposition,/attachment/);
    assert.equal(workpaper.hasPdf,true);
    assert.equal(workpaper.hasSavedNote,true);
    assert.equal(workpaper.hasDraftRank,true);
    assert.equal(workpaper.hasReason,true);
    assert.equal(workpaper.hasDraftMark,true);
    assert.equal(workpaper.partial,true);
    assert.equal(workpaper.hasEvidenceSha,true);
    if(desktopOptions)await checkDesktopDownloads(browser,{waitFor});
    // MVP usability: progress reflects saved rank+reason, navigate pending and protect unsaved edits.
    assert.equal(await evalJs("document.getElementById('pdk-indicator-progress').value"),1);
    assert.equal(await evalJs("document.getElementById('pdk-guide-rank').dataset.state"),'done');
    assert.equal(await evalJs("document.getElementById('pdk-guide-reason').dataset.state"),'done');
    assert.equal(await evalJs("document.getElementById('pdk-guide-save').dataset.state"),'done');
    assert.equal(await evalJs("document.getElementById('pdk-guide-next').textContent.includes('tersimpan')"),true);
    assert.equal(await evalJs("document.getElementById('pdk-indicator-count').textContent.includes('79 belum lengkap')"),true);
    await evalJs("document.getElementById('pdk-indicator-notes').value='Perubahan belum disimpan';"+
      "document.getElementById('pdk-indicator-notes').dispatchEvent(new Event('input',{bubbles:true}));"+
      "window.confirm=()=>false;document.getElementById('pdk-indicator-next-pending').click()");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').value"),'1');
    assert.equal(await evalJs("(()=>{const e=new Event('beforeunload',{cancelable:true});window.dispatchEvent(e);return e.defaultPrevented})()"),true);
    await evalJs("window.confirm=()=>true;document.getElementById('pdk-indicator-next-pending').click()");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').value"),'2');
    await evalJs("document.getElementById('pdk-indicator-prev').click()");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').value"),'1');
    assert.equal((await db.query('SELECT revision FROM padk_assessment_preparations')).rows[0].revision,2);
    assert.equal(await evalJs("document.getElementById('pdk-indicator-position').textContent"),'INDIKATOR 01 / 80');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-state').dataset.kind"),'complete');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-optional').open"),true);
    // Real save-and-next goes through PUT, updates the saved revision and chooses the next incomplete item.
    await evalJs("document.getElementById('pdk-indicator-justification').value="+
      JSON.stringify('Justifikasi sementara diperbaiki setelah pemeriksaan dokumen dan kontrol internal.')+";"+
      "document.getElementById('pdk-indicator-justification').dispatchEvent(new Event('input',{bubbles:true}))");
    assert.equal(await evalJs("document.getElementById('pdk-guide-save').dataset.state"),'pending');
    assert.equal(await evalJs("document.getElementById('pdk-guide-next').textContent.includes('Simpan & lanjut')"),true);
    await evalJs("document.getElementById('pdk-indicator-save-next').click()");
    await until("document.getElementById('pdk-indicator-list').value==='2'",
      'save and continue advanced to next pending indicator');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-state').dataset.kind"),'pending');
    await evalJs("document.getElementById('pdk-indicator-prev').click()");
    await until("document.getElementById('pdk-indicator-list').value==='1'",
      'return to saved indicator');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-justification').value.includes('diperbaiki')"),true);
    assert.equal(await evalJs("document.getElementById('pdk-indicator-optional').open"),true);
    // A fully saved answer can advance without a redundant PUT request.
    assert.equal(await evalJs("document.getElementById('pdk-indicator-save-next').disabled"),false);
    await evalJs("document.getElementById('pdk-indicator-save-next').click()");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').value"),'2');
    await evalJs("document.getElementById('pdk-indicator-prev').click()");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').value"),'1');
    await c.command('Emulation.setDeviceMetricsOverride',{width:390,height:844,deviceScaleFactor:1,mobile:true});
    assert.equal(await evalJs("getComputedStyle(document.querySelector('.pdk-answer-layout')).gridTemplateColumns.split(' ').length"),1);
    await c.command('Emulation.clearDeviceMetricsOverride');
    // Readiness is visible before submission; an incomplete draft cannot be submitted.
    assert.equal(await evalJs("document.getElementById('pdk-review-submit').disabled"),true);
    assert.equal(await evalJs("document.getElementById('pdk-review-readiness').textContent.includes('79 indikator')"),true);
    assert.equal(await evalJs("document.getElementById('pdk-review-jump-pending').hidden"),false);
    await evalJs("document.getElementById('pdk-review-jump-pending').click()");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').value"),'2');
    assert.equal(await evalJs("document.activeElement?.id"),'pdk-indicator-heading');
    const padkId=(await db.query('SELECT id FROM padk_assessment_preparations LIMIT 1')).rows[0].id;
    await db.query(
      "INSERT INTO padk_preparation_indicator_notes "+
      "(preparation_id,indicator_number,provisional_rank,justification) "+
      "SELECT $1,n,2,'Justifikasi sementara berdasarkan pemeriksaan dokumen internal.' "+
      "FROM generate_series(2,80) AS n",[padkId],
    );
    // Direct database fixture changes are intentionally invisible until a server reload.
    // The UI must not infer readiness from unrefreshed, client-side indicator data.
    assert.equal(await evalJs("document.getElementById('pdk-review-submit').disabled"),true);
    await evalJs("document.getElementById('pdk-back-list').click()");
    await until("document.getElementById('pdk-detail').hidden && "+
      "document.querySelectorAll('#pdk-list tr[data-preparation-id]').length>=1",
      'PADK server data reloaded');
    await until("[...document.querySelectorAll('#pdk-list tr[data-preparation-id]')].some(r=>r.dataset.preparationId==="+JSON.stringify(padkId)+" && r.textContent.includes('80 / 80 indikator'))",'list displays persisted completeness');
    await evalJs("document.getElementById('pdk-list-search').value='judul-tidak-ada-123';document.getElementById('pdk-list-search').dispatchEvent(new Event('input',{bubbles:true}))");
    assert.equal(await evalJs("document.getElementById('pdk-list-empty-filter').hidden"),false);
    assert.equal(await evalJs("document.getElementById('pdk-first-run').hidden"),true);
    await evalJs("document.getElementById('pdk-list-search').value='';document.getElementById('pdk-list-search').dispatchEvent(new Event('input',{bubbles:true}));document.getElementById('pdk-list-status').value='submitted';document.getElementById('pdk-list-status').dispatchEvent(new Event('change',{bubbles:true}))");
    assert.equal(await evalJs("[...document.querySelectorAll('#pdk-list tr[data-preparation-id]')].some(r=>r.dataset.preparationId==="+JSON.stringify(padkId)+")"),false);
    await evalJs("document.getElementById('pdk-list-status').value='all';document.getElementById('pdk-list-status').dispatchEvent(new Event('change',{bubbles:true}))");
    await until("!document.getElementById('pdk-list-view').hidden && [...document.querySelectorAll('#pdk-list button[data-open-preparation]')].some(b=>b.dataset.openPreparation==="+JSON.stringify(padkId)+" && !b.disabled)",'PADK row is ready');
    await evalJs("[...document.querySelectorAll('#pdk-list button[data-open-preparation]')].find(b=>b.dataset.openPreparation==="+JSON.stringify(padkId)+").click()");
    await until("document.getElementById('pdk-review-readiness').textContent.includes('siap diajukan')",
      'all saved draft indicators confirmed ready for submission');
    assert.equal(await evalJs("document.getElementById('pdk-review-submit').disabled"),false);
    await evalJs("document.getElementById('pdk-score-refresh').click()");
    await until("document.getElementById('pdk-score-composite').textContent.includes('Komposit 2.00')",
      'PADK five-domain composite preview from saved ranks');
    assert.equal(await evalJs("document.getElementById('pdk-score-composite').textContent.includes('BELUM SAH')"),true);
    const draftPdf=await evalJs("(async()=>{const r=await fetch(document.getElementById('pdk-workpaper-download').href);"+
      "const text=await r.text();return {status:r.status,composite:text.includes('KOMPOSIT SIMULASI: 2.00'),"+
      "warning:text.includes('BUKAN HASIL PENILAIAN PADK')}})()");
    assert.equal(draftPdf.status,200);
    assert.equal(draftPdf.composite,true);
    assert.equal(draftPdf.warning,true);
    await evalJs("document.getElementById('pdk-review-submit').click()");
    await until("window.__nrActionDialogCount>0",'PADK draft confirmation rendered');
    await until("document.getElementById('pdk-review-state').textContent.includes('Menunggu pemeriksa')",
      'PADK provisional draft submitted in maker UI');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-rank').disabled"),true);
    assert.equal(await evalJs("document.getElementById('pdk-evidence-upload').hidden"),true);
    await openMaturity();
    assert.equal(await evalJs("document.getElementById('ma-submit').hidden"),false);
    assert.equal(await evalJs("document.getElementById('ma-review-form').hidden"),true);
    await evalJs("window.confirm=()=>true;document.getElementById('ma-submit').click()");
    await until("document.getElementById('ma-review-state').textContent.includes('Menunggu review')",'submitted in maker UI');
    assert.equal(await evalJs("document.getElementById('ma-rating-form').hidden"),true);
    await logout();

    await login('reviewer');
    await until("!document.getElementById('finding-menu').hidden",'reviewer can read findings');
    await evalJs("document.querySelectorAll('dialog.nr-record-detail-dialog[open]').forEach(d=>d.close());"+
      "document.getElementById('finding-menu').click()");
    await until("!!document.querySelector('#ti-findings-list .ti-finding-open')",
      'pending finding appears in review list');
    await evalJs("document.querySelector('#ti-findings-list .ti-finding-open').click()");
    await until("!document.getElementById('ti-findings-review-form').hidden && !document.getElementById('ti-findings-review-save').disabled",
      'separate reviewer has actionable verification form');
    assert.equal(await evalJs("document.getElementById('ti-findings-review-decision').value"),'');
    assert.equal(await evalJs("document.getElementById('ti-findings-edit').hidden"),true);
    await evalJs("document.getElementById('ti-findings-review-decision').value='verify';"+
      "document.getElementById('ti-findings-review-note').value='Bukti pengujian restore dan berita acara telah diperiksa petugas reviewer.';"+
      "document.getElementById('ti-findings-review-form').requestSubmit()");
    await until("document.getElementById('ti-findings-detail-values').textContent.includes('Selesai')",
      'independent reviewer closes finding');
    const completedFinding=await db.query(
      'SELECT status,verified_by,revision FROM ti_findings WHERE id=$1',[findingRow.rows[0].id]);
    assert.equal(completedFinding.rows[0].status,'closed');
    assert.equal(completedFinding.rows[0].revision,3);
    assert.notEqual(completedFinding.rows[0].verified_by,findingRow.rows[0].created_by);
    assert.equal((await db.query('SELECT count(*)::int n FROM ti_finding_events WHERE finding_id=$1',
      [findingRow.rows[0].id])).rows[0].n,3);
    await openPadk();
    await until("document.querySelectorAll('#pdk-review-queue-list button').length===1",
      'PADK draft visible in reviewer queue');
    assert.equal(await evalJs("document.getElementById('pdk-review-queue').hidden"),false);
    await evalJs("document.querySelector('#pdk-review-queue-list button').click()");
    await until("document.getElementById('pdk-review-state').textContent.includes('Menunggu pemeriksa')",
      'Reviewer opens submitted PADK draft directly from queue');
    assert.equal(await evalJs("document.getElementById('pdk-review-form').hidden"),false);
    await until("document.getElementById('pdk-evidence-coverage-count').textContent.includes('1 dari 80')",
      'PADK reviewer can inspect evidence coverage');
    assert.equal(await evalJs("document.getElementById('pdk-evidence-coverage-disclosure').hidden"),false);
    await evalJs("document.getElementById('pdk-evidence-coverage-disclosure').open=true;"+
      "document.getElementById('pdk-evidence-coverage-select').value='2';"+
      "document.getElementById('pdk-evidence-coverage-select').dispatchEvent(new Event('change',{bubbles:true}));"+
      "document.getElementById('pdk-evidence-coverage-open').click()");
    assert.equal(await evalJs("document.getElementById('pdk-indicator-list').value"),'2');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-rank').disabled"),true);
    assert.equal(await evalJs("document.getElementById('pdk-review-disclosure').open"),false);
    await until("!document.getElementById('padk-crosswalk-menu').hidden",'regulatory QA menu');
    await evalJs("document.getElementById('padk-crosswalk-menu').click()");
    await until("!document.getElementById('page-padk-crosswalk').hidden",'regulatory QA page');
    await until("document.getElementById('padk-crosswalk-list').options.length===60"+
      " && !document.getElementById('padk-crosswalk-submit').disabled",'mapping candidates loaded');
    await evalJs("document.getElementById('padk-crosswalk-list').value='24';"+
      "document.getElementById('padk-crosswalk-list').dispatchEvent(new Event('change',{bubbles:true}));");
    await until("document.getElementById('padk-crosswalk-detail-title').textContent.includes('#24')",
      'mapping 24 open');
    await evalJs("document.getElementById('padk-crosswalk-basis').value="+
      JSON.stringify('Halaman PDF 150 dan 169 telah dibandingkan, perlu verifikasi independen atas semua kriteria.')+";"+
      "document.getElementById('padk-crosswalk-form').requestSubmit()");
    await until("document.getElementById('padk-crosswalk-message').textContent.includes('tersimpan')",
      'review event saved through Chromium UI');
    const audit=await db.query(
      "SELECT review_track,decision FROM padk_category2_mapping_review_events WHERE category2_number=24",
    );
    assert.equal(audit.rowCount,1);
    assert.equal(audit.rows[0].review_track,'SUBSTANCE');
    await openPadk();
    await until("document.querySelectorAll('#pdk-list tr[data-preparation-id]').length>0",
      'PADK reviewer can list same-institution preparations');
    const padkForReview=(await db.query('SELECT id FROM padk_assessment_preparations LIMIT 1')).rows[0].id;
    await until("!document.getElementById('pdk-list-view').hidden && [...document.querySelectorAll('#pdk-list button[data-open-preparation]')].some(b=>b.dataset.openPreparation==="+JSON.stringify(padkForReview)+" && !b.disabled)",'PADK row is ready');
    await evalJs("[...document.querySelectorAll('#pdk-list button[data-open-preparation]')].find(b=>b.dataset.openPreparation==="+JSON.stringify(padkForReview)+").click()");
    await until("!document.getElementById('pdk-review-form').hidden",
      'PADK provisional draft reviewer form');
    await evalJs("document.getElementById('pdk-review-decision').value='request_changes';"+
      "document.getElementById('pdk-review-note').value='Mohon periksa kembali bukti dan justifikasi.';"+
      "document.getElementById('pdk-review-form').requestSubmit()");
    await until("document.getElementById('pdk-review-state').textContent.includes('Dikembalikan')",
      'PADK draft returned in reviewer UI');
    await openMaturity();
    await until("Boolean(document.querySelector('#ma-review-queue [data-ma-review-id]'))",'review queue item');
    await evalJs("document.querySelector('#ma-review-queue [data-ma-review-id]').click()");
    await until("!document.getElementById('ma-detail').hidden && !document.getElementById('ma-review-form').hidden",'review form');
    assert.equal(await evalJs("document.getElementById('ma-submit').hidden"),true);
    await evalJs("window.__e2eReviewSubmitted=0;document.getElementById('ma-review-form').addEventListener('submit',()=>window.__e2eReviewSubmitted++,{capture:true});");
    await evalJs("window.confirm=()=>true;"+
      "document.getElementById('ma-review-decision').value='request_changes';"+
      "document.getElementById('ma-review-note').value='Perjelas justifikasi domain pertama sebelum approval.';"+
      "document.getElementById('ma-review-form').requestSubmit()");
    try{
      await until("document.getElementById('ma-review-state').textContent.includes('Perlu perbaikan')",'changes requested');
    }catch(error){
      const browserState=await evalJs("({message:document.getElementById('ma-message').textContent,reviewState:document.getElementById('ma-review-state').textContent,decision:document.getElementById('ma-review-decision').value,note:document.getElementById('ma-review-note').value,formHidden:document.getElementById('ma-review-form').hidden,formValid:document.getElementById('ma-review-form').checkValidity(),invalid:[...document.getElementById('ma-review-form').elements].filter(x=>x.validity&&!x.validity.valid).map(x=>({id:x.id,reason:x.validationMessage})),buttonDisabled:document.getElementById('ma-review-save').disabled,submitEvents:window.__e2eReviewSubmitted})");
      const dbState=await db.query('SELECT status,submission_cycle FROM maturity_assessment_review_state WHERE assessment_id=$1',[fixture.assessmentId]);
      throw new Error(error.message+' | browser: '+JSON.stringify(browserState)+' | db: '+JSON.stringify(dbState.rows)+' | console: '+c.errors.join(' | '));
    }
    await logout();

    await login('maker');
    await openPadk();
    await until("document.querySelectorAll('#pdk-list tr[data-preparation-id]').length>0",'PADK previous preparation listed');
    const preparation=(await db.query('SELECT id FROM padk_assessment_preparations LIMIT 1')).rows[0].id;
    await until("!document.getElementById('pdk-list-view').hidden && [...document.querySelectorAll('#pdk-list button[data-open-preparation]')].some(b=>b.dataset.openPreparation==="+JSON.stringify(preparation)+" && !b.disabled)",'PADK row is ready');
    await evalJs("[...document.querySelectorAll('#pdk-list button[data-open-preparation]')].find(b=>b.dataset.openPreparation==="+JSON.stringify(preparation)+").click()");
    await until("!document.getElementById('pdk-detail').hidden",'PADK reopen from list');
    await until("document.getElementById('pdk-review-state').textContent.includes('Dikembalikan')",
      'PADK maker can edit returned draft');
    assert.equal(await evalJs("document.getElementById('pdk-notes').value"),
      'Inventarisasi perangkat dan pengelolaan risiko internal.');
    await until("document.getElementById('pdk-indicator-list').options.length===81",
      'PADK draft indicators reopened');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-notes').value"),
      'Validasi pemilik kontrol dan kebijakan.');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-rank').value"),'2');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-justification').value"),
      'Justifikasi sementara diperbaiki setelah pemeriksaan dokumen dan kontrol internal.');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-rank').disabled"),false);
    await evalJs("document.getElementById('pdk-review-submit').click()");
    await until("document.getElementById('pdk-review-state').textContent.includes('Menunggu pemeriksa')",
      'PADK draft resubmitted by maker');
    await openMaturity();
    assert.equal(await evalJs("document.getElementById('ma-rating-form').hidden"),false);
    await evalJs("document.getElementById('ma-rating-level').value='2';"+
      "document.getElementById('ma-rating-justification').value='Revisi berdasarkan catatan reviewer dan rubrik internal.';"+
      "document.getElementById('ma-rating-justification').dispatchEvent(new Event('input',{bubbles:true}));"+
      "document.getElementById('ma-rating-form').requestSubmit()");
    await until("document.getElementById('ma-message').textContent.includes('berhasil disimpan')",'rating revised');
    await until("!document.getElementById('ma-submit').hidden",'resubmit available');
    await evalJs("window.confirm=()=>true;document.getElementById('ma-submit').click()");
    await until("document.getElementById('ma-review-state').textContent.includes('Menunggu review')",'resubmitted in maker UI');
    await logout();

    await login('reviewer');
    await openPadk();
    await until("document.querySelectorAll('#pdk-list tr[data-preparation-id]').length>0",
      'PADK reviewer can reopen resubmitted draft');
    const padkDecision=(await db.query('SELECT id FROM padk_assessment_preparations LIMIT 1')).rows[0].id;
    await until("!document.getElementById('pdk-list-view').hidden && [...document.querySelectorAll('#pdk-list button[data-open-preparation]')].some(b=>b.dataset.openPreparation==="+JSON.stringify(padkDecision)+" && !b.disabled)",'PADK row is ready');
    await evalJs("[...document.querySelectorAll('#pdk-list button[data-open-preparation]')].find(b=>b.dataset.openPreparation==="+JSON.stringify(padkDecision)+").click()");
    await until("!document.getElementById('pdk-review-form').hidden",
      'PADK reviewer can accept resubmitted draft');
    await evalJs("document.getElementById('pdk-review-decision').value='accept_draft';"+
      "document.getElementById('pdk-review-note').value='Kelengkapan draft ditinjau, belum approval PADK resmi.';"+
      "document.getElementById('pdk-review-form').requestSubmit()");
    await until("document.getElementById('pdk-review-state').textContent.includes('Draft internal diterima')",
      'PADK draft internally accepted only');
    const acceptedPdf=await evalJs("(async()=>{const r=await fetch(document.getElementById('pdk-workpaper-download').href);"+
      "const text=await r.text();return {status:r.status,draftAccepted:text.includes('Status: draft_accepted'),"+
      "notOfficial:text.includes('BUKAN HASIL PENILAIAN PADK')}})()");
    assert.equal(acceptedPdf.status,200);
    assert.equal(acceptedPdf.draftAccepted,true);
    assert.equal(acceptedPdf.notOfficial,true);
    const padkState=await db.query(
      'SELECT status,submission_cycle FROM padk_draft_review_state WHERE preparation_id=$1',
      [padkDecision],
    );
    assert.equal(padkState.rows[0].status,'draft_accepted');
    assert.equal(padkState.rows[0].submission_cycle,2);
    await openMaturity();
    await until("Boolean(document.querySelector('#ma-review-queue [data-ma-review-id]'))",'second review queue item');
    await evalJs("document.querySelector('#ma-review-queue [data-ma-review-id]').click()");
    await until("!document.getElementById('ma-detail').hidden && !document.getElementById('ma-review-form').hidden",'second review form');
    await evalJs("window.confirm=()=>true;"+
      "document.getElementById('ma-review-decision').value='approve';"+
      "document.getElementById('ma-review-note').value='Penilaian sesuai rubrik internal.';"+
      "document.getElementById('ma-review-form').requestSubmit()");
    await until("document.getElementById('ma-review-state').textContent.includes('Disetujui internal')",'approved in reviewer UI');
    assert.equal(await evalJs("document.getElementById('ma-review-form').hidden"),true);
    assert.equal(await evalJs("document.getElementById('ma-export-pdf').hidden"),false);
    const maturityPdf=await evalJs("(async()=>{const r=await fetch("+JSON.stringify('/maturity-assessments/'+fixture.assessmentId+'/report.pdf')+");const pdf=await r.text();return {status:r.status,final:pdf.includes('FINAL INTERNAL'),internal:pdf.includes('BUKAN PENILAIAN RESMI OJK')}})()");
    assert.deepEqual(maturityPdf,{status:200,final:true,internal:true});
    await evalJs("window.__maturityDownload='';document.addEventListener('click',function capture(e){if(e.target instanceof HTMLAnchorElement&&e.target.download.startsWith('nusariksa-maturitas-')){e.preventDefault();window.__maturityDownload=e.target.download;document.removeEventListener('click',capture,true)}},true);document.getElementById('ma-export-pdf').click()");
    await until("window.__maturityDownload==="+JSON.stringify('nusariksa-maturitas-'+fixture.assessmentId+'.pdf'),'maturity PDF download button');
    const events=await db.query(
      'SELECT action,submission_cycle FROM maturity_assessment_review_events '+
      'WHERE assessment_id=$1 ORDER BY id',[fixture.assessmentId],
    );
    assert.deepEqual(events.rows.map(e=>e.action),
      ['SUBMITTED','CHANGES_REQUESTED','SUBMITTED','APPROVED']);
    assert.deepEqual(events.rows.map(e=>e.submission_cycle),[1,1,2,2]);
    const saved=await db.query(
      'SELECT status FROM maturity_assessment_review_state WHERE assessment_id=$1',
      [fixture.assessmentId],
    );
    assert.equal(saved.rows[0].status,'approved');
    await logout();

    await login('viewer');
    await openPadk();
    await until("document.querySelectorAll('#pdk-list tr[data-preparation-id]').length>0",'viewer can list PADK preparations');
    const id=await db.query('SELECT id FROM padk_assessment_preparations LIMIT 1');
    await until("!document.getElementById('pdk-list-view').hidden && [...document.querySelectorAll('#pdk-list button[data-open-preparation]')].some(b=>b.dataset.openPreparation==="+JSON.stringify(id.rows[0].id)+" && !b.disabled)",'PADK row is ready');
    await evalJs("[...document.querySelectorAll('#pdk-list button[data-open-preparation]')].find(b=>b.dataset.openPreparation==="+JSON.stringify(id.rows[0].id)+").click()");
    await until("!document.getElementById('pdk-detail').hidden",'viewer PADK details');
    assert.equal(await evalJs("document.getElementById('pdk-save').hidden"),true);
    assert.equal(await evalJs("document.getElementById('pdk-notes').readOnly"),true);
    await until("document.getElementById('pdk-indicator-list').options.length===81",
      'viewer sees PADK draft indicators');
    assert.equal(await evalJs("document.getElementById('pdk-indicator-save').hidden"),true);
    assert.equal(await evalJs("document.getElementById('pdk-indicator-notes').readOnly"),true);
    assert.equal(await evalJs("document.getElementById('pdk-indicator-rank').disabled"),true);
    await until("document.getElementById('pdk-evidence-list').textContent.includes('bukti-padk-browser.pdf')",
      'viewer sees persisted PADK evidence');
    assert.equal(await evalJs("document.getElementById('pdk-evidence-upload').hidden"),true);
    assert.equal(await evalJs("document.getElementById('pdk-indicator-justification').readOnly"),true);
    await openMaturity();
    assert.equal(await evalJs("document.getElementById('ma-review-queue-panel').hidden"),true);
    assert.equal(await evalJs("document.getElementById('ma-rating-form').hidden"),true);
    assert.equal(await evalJs("document.getElementById('ma-review-form').hidden"),true);
    assert.equal(await evalJs("document.getElementById('ma-submit').hidden"),true);
    await evalJs("document.getElementById('change-password-open').click()");
    await until("document.getElementById('change-password-dialog').open",'password dialog');
    await evalJs("document.getElementById('current-password').value="+JSON.stringify(fixture.password)+";"+
      "document.getElementById('new-password').value='UpdatedViewerPass_2026';"+
      "document.getElementById('confirm-password').value='UpdatedViewerPass_2026';"+
      "document.getElementById('change-password-form').requestSubmit()");
    await until("document.getElementById('app-notice').textContent.includes('Kata sandi telah diganti')",'password changed in browser');
    assert.equal(await evalJs("document.getElementById('change-password-dialog').open"),false);
    const changedAccount=await db.query(
      "SELECT count(*)::int AS count FROM user_account_events WHERE action='PASSWORD_CHANGE'",
    );
    assert.equal(changedAccount.rows[0].count,1);
    await logout();
    await evalJs("document.getElementById('login-email').value='browser-viewer@example.test';"+
      "document.getElementById('login-password').value="+JSON.stringify(fixture.password)+";"+
      "document.getElementById('login-form').requestSubmit()");
    await until("document.getElementById('login-error').textContent.includes('tidak sesuai')",'old password rejected');
    await evalJs("document.getElementById('login-password').value='UpdatedViewerPass_2026';"+
      "document.getElementById('login-form').requestSubmit()");
    await until("!document.getElementById('app-screen').hidden",'new password accepted');
    // Enable MFA through the actual UI; check that password login no longer yields a session.
    await until("!document.getElementById('mfa-open').disabled",'MFA status available');
    await evalJs("document.getElementById('mfa-open').click()");
    await until("document.getElementById('mfa-dialog').open",'MFA setup dialog');
    await evalJs("document.getElementById('mfa-current-password').value='UpdatedViewerPass_2026';"+
      "document.getElementById('mfa-setup-form').requestSubmit()");
    await until("!document.getElementById('mfa-enroll-step').hidden",'TOTP enrollment secret');
    await until("!document.getElementById('mfa-qr').hidden && document.getElementById('mfa-qr').width>100",'local authenticator QR visible');
    assert.equal(await evalJs("document.getElementById('mfa-manual').open"),false);
    const qrPixels=await evalJs("(()=>{const c=document.getElementById('mfa-qr'),p=c.getContext('2d').getImageData(0,0,c.width,c.height).data;return p[0]===255 && p.some((v,i)=>i%4===0 && v===0)})()");
    assert.equal(qrPixels,true);
    const secret=await evalJs("document.getElementById('mfa-setup-secret').textContent");
    assert.match(secret,/^[A-Z2-7]{32}$/);
    const step=Math.floor(Date.now()/30000);
    const totp=totpForStep(base32Decode(secret),step);
    await evalJs("document.getElementById('mfa-confirm-code').value="+JSON.stringify(totp)+";"+
      "document.getElementById('mfa-confirm-form').requestSubmit()");
    await until("!document.getElementById('mfa-recovery-step').hidden",'recovery codes displayed');
    const recovery=await evalJs("document.getElementById('mfa-recovery-codes').textContent");
    const codes=recovery.trim().split(/\s+/);
    assert.equal(codes.length,10);
    assert.equal(await evalJs("document.getElementById('mfa-qr').hidden && document.getElementById('mfa-qr').width===1 && !document.getElementById('mfa-setup-secret').textContent && !document.getElementById('mfa-setup-uri').value"),true);
    assert.equal(await evalJs("document.getElementById('mfa-finish').disabled"),true);
    await evalJs("document.getElementById('mfa-recovery-ack').click();document.getElementById('mfa-finish').click()");
    console.log('PASS: local QR enrollment, manual fallback collapsed, secret cleared, recovery acknowledgement.');
    await logout();
    await evalJs("document.getElementById('login-email').value='browser-viewer@example.test';"+
      "document.getElementById('login-password').value='UpdatedViewerPass_2026';"+
      "document.getElementById('login-form').requestSubmit()");
    await until("!document.getElementById('mfa-login-form').hidden",'MFA challenge after password');
    assert.equal(await evalJs("document.getElementById('app-screen').hidden"),true);
    await evalJs("document.getElementById('mfa-login-code').value="+JSON.stringify(codes[0])+";"+
      "document.getElementById('mfa-login-form').requestSubmit()");
    await until("!document.getElementById('app-screen').hidden",'recovery login accepted');
    console.log((desktopOptions?'WebView2':'Browser')+' E2E PASS: vendor contracts/SLA, findings maker-checker, incidents, TI, PADK, MFA');
  }finally{
    if(desktopOptions)await stopDesktop(browser);else await stopChromium(browser);
  }
}
async function main(){
  const desktop=process.env.NR_DESKTOP_E2E_EXE;
  if(desktop&&(process.platform!=='win32'||process.env.GITHUB_ACTIONS!=='true'))throw new Error('Desktop E2E requires a disposable Windows CI runner.');
  const phase=process.env.NR_DESKTOP_TLS_PHASE;
  if(phase){
    assert.ok(desktop && process.env.NR_DESKTOP_E2E_STANDARD_USER==='1' && ['untrusted','trusted','removed','lan'].includes(phase),'Invalid TLS CI phase');
    if(phase==='lan'){
      await checkDesktopLan({exe:desktop,Cdp,waitFor,delay,openPort});
      return;
    }
    if(phase!=='untrusted'){
      await checkDesktopTls({exe:desktop,Cdp,waitFor,delay,openPort},phase);
      return;
    }
  }
  if(desktop){
    assert.equal(phase,'untrusted','Full desktop E2E requires the untrusted TLS phase');
    assert.ok(process.env.NR_MANAGER_E2E_EXE,'Installed Manager fixture required');
    await checkManagerDesktop({exe:process.env.NR_MANAGER_E2E_EXE,Cdp,waitFor,delay,openPort});
  }
  if(!process.env.DATABASE_URL)throw new Error('DATABASE_URL wajib untuk browser E2E.');
  const pool=createPool();
  let client,server;
  let fixtureReady=!desktop;
  try{
    await runMigrations(pool);
    client=await pool.connect();
    await client.query('BEGIN');
    const fixture=await seed(client);
    const port=desktop?3000:await openPort();
    const origin='http://localhost:'+port;
    server=createServer({
      checkReadiness:async()=>fixtureReady&&(await client.query('SELECT 1')).rowCount===1,
      authDb:client,appOrigin:origin,
      catalogHandlers:{assign:(db,args)=>assignCatalogInTransaction(db,args)},
      startAssessment:(db,args)=>startAssessmentInTransaction(db,args),
      createReadyAssessment:(db,args)=>createReadyAssessmentInTransaction(db,args),
      resultHandlers:{write:(db,args)=>writeAssessmentResultInTransaction(db,args)},
      assetHandlers:{
        create:(db,args)=>createAssetInTransaction(db,args),
        update:(db,args)=>updateAssetInTransaction(db,args),
        archive:(db,args)=>archiveAssetInTransaction(db,args),
      },
      riskHandlers:{
        create:(db,args)=>createRiskInTransaction(db,args),
        update:(db,args)=>updateRiskInTransaction(db,args),
        archive:(db,args)=>archiveRiskInTransaction(db,args),
      },
      incidentHandlers:{
        create:(db,args)=>createIncidentInTransaction(db,args),
        update:(db,args)=>updateIncidentInTransaction(db,args),
        timeline:(db,args)=>appendIncidentTimelineInTransaction(db,args),
        archive:(db,args)=>archiveIncidentInTransaction(db,args),
      },
      findingHandlers:{
        create:(db,args)=>createFindingInTransaction(db,args),
        update:(db,args)=>updateFindingInTransaction(db,args),
        submit:(db,args)=>submitFindingInTransaction(db,args),
        review:(db,args)=>reviewFindingInTransaction(db,args),
        archive:(db,args)=>archiveFindingInTransaction(db,args),
      },
      vendorHandlers:{
        create:(db,args)=>createVendorInTransaction(db,args),
        update:(db,args)=>updateVendorInTransaction(db,args),
        archive:(db,args)=>archiveVendorInTransaction(db,args),
        addContract:(db,args)=>createContractInTransaction(db,args),
        editContract:(db,args)=>updateContractInTransaction(db,args),
        endContract:(db,args)=>archiveContractInTransaction(db,args),
        addReview:(db,args)=>addServiceReviewInTransaction(db,args),
      },
      evidenceKey:'ab'.repeat(32),
      padkEvidenceHandlers:{
        upload:(db,args)=>uploadPadkEvidenceInTransaction(db,args),
      },
      changeUserPassword:(db,args)=>changePasswordInTransaction(db,args),
      createUser:(db,args)=>createPendingAccountInTransaction(db,args),
      activateUser:(db,args)=>activatePendingAccountInTransaction(db,args),
      listUsers:(db,id)=>listAccounts(db,id),
      changeRole:(db,args)=>applyRoleChangeInTransaction(db,args),
      mfaEncryptionKey:Buffer.alloc(32,9).toString('base64'),
      mfaActions:{
        status:mfaStatus,setup:startTotpEnrollment,beginLogin:startMfaLogin,
        confirm:(db,args)=>confirmTotpEnrollmentInTransaction(db,args),
        verifyLogin:async(db,args)=>{
          const result=await verifyMfaLoginInTransaction(db,args);
          if(result.status)throw new MfaError(result.status,result.error);
          return result;
        },
      },
      recoveryHandlers:{
        create:(db,args)=>createRecoveryPlanInTransaction(db,args),
        update:(db,args)=>updateRecoveryPlanInTransaction(db,args),
        archive:(db,args)=>archiveRecoveryPlanInTransaction(db,args),
        addExercise:(db,args)=>addRecoveryExerciseInTransaction(db,args),
      },
      crosswalkHandlers:{
        submit:(db,args)=>recordMappingReviewInTransaction(db,args),
      },
      padkDraftReviewHandlers:{
        submit:(db,args)=>submitPadkDraftInTransaction(db,args),
        review:(db,args)=>reviewPadkDraftInTransaction(db,args),
      },
      padkPreparationHandlers:{
        create:(db,args)=>createPadkPreparationInTransaction(db,args),
        save:(db,args)=>savePadkPreparationInTransaction(db,args),
        saveIndicator:(db,args)=>savePadkIndicatorNoteInTransaction(db,args),
      },
      maturityAssessmentHandlers:{
        create:(db,args)=>createMaturityAssessmentInTransaction(db,args),
        list:(db,args)=>listMaturityAssessments(db,args),
        detail:(db,args)=>getMaturityAssessmentInTransaction(db,args),
        report:buildMaturityReportInTransaction,
        rate:(db,args)=>rateMaturityDomainInTransaction(db,args),
        history:(db,args)=>listMaturityDomainHistory(db,args),
        submit:(db,args)=>submitMaturityAssessmentInTransaction(db,args),
        review:(db,args)=>reviewMaturityAssessmentInTransaction(db,args),
        reviews:(db,args)=>listMaturityReviewHistory(db,args),
        queue:(db,args)=>listPendingMaturityReviews(db,args),
      },
    });
    server.listen(port,'127.0.0.1');await once(server,'listening');
    await runBrowser(origin,client,fixture,desktop?{exe:desktop,enableReady:()=>{fixtureReady=true;}}:undefined);
    if(desktop){
      // Exercise manual endpoint recovery only while the normal local target is unavailable.
      fixtureReady=false;
      await checkDesktopTls({exe:desktop,Cdp,waitFor,delay,openPort},phase);
    }
  }finally{
    if(server){server.close();await once(server,'close');}
    if(client){await client.query('ROLLBACK').catch(()=>{});client.release();}
    await pool.end();
  }
}
main().then(()=>{console.log('PASS: fixture completed including cleanup');}).catch(error=>{console.error(error);process.exitCode=1;});
