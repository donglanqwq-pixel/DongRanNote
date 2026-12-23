// Fault injection for navigation cache failures, not a claim to reproduce a user's device.
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {mkdtempSync, writeFileSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync} from 'node:child_process';
const directory=mkdtempSync(join(tmpdir(),'note-recovery-'));
try {
 writeFileSync(join(directory,'index.html'),'same-release-index');
 writeFileSync(join(directory,'main.dart.js'),'same-release-app');
 execFileSync(process.env.PYTHON_BIN || 'python3',['tool/offline_cache.py',directory]);
 const script=readFileSync(join(directory,'app_offline.js'),'utf8');
 for (const hasConfig of [false,true]) {
  const userData={configuration:hasConfig?{theme:'dark',smartErase:true}:null,notes:['saved note']};
  const before=JSON.stringify(userData);
  for (const failure of ['none','open','match','empty']) {
   let online=true,networkCalls=0,storageAccess=0;
   const handlers={};
   const cache={async match(key){if(failure==='match')throw Error('cache lookup rejected');return failure==='empty'?undefined:{source:'cache',key};}};
   const caches={async open(){if(failure==='open')throw Error('cache open rejected');return cache;}};
   const context={URL,Request,Set,encodeURIComponent,caches,
    self:{registration:{scope:'https://note.test/'},addEventListener:(t,f)=>handlers[t]=f},
    fetch:async request=>{networkCalls++;if(!online)throw Error('offline');return {source:'network',url:request.url};}};
   Object.defineProperty(context,'indexedDB',{get(){storageAccess++;throw Error('Must not touch user data');}});
   Object.defineProperty(context,'localStorage',{get(){storageAccess++;throw Error('Must not touch configuration');}});
   vm.runInNewContext(script,context);
   async function get(path,mode){let response;handlers.fetch({request:{url:'https://note.test/'+path,method:'GET',mode},respondWith:p=>response=p});return await response;}
   // Reproduce the old failure expression: a healthy network cannot rescue it.
   if(failure==='open'||failure==='match') await assert.rejects(caches.open().then(async c=>(await c.match('index.html'))||context.fetch({url:'https://note.test/'})));
   for(let reload=0;reload<2;reload++) {
    assert.equal((await get('','navigate')).source,failure==='none'?'cache':'network');
    assert.equal((await get('main.dart.js','cors')).source,failure==='none'?'cache':'network');
   }
   const n=networkCalls;assert.equal(await get('configuration.json','cors'),undefined);assert.equal(networkCalls,n);
   online=false;
   if(failure==='none') assert.equal((await get('','navigate')).source,'cache');
   else await assert.rejects(get('','navigate'),/offline/); // No fake success/empty config.
   assert.equal(storageAccess,0);assert.equal(JSON.stringify(userData),before);
  }
 }
 const html=readFileSync('web/index.html','utf8');
 assert(html.indexOf('window.noteUpdates?.start()')<html.indexOf('src="flutter_bootstrap.js"'));
 assert(readFileSync('web/flutter_bootstrap.js','utf8').includes('}).catch(error =>'));
 console.log('PASS: cold/warm navigation, cache-open/match rejection reproduced and recovered online, offline cached success/missing failure, with/without untouched configuration fixture, startup check before Flutter. VM contracts only.');
} finally {rmSync(directory,{recursive:true,force:true});}
