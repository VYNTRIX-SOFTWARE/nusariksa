import {readFileSync,writeFileSync} from 'node:fs';
import {join} from 'node:path';
import {pathToFileURL} from 'node:url';
const property=(name,value)=>({name,value:String(value)});
const licenses=value=>typeof value==='string'&&value.trim()?[{license:{name:value}}]:undefined;
function requireValue(ok){if(!ok)throw Error('Invalid distribution inventory input');}
const gitHash=value=>typeof value==='string'&&/^[0-9a-f]{40}$/.test(value);
const names=['node','postgresql','winsw','webview2'];
const component=(type,name,version,ref,extra={})=>({type,name,version,'bom-ref':ref,...extra});
export function makeSbom({npm,cargo,runtimes,head,tree,installed}){
  requireValue(gitHash(head)&&gitHash(tree)&&npm.lockfileVersion===3&&npm.packages&&Array.isArray(cargo.packages));
  requireValue(Object.keys(runtimes).sort().join(',')===names.slice().sort().join(','));
  const components=[],refs=new Set();
  function add(c){requireValue(!refs.has(c['bom-ref'])&&typeof c.version==='string'&&c.version.length>0);refs.add(c['bom-ref']);components.push(c);}
  for(const [path,p] of Object.entries(npm.packages)){
    if(!path||p.dev)continue;
    requireValue(/^(?:node_modules\/(?:@[^/]+\/)?[^/]+\/)*node_modules\/(?:@[^/]+\/)?[^/]+$/.test(path)&&!path.includes('..'));
    const actual=installed(path);
    if(!actual){requireValue(p.optional===true);continue;}
    requireValue(actual.version===p.version&&typeof actual.name==='string'&&typeof p.integrity==='string'&&/^sha512-[A-Za-z0-9+/]+={0,2}$/.test(p.integrity));
    const digest=Buffer.from(p.integrity.slice(7),'base64');requireValue(digest.length===64);
    add(component('library',actual.name,p.version,'npm:'+path,{purl:'pkg:npm/'+actual.name.split('/').map(encodeURIComponent).join('/')+'@'+encodeURIComponent(p.version),hashes:[{alg:'SHA-512',content:digest.toString('hex')}],licenses:licenses(p.license),properties:[property('nusariksa:scope','installed-production-npm'),property('nusariksa:hash-scope','registry-tarball'),property('nusariksa:lock-path',path)]}));
  }
  requireValue(components.some(c=>c.name==='pg'));
  for(const p of cargo.packages){
    if(!p.source){requireValue(p.name==='nusariksa-desktop');continue;}
    requireValue(p.source==='registry+https://github.com/rust-lang/crates.io-index'&&/^[a-zA-Z0-9_-]+$/.test(p.name));
    add(component('library',p.name,p.version,'cargo:'+p.name+'@'+p.version,{purl:'pkg:cargo/'+p.name+'@'+encodeURIComponent(p.version),licenses:licenses(p.license),properties:[property('nusariksa:scope','cargo-resolved-target-and-build-dependencies')]}));
  }
  requireValue(components.some(c=>c.name==='tauri'));
  for(const name of names){
    const p=runtimes[name];
    requireValue(typeof p.url==='string'&&p.url.startsWith('https://')&&/^[a-f0-9]{64}$/.test(p.sha256));
    add(component('application',name,p.version,'runtime:'+name,{hashes:[{alg:'SHA-256',content:p.sha256}],externalReferences:[{type:'distribution',url:p.url}],properties:[property('nusariksa:scope','upstream-distribution-archive'),property('nusariksa:publisher-checksum-verified',p.publisherChecksumVerified===true?'true':'not-established')]}));
  }
  components.sort((a,b)=>a['bom-ref']<b['bom-ref']?-1:a['bom-ref']>b['bom-ref']?1:0);
  return {bomFormat:'CycloneDX',specVersion:'1.5',version:1,metadata:{component:component('application','NusaRiksa','0.1.0-beta.1','nusariksa',{licenses:[{expression:'AGPL-3.0-only'}]}),properties:[property('nusariksa:git-head',head),property('nusariksa:git-tree',tree),property('nusariksa:target','x86_64-pc-windows-msvc'),property('nusariksa:coverage','inventory; bundled runtime internals and final binary composition not enumerated'),property('nusariksa:release-status','evaluation-only')]},components};
}
if(process.argv[1]&&import.meta.url===pathToFileURL(process.argv[1]).href){
  try{
    const [app,cargoFile,lockFile,head,tree,out]=process.argv.slice(2);requireValue(process.argv.length===8);
    const read=path=>JSON.parse(readFileSync(path,'utf8').replace(/^\uFEFF/,''));
    const sbom=makeSbom({npm:read(join(app,'package-lock.json')),cargo:read(cargoFile),runtimes:read(lockFile),head,tree,installed:path=>{
      try{return read(join(app,path,'package.json'));}catch(error){if(error.code==='ENOENT')return null;throw error;}
    }});
    writeFileSync(out,JSON.stringify(sbom,null,2)+'\n',{flag:'wx'});
    console.log('PASS: distribution SBOM components='+sbom.components.length);
  }catch{console.error('Distribution SBOM generation failed.');process.exitCode=1;}
}
