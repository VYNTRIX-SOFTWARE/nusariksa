// The input is accepted only over the local, elevated setup process pipe.
export function parseInitialSetupInput(encoded,code){
  if(typeof encoded!=='string'||encoded.length>16384||!/^[A-Za-z0-9+/]+={0,2}$/.test(encoded))throw Error('Invalid setup input');
  const bytes=Buffer.from(encoded,'base64');
  try{
    if(bytes.toString('base64')!==encoded)throw Error('Invalid setup input');
    const value=JSON.parse(bytes.toString('utf8'));
    const fields=['institutionName','institutionKind','email','password','confirmation','code'];
    if(!value||typeof value!=='object'||Array.isArray(value)||Object.keys(value).length!==fields.length||
      !fields.every(k=>Object.hasOwn(value,k)&&typeof value[k]==='string')||
      value.code!==code||value.password===code||value.password!==value.confirmation||
      Buffer.byteLength(value.password,'utf8')<12||Buffer.byteLength(value.password,'utf8')>1024)
      throw Error('Invalid setup input');
    return {institutionName:value.institutionName,institutionKind:value.institutionKind,email:value.email,password:value.password};
  }finally{bytes.fill(0);}
}
