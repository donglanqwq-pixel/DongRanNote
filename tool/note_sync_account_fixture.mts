// Run with the adjacent GlobalSend server's tsx loader, via run_project.ps1.
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { createServer } from 'node:https';
import { spawn } from 'node:child_process';
import { join, resolve } from 'node:path';
import { keys, certificate } from './note_sync_test_cert.mts';
import { buildApp } from '../../GlobalSend/server/src/server.ts';
import { accountFixture } from '../../GlobalSend/server/test/sdk_account_fixture.ts';

const dir = await mkdtemp(resolve('build/tool-temp/note-login-'));
const app = await buildApp({dataDir:join(dir,'center'),publicBaseUrl:'https://fixture.invalid/gs',diskReserve:0,log:false});
const users = accountFixture(app, '/gs');
const ca = keys(), pair = keys();
const caPem = certificate(ca,'note-ca','note-ca',ca.privateKey,true);
const cert = certificate(pair,'localhost','note-ca',ca.privateKey,false,true);
let requests=0, enrollments=0, declarations=0, cancellations=0;
const installations = new Set<string>();
const server = createServer({cert,key:pair.privateKey.export({type:'pkcs8',format:'pem'})},async(req,res)=>{
  try {
    const chunks: Buffer[]=[];
    for await(const chunk of req) chunks.push(Buffer.from(chunk));
    const payload=Buffer.concat(chunks);
    const path=req.url!;
    const body=payload.length ? JSON.parse(payload.toString()) : {};
    if(path.endsWith('/authorization/exchange')) {
      if(body.action==='cancel') cancellations++;
      if(requests===2 && body.action==='confirm') {
        await app.inject({method:'POST',url:path,payload:{...body,action:'cancel'}});
      }
    }
    const response=await app.inject({method:req.method,url:path,headers:req.headers,
      ...(payload.length ? {payload} : {})});
    console.log(path.split('?')[0],response.statusCode);
    if(response.statusCode>=200 && response.statusCode<300) {
      if(path.endsWith('/authorization')) {
        assert.ok(body.installationId);
        installations.add(body.installationId);
        if(++requests===3) await users.approve('note',response.json().id,'com.donglan.dongrannote');
      }
      if(path.endsWith('/enroll')) enrollments++;
      if(path.endsWith('/capabilities')) {
        assert.deepEqual(body,{capabilities:['sendFiles']});
        declarations++;
      }
    }
    res.writeHead(response.statusCode,{'Content-Type':'application/json'});res.end(response.body);
  } catch {res.writeHead(500);res.end('{}');}
});
try {
  await app.ready();
  await new Promise<void>((done,reject)=>{server.once('error',reject);server.listen(0,'127.0.0.1',done);});
  const address=server.address();assert.ok(address && typeof address!=='string');
  const config={dir,caPem,origin:'https://127.0.0.1:'+address.port};
  const child=spawn('pwsh',['-NoProfile','-File',resolve('tool/run_project.ps1'),'flutter','test','--no-pub','test/note_sync_account_test.dart','-r','expanded'],
    {windowsHide:true,stdio:'inherit',env:{...process.env,NOTE_LOGIN_FIXTURE:JSON.stringify(config)}});
  const code=await new Promise<number|null>((done,reject)=>{child.once('error',reject);child.once('close',done);});
  console.log({requests,enrollments,declarations,cancellations,installations:installations.size});
  assert.equal(code,0);
  assert.equal(requests,3);assert.equal(enrollments,1);assert.equal(installations.size,1);
  assert.ok(cancellations>=1);assert.ok(declarations>=2);
} finally {
  server.close();
  await app.close();
  await rm(dir,{recursive:true});
}
