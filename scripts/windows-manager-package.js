import {sealBackup,openBackup,BackupPackageError} from '../apps/api/src/manager-backup-package.js';
let password,stage='arguments',action='invalid',inputCode='INVALID';
try{
  const [operation,source,destination]=process.argv.slice(2);
  if(process.argv.length!==5||!['seal','open'].includes(operation))throw Error('Invalid operation');
  action=operation;stage='stdin';
  const chunks=[];let length=0;
  for await(const chunk of process.stdin){
    const bytes=Buffer.isBuffer(chunk)?chunk:Buffer.from(chunk,'utf8');
    length+=bytes.length;
    if(length>1500){inputCode='STDIN_LENGTH';throw Error('Invalid password');}
    chunks.push(bytes);
  }
  const input=Buffer.concat(chunks);
  try{
    if(input.length>=3&&input[0]===239&&input[1]===187&&input[2]===191){inputCode='STDIN_BOM';throw Error('Invalid password encoding');}
    if(input.some(b=>b>127)){inputCode='STDIN_NON_ASCII';throw Error('Invalid password encoding');}
    if(!input.length){inputCode='STDIN_EMPTY';throw Error('Invalid password');}
    const encoded=input.toString('ascii').replace(/\r?\n$/,'');
    if(!/^[A-Za-z0-9+/]+={0,2}$/.test(encoded)){inputCode='STDIN_SYNTAX';throw Error('Invalid password');}
    password=Buffer.from(encoded,'base64');
    if(password.length<16||password.length>1024||password.toString('base64')!==encoded){inputCode='STDIN_BASE64';throw Error('Invalid password');}
  }finally{input.fill(0);for(const chunk of chunks)chunk.fill(0);}
  stage='package';
  if(action==='seal')await sealBackup(source,destination,password);
  else await openBackup(source,destination,password);
  console.log('PASS: authenticated backup package '+action+'.');
}catch(error){
  const safeStage=error instanceof BackupPackageError?error.stage:stage;
  const codes=new Set(['ENOENT','EACCES','EPERM','EEXIST','ENOSPC','EIO','EBUSY','ERR_CRYPTO_INVALID_SCRYPT_PARAMS','ERR_OSSL_EVP_BAD_DECRYPT','ERR_CRYPTO_INVALID_AUTH_TAG','PATH_ROOT_REDIRECT','PATH_LINK_OR_TYPE','PATH_PARENT_REDIRECT','PATH_ALIAS_INVALID','PATH_FILE_REDIRECT']);
  const raw=error instanceof BackupPackageError?error.cause?.code:error?.code;
  const code=stage==='stdin'?inputCode:codes.has(raw)?raw:'INVALID';
  console.error('Backup package failure: operation='+action+' stage='+safeStage+' code='+code);
  process.exitCode=1;
}finally{password?.fill(0);}
