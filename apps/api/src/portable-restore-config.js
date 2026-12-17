import {validDbPort,validLocalOrigin} from './windows-ports.js';
import {createHash} from 'node:crypto';
import {configureEvidenceKeys} from './evidence-keyring.js';
import {readMfaKey} from './totp-mfa.js';

const HEX=/^[0-9a-f]{64}$/i;
const targetKeys=new Set(['DATABASE_URL','APP_ORIGIN','PORT','EVIDENCE_KEYRING','EVIDENCE_ACTIVE_KEY_ID','EVIDENCE_ENCRYPTION_KEY','MFA_ENCRYPTION_KEY']);
export const environmentHash=bytes=>createHash('sha256').update(bytes).digest('hex');

// Restore only data-encryption keys. Do not evaluate or copy arbitrary env
// variables, database credentials, source origins or transport identity.
export function buildPortableEnvironment(target,source,runtimeUrl){
  if(Object.keys(target).some(k=>!targetKeys.has(k))||target.DATABASE_URL!==runtimeUrl||!validLocalOrigin(target.APP_ORIGIN,target.PORT))throw Error('Unexpected destination configuration');
  const url=new URL(runtimeUrl);
  if(url.protocol!=='postgresql:'||url.hostname!=='127.0.0.1'||!validDbPort(url.port)||url.username!=='nusariksa_app'||url.pathname!=='/nusariksa'||url.search||url.hash||!HEX.test(url.password))throw Error('Invalid destination database URL');
  if(typeof source.EVIDENCE_KEYRING!=='string'||typeof source.EVIDENCE_ACTIVE_KEY_ID!=='string')throw Error('Missing source keyring');
  if(source.EVIDENCE_ENCRYPTION_KEY!==undefined&&!HEX.test(source.EVIDENCE_ENCRYPTION_KEY))throw Error('Invalid legacy key');
  const ring=configureEvidenceKeys({legacyKey:source.EVIDENCE_ENCRYPTION_KEY,keysJson:source.EVIDENCE_KEYRING,activeId:source.EVIDENCE_ACTIVE_KEY_ID});
  if(!ring?.keys)throw Error('Invalid source keyring');
  const mfa=readMfaKey(source.MFA_ENCRYPTION_KEY);
  try{
    const serialized=JSON.stringify(Object.fromEntries(Object.entries(ring.keys).map(([id,key])=>[id,key.toString('hex')])));
    const lines=['DATABASE_URL='+runtimeUrl,'APP_ORIGIN='+target.APP_ORIGIN,'PORT='+target.PORT,"EVIDENCE_KEYRING='"+serialized+"'",'EVIDENCE_ACTIVE_KEY_ID='+ring.activeKeyId,'MFA_ENCRYPTION_KEY='+source.MFA_ENCRYPTION_KEY];
    if(source.EVIDENCE_ENCRYPTION_KEY!==undefined)lines.push('EVIDENCE_ENCRYPTION_KEY='+source.EVIDENCE_ENCRYPTION_KEY);
    return lines.join('\n');
  }finally{mfa.fill(0);for(const key of Object.values(ring.keys))key.fill(0);if(ring.legacyKey)ring.legacyKey.fill(0);}
}

// A committed database must use the source keys; an uncommitted database
// must retain its original keys. Unknown configuration is never overwritten.
export function choosePortableEnvironment(meta,current,staged,committed){
  if(!meta||Object.keys(meta).sort().join(',')!=='originalHash,replacementHash'||!HEX.test(meta.originalHash)||!HEX.test(meta.replacementHash)||meta.originalHash===meta.replacementHash)throw Error('Invalid portable journal');
  const hash=environmentHash(current);
  if(!committed){
    if(hash!==meta.originalHash)throw Error('Original configuration changed');
    return current;
  }
  if(hash===meta.replacementHash)return current;
  if(hash!==meta.originalHash||!staged||environmentHash(staged)!==meta.replacementHash)throw Error('Committed configuration unavailable');
  return staged;
}
