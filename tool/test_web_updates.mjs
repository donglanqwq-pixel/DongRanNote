// Deterministic SW/client contracts; real Safari lifecycle still needs device QA.
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {mkdtempSync, writeFileSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync} from 'node:child_process';
const dir = mkdtempSync(join(tmpdir(), 'note-update-'));
const stores = new Map([['another-app', new Map([['data', 'keep']])]]);
let network = true, corrupt = false, clients = [{id:'editor',url:'https://note.test/'}];
const scope = 'https://note.test/';
const cache = name => {
  if (!stores.has(name)) stores.set(name,new Map());
  const entries=stores.get(name);
  return {async addAll(requests) {
    assert(requests.every(r=>r.cache==='reload' && r.integrity.startsWith('sha256-')));
    if (!network || corrupt) throw Error('download/integrity failure');
    for (const request of requests) entries.set(request.url,{release:release,url:request.url});
  },async match(url) {return entries.get(String(url));}};
};
let release;
function build(version) {
  release=version;
  writeFileSync(join(dir,'index.html'),`release ${version}`);
  writeFileSync(join(dir,'main.dart.js'),`app ${version}`);
  execFileSync(process.env.PYTHON_BIN || 'python3',['tool/offline_cache.py',dir]);
  const h={};let skipped=false;
  const self={registration:{scope},addEventListener:(t,f)=>h[t]=f,
    skipWaiting:async()=>{skipped=true;},
    clients:{matchAll:async()=>clients,claim:async()=>{}}};
  vm.runInNewContext(readFileSync(join(dir,'app_offline.js'),'utf8'),{
    self,URL,Request,Set,encodeURIComponent,
    caches:{open:async n=>cache(n),keys:async()=>[...stores.keys()],delete:async n=>stores.delete(n)},
    fetch:async()=>{if (!network) throw Error('offline');return {network:true};}});
  return {h,get skipped(){return skipped;},async run(t,extra={}){
    let promise;h[t]({...extra,waitUntil:p=>promise=p});await promise;},
    async nav(){let p;h.fetch({request:{url:scope,method:'GET',mode:'navigate'},respondWith:x=>p=x});return await p;}};
}
try {
 const a=build('A');await a.run('install');await a.run('activate');
 assert.equal((await a.nav()).release,'A');network=false;
 assert.equal((await a.nav()).release,'A');network=true;
 const b=build('B');await b.run('install');
 assert.equal(b.skipped,false);assert.equal((await a.nav()).release,'A');
 const replies=[];clients.push({id:'other',url:scope});
 await b.run('message',{data:{type:'NOTE_APPLY_UPDATE'},source:{id:'editor',postMessage:m=>replies.push(m)}});
 assert.equal(b.skipped,false);assert.equal(replies[0].type,'NOTE_UPDATE_BUSY');
 clients=clients.slice(0,1);
 await b.run('message',{data:{type:'NOTE_APPLY_UPDATE'},source:{id:'editor'}});
 assert.equal(b.skipped,true);await b.run('activate');assert.equal((await b.nav()).release,'B');
 // Second deployment fails to download: B must remain usable offline.
 const broken=build('broken');corrupt=true;
 await assert.rejects(broken.run('install'));corrupt=false;network=false;
 assert.equal((await b.nav()).release,'B');network=true;
 const c=build('C');await c.run('install');assert.equal(c.skipped,false);
 await c.run('message',{data:{type:'NOTE_APPLY_UPDATE'},source:{id:'editor'}});
 await c.run('activate');assert.equal((await c.nav()).release,'C');
 assert.equal(stores.size,2);assert.equal(stores.get('another-app').get('data'),'keep');
 network=false;assert.equal((await c.nav()).release,'C');
 assert(!readFileSync(join(dir,'app_offline.js'),'utf8').includes('indexedDB'));
} finally {rmSync(dir,{recursive:true,force:true});}
// Update UI: deferred update, explicit consent, no unsolicited refresh, resume checks.
const events={},swEvents={},regEvents={},intervals=[],timeouts=[];
function element() {return {
  hidden:false,handlers:{},open:false,modal:false,
  showModal(){assert.equal(this.open,false);this.open=true;this.modal=true;},
  close(){this.open=false;this.modal=false;},
  setAttribute(name){assert.equal(name,'open');this.open=true;},
  removeAttribute(name){assert.equal(name,'open');this.open=false;},
  focus(){},addEventListener(t,f){this.handlers[t]=f;},
};}
const ids=['note-update','note-update-title','note-update-message','note-update-actions',
  'note-update-progress','note-update-apply','note-update-later'];
