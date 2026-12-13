import {parseEnv} from 'node:util';
import {validDbPort,validLocalOrigin} from './windows-ports.js';
import {loadWindowsApplicationEnvironment} from './windows-transport-config.js';

const required=['DATABASE_URL','APP_ORIGIN','PORT','EVIDENCE_KEYRING','EVIDENCE_ACTIVE_KEY_ID','MFA_ENCRYPTION_KEY'];
const allowed=new Set([...required,'EVIDENCE_ENCRYPTION_KEY']);
const fail=()=>{throw Error('Invalid protected application environment');};

// Validate before changing any process state. Never fall back to inherited
// values, including optional legacy keys or libpq configuration.
export function isolateWindowsEnvironment(text,environment=process.env){
  const config=parseEnv(text);
  if(Object.keys(config).some(k=>!allowed.has(k))||required.some(k=>!Object.hasOwn(config,k)||!config[k]))fail();
  let db;
  try{db=new URL(config.DATABASE_URL);}catch{fail();}
  if(db.protocol!=='postgresql:'||db.hostname!=='127.0.0.1'||!validDbPort(db.port)||db.username!=='nusariksa_app'||db.pathname!=='/nusariksa'||db.search||db.hash||!/^[a-f0-9]{64}$/.test(db.password)||!validLocalOrigin(config.APP_ORIGIN,config.PORT))fail();
  for(const key of Object.keys(environment)){
    const upper=key.toUpperCase();
    if(allowed.has(upper)||/^PG[A-Z0-9_]+$/.test(upper))delete environment[key];
  }
  for(const key of Object.keys(config))environment[key]=config[key];
  return config;
}

export async function configureWindowsEnvironment(directory){
  const text=await loadWindowsApplicationEnvironment(directory);
  return isolateWindowsEnvironment(text);
}
