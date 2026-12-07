import test from 'node:test';
import assert from 'node:assert/strict';
import {makeSbom} from './windows-distribution-sbom.js';
const input=()=>({head:'a'.repeat(40),tree:'b'.repeat(40),npm:{lockfileVersion:3,packages:{'':{},'node_modules/pg':{version:'8.23.0',integrity:'sha512-'+Buffer.alloc(64).toString('base64'),license:'MIT'},'node_modules/optional':{optional:true,version:'1.0.0'}}},installed:path=>path==='node_modules/pg'?{name:'pg',version:'8.23.0'}:null,cargo:{packages:[{name:'nusariksa-desktop',version:'0.1.0-beta.1',source:null},{name:'tauri',version:'2.13.0',source:'registry+https://github.com/rust-lang/crates.io-index',license:'Apache-2.0 OR MIT'}]},runtimes:Object.fromEntries(['node','postgresql','winsw','webview2'].map(name=>[name,{version:'1.0.0',url:'https://example.test/archive',sha256:'a'.repeat(64)}]))});
test('distribution SBOM binds exact source, inventories runtime and build components',()=>{
  const i=input(),a=makeSbom(i);assert.deepEqual(a,makeSbom(i));assert.equal(a.components.length,6);
  assert.equal(a.metadata.properties.find(p=>p.name==='nusariksa:git-head').value,i.head);
  assert.equal(a.components.filter(c=>c['bom-ref'].startsWith('runtime:')).length,4);
  assert.ok(!JSON.stringify(a).includes('node_modules/optional'));
});
test('distribution SBOM rejects missing mandatory dependency, drift, unsafe registry and malformed runtime hash',()=>{
  let i=input();i.installed=()=>null;assert.throws(()=>makeSbom(i));
  i=input();i.installed=()=>({name:'pg',version:'9.0.0'});assert.throws(()=>makeSbom(i));
  i=input();i.cargo.packages[1].source='git+https://example.test';assert.throws(()=>makeSbom(i));
  i=input();i.runtimes.node.sha256='bad';assert.throws(()=>makeSbom(i));
});