const elements=Object.fromEntries(ids.map(id=>[id,element()]));
const [panel,title,message,actions,progress,apply,later]=ids.map(id=>elements[id]);
let reloads=0,updates=0,posted=[],options;
const registration={waiting:{postMessage:m=>posted.push(m)},update:async()=>{updates++;},addEventListener:(t,f)=>regEvents[t]=f};
const navigator={onLine:true,serviceWorker:{controller:{},addEventListener:(t,f)=>swEvents[t]=f,register:async(u,o)=>{options=o;return registration;}}};
const document={hidden:false,baseURI:scope,getElementById:id=>elements[id],addEventListener:(t,f)=>events[t]=f};
const window={isSecureContext:true,addEventListener:(t,f)=>events[t]=f};
vm.runInNewContext(readFileSync('web/app_updates.js','utf8'),{window,document,navigator,URL,console,location:{reload:()=>reloads++},setTimeout:(fn,ms)=>timeouts.push({fn,ms}),setInterval:f=>intervals.push(f)});
await window.noteUpdates.start();assert.equal(options.updateViaCache,'none');
swEvents.controllerchange();assert.equal(reloads,0);
later.handlers.click();assert.equal(panel.open,false);assert.equal(reloads,0);
await intervals[0]();assert.equal(panel.open,true);assert.equal(panel.modal,false);
assert.equal(message.hidden,true);
// Exercise the polling branches while idle, before any activation request.
const before=updates;
navigator.onLine=false;await intervals[0]();assert.equal(updates,before);
navigator.onLine=true;document.hidden=true;await intervals[0]();assert.equal(updates,before);
document.hidden=false;
let failedPollCalls=0;
registration.update=async()=>{failedPollCalls++;throw Error('simulated offline fetch');};
await intervals[0]();assert.equal(failedPollCalls,1);assert.equal(reloads,0);
assert.equal(actions.hidden,false);assert.equal(posted.length,0);
// A failed check must release its checking guard so a later online retry runs.
registration.update=async()=>{updates++;};
await events.online();assert.equal(updates,before+1);assert.equal(reloads,0);
await events.visibilitychange();assert.equal(updates,before+2);
// No runtime save bridge yet: activation stays unrequested.
await apply.handlers.click();assert.equal(posted.length,0);assert.equal(panel.modal,false);
assert.match(title.textContent,/还不能更新/);
// A rejected save leaves the current tab and the installed worker untouched.
window.qingjianFlushBeforeClose=async()=>{throw Error('save failed');};
await apply.handlers.click();assert.equal(posted.length,0);assert.equal(panel.modal,false);
assert.match(title.textContent,/保存未完成/);assert.equal(message.hidden,false);
// A distinct worker may supersede the offer while storage is still committing.
const oldWorker=registration.waiting;
window.qingjianFlushBeforeClose=async()=>{registration.waiting={postMessage:m=>posted.push(m)};return true;};
await apply.handlers.click();assert.equal(posted.length,0);assert.equal(panel.modal,false);
assert.notEqual(registration.waiting,oldWorker);
assert.match(title.textContent,/更新已变化/);
let finishSave, saves=0;
window.qingjianFlushBeforeClose=()=>{saves++;return new Promise(resolve=>{finishSave=resolve;});};
const consent=apply.handlers.click();
assert.equal(panel.modal,true);assert.equal(actions.hidden,true);assert.equal(progress.hidden,false);
assert.match(title.textContent,/正在保存/);assert.equal(posted.length,0);
await apply.handlers.click();assert.equal(saves,1);
swEvents.controllerchange();assert.equal(reloads,0);
let prevented=false;panel.handlers.cancel({preventDefault(){prevented=true;}});assert.equal(prevented,true);
let stopped=0;
const key=code=>({code,repeat:false,stopImmediatePropagation(){stopped++;}});
events.keydown(key('Escape'));assert.equal(stopped,1);
events.keyup(key('ControlLeft'));assert.equal(stopped,1);
events.keyup(key('Escape'));assert.equal(stopped,2);
const pointerEvent=type=>({type, dataTransfer:{dropEffect:'copy'},
  stopped:false, prevented:false,
  stopImmediatePropagation(){this.stopped=true;}, preventDefault(){this.prevented=true;}});
for (const type of ['dragenter','dragover','drop','wheel','contextmenu','paste']) {
  const event=pointerEvent(type);events[type](event);
  assert.equal(event.stopped,true);
  assert.equal(event.prevented,type.startsWith('drag') || type==='drop');
  if(event.prevented)assert.equal(event.dataTransfer.dropEffect,'none');
}
finishSave(true);await consent;
assert.equal(posted[0].type,'NOTE_APPLY_UPDATE');assert.equal(reloads,0);
swEvents.message({source:registration.waiting,data:{type:'NOTE_UPDATE_BUSY',requestId:posted[0].requestId}});swEvents.controllerchange();assert.equal(reloads,0);
assert.equal(panel.modal,false);assert.match(title.textContent,/其他窗口/);
events.keydown(key('Escape'));assert.equal(stopped,2);
const drop=pointerEvent('drop');events.drop(drop);assert.equal(drop.stopped,false);
window.qingjianFlushBeforeClose=async()=>true;
await apply.handlers.click();assert.equal(panel.modal,true);
// Fire the actual registered 15s timeout callback, not just a static assertion.
assert.equal(timeouts.at(-1).ms,15000);timeouts.at(-1).fn();
assert.equal(panel.modal,true);assert.equal(actions.hidden,true);assert.equal(reloads,0);
assert.match(title.textContent,/仍在更新/);
// A delayed BUSY from an earlier attempt cannot unlock an irreversible attempt.
swEvents.message({source:registration.waiting,data:{type:'NOTE_UPDATE_BUSY',requestId:posted[0].requestId}});
assert.equal(panel.modal,true);
swEvents.controllerchange();assert.equal(reloads,1);assert.equal(panel.modal,true);
console.log('PASS: scoped offline releases, failed candidate rollback, online checks, deferred update, save barrier/retry, superseded worker, multi-window guard, activation timeout and stale replies.');
