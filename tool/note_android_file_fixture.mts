// Test-only loopback center + native Windows ordinary-file recipient.
// Does not start an emulator or touch adb. Commands use atomic JSON files.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import { mkdir, readFile, rename, writeFile, rm } from 'node:fs/promises';
import { createServer } from 'node:https';
import { join, resolve } from 'node:path';
import { createInterface } from 'node:readline';
import { setTimeout as delay } from 'node:timers/promises';
import { buildApp } from '../../GlobalSend/server/src/server.ts';
import { approveFixtureApplications } from './note_fixture_approval.mts';

const [pki, dart] = process.argv.slice(2);
assert.ok(pki && dart);
const base = resolve('build/verification/sdk117-avd');
const { runId, origin } = JSON.parse(await readFile(join(base,'config.json'),'utf8'));
assert.match(runId, /^note117[a-f0-9]{32}$/);
assert.equal(origin,'https://127.0.0.1:61371');
const preflight = process.argv.includes('--preflight');
const root = join(base,preflight ? 'preflight-'+randomUUID() : runId);
await mkdir(root);
const gsRoot = resolve('../GlobalSend');
const note = 'com.donglan.dongrannote';
const gs = 'dev.globalsend.globalsend';
const caPem = await readFile(join(pki,'ca.pem'),'utf8');
assert.equal(caPem,await readFile(join(base,'res/raw/note_sync_test_ca.pem'),'utf8'));
const center = join(root,'center');
const app = await buildApp({dataDir:center,publicBaseUrl:'https://fixture.invalid/gs',diskReserve:0,log:false});
await approveFixtureApplications(app,gsRoot,[note,gs]);
const stats = { loginRequests:0,androidEnrollments:0,capabilities:[] as string[][],invalid:false };
const server = createServer({cert:await readFile(join(pki,'server.pem')),key:await readFile(join(pki,'server-key.pem'))},async(req,res)=>{
  try {
    const chunks:Buffer[]=[];
    for await(const chunk of req) chunks.push(Buffer.from(chunk));
    const payload=Buffer.concat(chunks);
    const path=req.url!;
    const result=await app.inject({method:req.method,url:path,headers:req.headers,...(payload.length ? {payload} : {})});
    console.log(path.split('?')[0],result.statusCode);
    if(result.statusCode>=200 && result.statusCode<300){
      if(path.endsWith('/authorization') && JSON.parse(payload.toString()).applicationId===note) stats.loginRequests++;
      if(path.endsWith('/enroll') && payload.includes(note)) stats.androidEnrollments++;
      if(path.endsWith('/capabilities')){
        const value=JSON.parse(payload.toString());
        assert.deepEqual(value,{capabilities:['sendFiles']});
        stats.capabilities.push(value.capabilities);
      }
    }
    res.writeHead(result.statusCode,{'Content-Type':'application/json'});res.end(result.body);
  } catch {stats.invalid=true;res.writeHead(500);res.end('{}');}
});
async function publish(name:string,data:unknown){
  const file=join(root,name+'.json');
  await writeFile(file+'.writing',JSON.stringify(data));
  await rename(file+'.writing',file);
}
try {
  await app.ready();
  await new Promise<void>((done,reject)=>{server.once('error',reject);server.listen(61371,'127.0.0.1',done);});
  const trust=(await app.inject({method:'POST',url:'/gs/api/sdk/v1/info',payload:{}})).json();
  const config=join(root,'receiver.json');
  await writeFile(config,JSON.stringify({root,dll:resolve('third_party/globalsend_sdk/windows/globalsend_sdk.dll'),
    origin,caPem,instanceId:trust.instanceId,issuerPem:trust.issuerPublicKeyPem,applicationId:gs,
    installationId:randomUUID(),bindIp:'127.0.0.1',publishedIp:'10.0.2.2'}));
  const child=spawn(dart,['--packages='+resolve('.dart_tool/package_config.json'),resolve('tool/note_file_delivery_host.dart'),config],
    {windowsHide:true,stdio:['pipe','pipe','inherit']});
  const lines=createInterface({input:child.stdout})[Symbol.asyncIterator]();
  async function ask(request?:object){
    if(request) child.stdin.write(JSON.stringify(request)+'\n');
    const next=await lines.next();assert.ok(!next.done);
    return JSON.parse(next.value);
  }
  try {
    const ready=await ask();assert.ok(ready.ok);
    await publish('ready',ready);
    if(preflight){
      assert.ok((await ask({op:'exit'})).ok);
      console.log('Loopback HTTPS, PKCE and receiver ready');
    }
    const deadline=Date.now()+(preflight ? 0 : 35*60000);
    for(let i=1; Date.now()<deadline;) {
      let cmd;
      try {cmd=JSON.parse(await readFile(join(root,'request-'+i+'.json'),'utf8'));}
      catch(e:any){if(e.code!=='ENOENT')throw e;await delay(150);continue;}
      const result=cmd.op==='stats'?{ok:true,...stats}:await ask(cmd);
      await publish('response-'+i,result);i++;
      if(cmd.op==='exit')break;
    }
  } finally {
    child.stdin.end();
    if(child.exitCode===null)await new Promise<void>(done=>child.once('exit',()=>done()));
    await publish('result',{...stats,receiverExit:child.exitCode});
  }
} finally {
  server.close();
  await app.close();
  await rm(center,{recursive:true});
}
