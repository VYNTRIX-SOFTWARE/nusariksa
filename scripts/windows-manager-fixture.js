import {validDbPort} from '../apps/api/src/windows-ports.js';
// Synthetic Manager recovery fixture on a disposable hosted Windows server only.
import {readFile} from 'node:fs/promises';
import {parseEnv} from 'node:util';
import {verifyPassword} from '../apps/api/src/passwords.js';
import {readMfaKey,startTotpEnrollment,confirmTotpEnrollmentInTransaction,base32Decode,totpForStep} from '../apps/api/src/totp-mfa.js';
import {createPool} from '../apps/api/src/database.js';
import {createCatalogInTransaction,addControlInTransaction,
  publishVersionInTransaction,assignCatalogInTransaction} from '../apps/api/src/control-catalogs.js';
import {createAssessmentInTransaction,startAssessmentInTransaction} from '../apps/api/src/assessments.js';
import {uploadEvidenceInTransaction} from '../apps/api/src/assessment-evidence.js';
import {createPadkPreparationInTransaction} from '../apps/api/src/padk-preparations.js';
import {savePadkIndicatorNoteInTransaction} from '../apps/api/src/padk-preparation-indicators.js';
import {uploadPadkEvidenceInTransaction} from '../apps/api/src/padk-evidence.js';
import {configureEvidenceKeys} from '../apps/api/src/evidence-keyring.js';

if(process.platform!=='win32'||process.env.GITHUB_ACTIONS!=='true'||process.env.RUNNER_ENVIRONMENT!=='github-hosted'||process.env.NR_MANAGER_CI!=='1'||process.argv.length!==4)throw Error('Hosted Windows fixture required');
const provision=parseEnv(await readFile(process.argv[2],'utf8'));
const config=parseEnv(await readFile(process.argv[3],'utf8'));
const url=new URL(provision.NR_OWNER_URL);
if(url.protocol!=='postgresql:'||url.hostname!=='127.0.0.1'||!validDbPort(url.port)||url.username!=='nusariksa_owner'||url.pathname!=='/nusariksa'||url.search||url.hash||!/^[a-f0-9]{64}$/.test(url.password))throw Error('Dedicated fixture required');
const keyring=configureEvidenceKeys({keysJson:config.EVIDENCE_KEYRING,activeId:config.EVIDENCE_ACTIVE_KEY_ID});
if(!keyring?.keys||typeof config.MFA_ENCRYPTION_KEY!=='string')throw Error('Synthetic keys missing');
const mfaKey=readMfaKey(config.MFA_ENCRYPTION_KEY);
const pool=createPool(url.href);
const db=await pool.connect();
try{
  await db.query('BEGIN');
  const institution=await db.query("SELECT id FROM institutions WHERE name='Recovery Fixture BPR' AND kind='BPR'");
  const password='Synthetic-manager-recovery-fixture-2026';
  const user=await db.query(
    "SELECT u.id,u.password_hash FROM users u JOIN user_roles r ON r.user_id=u.id WHERE u.email='recovery-fixture@example.test' AND u.status='active' AND r.role='SUPER_ADMIN'");
  if(institution.rowCount!==1||user.rowCount!==1||!await verifyPassword(password,user.rows[0].password_hash))throw Error('Installed initial administrator not verified');
  const actorId=user.rows[0].id;
  await db.query("INSERT INTO user_roles(user_id,role) VALUES ($1,'IT_OFFICER')",[actorId]);
  const catalog=await createCatalogInTransaction(db,{
    actorId,code:'RECOVERY_TEST',title:'Synthetic recovery controls'});
  const versionId=catalog.currentVersion.id;
  const control=await addControlInTransaction(db,{
    actorId,versionId,code:'BACKUP',title:'Encrypted evidence backup test'});
  await publishVersionInTransaction(db,{actorId,versionId});
  const assessment=await createAssessmentInTransaction(db,{
    actorId,title:'Recovery test',periodStart:'2026-01-01',periodEnd:'2026-12-31'});
  await assignCatalogInTransaction(db,{actorId,assessmentId:assessment.id,versionId});
  await startAssessmentInTransaction(db,{actorId,id:assessment.id});
  const payload={fileName:'synthetic.pdf',mediaType:'application/pdf',
    contentBase64:Buffer.from('%PDF-1.4\nSYNTHETIC RECOVERY FILE\n%%EOF').toString('base64')};
  await uploadEvidenceInTransaction(db,{actorId,assessmentId:assessment.id,
    controlId:control.id,...payload,key:keyring});
  const prep=await createPadkPreparationInTransaction(db,{
    actorId,title:'PADK recovery synthetic test',category:2,
    periodStart:'2026-01-01',periodEnd:'2026-12-31'});
  await savePadkIndicatorNoteInTransaction(db,{
    actorId,id:prep.id,number:1,preparationNotes:'SOP synthetic recovery',
    evidencePlan:'Bukti restore test',expectedRevision:0});
   await uploadPadkEvidenceInTransaction(db,{actorId,id:prep.id,
    number:1,...payload,key:keyring});
  const enrollment=await startTotpEnrollment(db,{userId:actorId,currentPassword:password,key:mfaKey});
  const secret=base32Decode(enrollment.secret);
  try{
    await confirmTotpEnrollmentInTransaction(db,{userId:actorId,key:mfaKey,code:totpForStep(secret,Math.floor(Date.now()/30000))});
  }finally{secret.fill(0);}
  await db.query('COMMIT');
  console.log('PASS: synthetic recovery fixture with two evidence records and one MFA factor.');
}catch{
  await db.query('ROLLBACK');throw new Error('Synthetic recovery fixture failed');
}finally{mfaKey.fill(0);db.release();await pool.end();}
