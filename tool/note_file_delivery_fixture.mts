/** Local-only integration fixture. Certificate helpers reused from GlobalSend's
 * sdk_center_client.test.ts. Test identities are explicitly user-authorized.
 * Requires its existing server dependencies. Scratch data stays in build;
 * retained results are written to artifacts/reports.
 */
import { approveFixtureApplications } from './note_fixture_approval.mts';
import assert from 'node:assert/strict';
import { generateKeyPairSync, randomBytes, randomUUID, sign, type KeyObject } from 'node:crypto';
import { mkdir, mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { createServer } from 'node:https';
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { basename, join, resolve, sep } from 'node:path';
import { pathToFileURL } from 'node:url';
function der(tag: number, ...parts: Buffer[]) {
  const value = Buffer.concat(parts), size = value.length;
  assert.ok(size < 65536);
  const length = size < 128 ? Buffer.from([size]) : size < 256 ? Buffer.from([0x81, size]) : Buffer.from([0x82, size >> 8, size & 255]);
  return Buffer.concat([Buffer.from([tag]), length, value]);
}
const keys = () => generateKeyPairSync('rsa', { modulusLength: 2048 });
const name = (value: string) => der(0x30, der(0x31, der(0x30, Buffer.from('0603550403', 'hex'), der(0x0c, Buffer.from(value)))));
function certificate(pair: ReturnType<typeof keys>, subject: string, issuer: string,
  signingKey: KeyObject, authority = false, server = false) {
  const algorithm = Buffer.from('300d06092a864886f70d01010b0500', 'hex');
  const time = (value: number) => der(0x17, Buffer.from(new Date(value).toISOString().replace(/[-:T]/g, '').slice(2, 14) + 'Z'));
  const extensions: Buffer[] = [];
  const extension = (oid: string, critical: boolean, value: Buffer) => der(0x30,
    Buffer.from(oid, 'hex'), ...(critical ? [der(1, Buffer.from([0xff]))] : []), der(4, value));
  if (authority) {
    extensions.push(extension('0603551d13', true, der(0x30, der(1, Buffer.from([0xff])))));
    extensions.push(extension('0603551d0f', true, der(3, Buffer.from([1, 6]))));
  }
  if (server) {
    extensions.push(extension('0603551d11', false, der(0x30, der(0x82, Buffer.from('localhost')), der(0x87, Buffer.from([127, 0, 0, 1])))));
    extensions.push(extension('0603551d25', false, der(0x30, Buffer.from('06082b06010505070301', 'hex'))));
  }
  const serial = randomBytes(8); serial[0] &= 0x7f; serial[0] |= 1;
  const tbs = der(0x30, der(0xa0, der(2, Buffer.from([2]))), der(2, serial), algorithm, name(issuer),
    der(0x30, time(Date.now() - 86400000), time(Date.now() + 90 * 86400000)), name(subject),
    pair.publicKey.export({ type: 'spki', format: 'der' }),
    ...(extensions.length ? [der(0xa3, der(0x30, ...extensions))] : []));
  const encoded = der(0x30, tbs, algorithm, der(3, Buffer.from([0]), sign('RSA-SHA256', tbs, signingKey)));
  return '-----BEGIN CERTIFICATE-----\n' + encoded.toString('base64').match(/.{1,64}/g)!.join('\n') + '\n-----END CERTIFICATE-----\n';
}


const [gsRoot, dart] = process.argv.slice(2);
assert.ok(gsRoot && dart, 'Pass <GlobalSend root> <Dart executable>');
const parent = resolve('build/verification/note-file-delivery-native');
const reportParent = resolve('artifacts/reports/verification/note-file-delivery-native');
await mkdir(parent, {recursive:true});
await mkdir(reportParent, {recursive:true});
const root = await mkdtemp(join(parent, 'case-'));
const reportRun = join(reportParent, basename(root));
await mkdir(reportRun);
const runId = randomUUID();
const dll = resolve('third_party/globalsend_sdk/windows/globalsend_sdk.dll');
const bindIp = process.env.NOTE_SYNC_FIXTURE_IP;
assert.ok(bindIp, 'Set NOTE_SYNC_FIXTURE_IP to an existing host-only IPv4; no network changes are made');
const receiverInstall = randomUUID();
const appId = 'test.dongrannote.independentreceiver';
const {buildApp} = await import(pathToFileURL(join(gsRoot,'server/src/server.ts')).href);
const app = await buildApp({dataDir:join(root,'center'),publicBaseUrl:'https://fixture.invalid/gs',diskReserve:0,log:false});
const ca = keys(), serverKeys = keys();
const caPem = certificate(ca,'ordinary-files-test-ca','ordinary-files-test-ca',ca.privateKey,true);
const cert = certificate(serverKeys,'localhost','ordinary-files-test-ca',ca.privateKey,false,true);
let requests = 0;
const server = createServer({cert,key:serverKeys.privateKey.export({type:'pkcs8',format:'pem'})},async(req,res)=>{
 try {
  requests++;
  const chunks:Buffer[]=[]; for await(const chunk of req) chunks.push(Buffer.from(chunk));
  const result=await app.inject({method:req.method as 'GET'|'POST',url:req.url!,headers:req.headers,
   ...(chunks.length?{payload:Buffer.concat(chunks)}:{})});
  res.writeHead(result.statusCode,{'Content-Type':'application/json'}); res.end(result.body);
 }catch(error){res.writeHead(500);res.end('{}');}
});
let failure:unknown;
let identitiesRemoved = false;
try {
 await approveFixtureApplications(app, gsRoot, ['com.donglan.dongrannote', appId]);
  await app.ready(); await new Promise<void>(done=>server.listen(0,'127.0.0.1',done));
 const address=server.address();assert.ok(address && typeof address!=='string');
 const trust=(await app.inject({method:'POST',url:'/gs/api/sdk/v1/info',payload:{}})).json();
 const origin='https://127.0.0.1:'+address.port;
 const receiverRoot=join(root,'recipient');await mkdir(receiverRoot);
 const receiverConfig=join(root,'receiver-config.json');
 await writeFile(receiverConfig,JSON.stringify({root:receiverRoot,dll,bindIp,origin,caPem,instanceId:trust.instanceId,
  issuerPem:trust.issuerPublicKeyPem,applicationId:appId,installationId:receiverInstall}),'utf8');
 const config=join(root,'config.json');
 await writeFile(config,JSON.stringify({root,runId,dll,dart,bindIp,origin,caPem,receiverConfig}),'utf8');
 const child=spawn('pwsh',['-NoProfile','-File','tool/run_project.ps1','flutter','test','--no-pub','--concurrency=1',
  '--reporter=expanded','test/note_file_delivery_native_test.dart'],{windowsHide:true,env:{...process.env,NOTE_FILE_DELIVERY_CONFIG:config},stdio:['ignore','pipe','pipe']});
 let log='';child.stdout.on('data',data=>{log+=data;process.stdout.write(data)});child.stderr.on('data',data=>{log+=data;process.stderr.write(data)});
 const code=await new Promise<number|null>((done,reject)=>{child.once('close',done);child.once('error',reject)});
 await writeFile(join(root,'flutter-test.log'),log,'utf8');
 assert.equal(code,0,'Ordinary file test failed: '+root);
 const result=JSON.parse(await readFile(join(root,'result.json'),'utf8'));
 assert.equal(result.passed,true);result.centerRequests=requests;result.fixtureDirectory=root;
 await writeFile(join(reportRun,'result.json'),JSON.stringify(result,null,2),'utf8');
 await writeFile(join(reportRun,'flutter-test.log'),log,'utf8');
 await writeFile(join(reportParent,'last-result.json'),JSON.stringify(result,null,2),'utf8');
 console.log(JSON.stringify(result));
}catch(error){failure=error;}
finally {
 await new Promise<void>(done=>server.close(()=>done()));await app.close();
 // Both installations are unique to this run. Cleanup is SDK-managed and never
 // enumerates application identities, trust stores, or any user data.
 const cleanups=[{applicationId:appId,installationId:receiverInstall}];
 try{cleanups.push(JSON.parse(await readFile(join(root,'note-test-identity.json'),'utf8')))}catch(error:any){if(error.code!=='ENOENT')throw error;}
 for(const identity of cleanups){
  const config=join(root,'cleanup-'+identity.installationId+'.json');
  await writeFile(config,JSON.stringify({dll,cleanup:true,...identity}),'utf8');
  const child=spawn(dart,['--packages='+resolve('.dart_tool/package_config.json'),resolve('tool/note_file_delivery_host.dart'),config],{stdio:'pipe',windowsHide:true});
  let diagnostic='';child.stderr.on('data',data=>diagnostic+=data);
  const code=await new Promise<number|null>(done=>child.once('close',done));
  assert.equal(code,0,'Cleanup failed: '+diagnostic);
 }
 identitiesRemoved=true;
 // No exported leaf keys are written; remove only this fixture center issuer.
 const center=resolve(root,'center');assert.ok(center.startsWith(root+sep));
 await rm(center,{recursive:true});
 await writeFile(join(root,'cleanup.json'),JSON.stringify({testIdentitiesRemoved:identitiesRemoved,isolatedCenterIssuerRemoved:true}),'utf8');
}
if(failure)throw failure;

