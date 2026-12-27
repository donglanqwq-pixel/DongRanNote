/** Isolated Android/Windows coordination. Run through run_project.ps1.
 * Never installs trust, changes network configuration, or accesses production identities.
 */
import assert from 'node:assert/strict';
import { generateKeyPairSync, randomBytes, randomUUID, sign, type KeyObject } from 'node:crypto';
import { mkdir, mkdtemp, readFile, writeFile, rename, rm } from 'node:fs/promises';
import { createWriteStream } from 'node:fs';
import { createServer } from 'node:https';
import { networkInterfaces } from 'node:os';
import { isIPv4 } from 'node:net';
import { spawn } from 'node:child_process';
import { basename, join, resolve, sep } from 'node:path';
import { pathToFileURL } from 'node:url';
import { approveFixtureApplications } from './note_fixture_approval.mts';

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
const delay = (ms: number) => new Promise<void>(done => setTimeout(done, ms));
async function withTimeout<T>(promise: Promise<T>, ms: number, message: string): Promise<T> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  try {
    return await Promise.race([promise, new Promise<never>((_, reject) => {
      timer = setTimeout(() => reject(new Error(message)), ms);
    })]);
  } finally {clearTimeout(timer);}
}

// Usage: node <GS server/node_modules/tsx/dist/cli.mjs> tool/note_sync_mixed_fixture.mts <GS_ROOT> <DART_EXE>
// Stage 1 publishes fixture-ready.json. The caller builds/configures its owned
// emulator, then writes start-windows.json. stop.json drains this process's host.
const [gsRoot, dart] = process.argv.slice(2);
assert.ok(gsRoot && dart, 'Pass <GS_ROOT> <DART_EXE>');
const bindIp = process.env.NOTE_SYNC_FIXTURE_IP;
assert.ok(bindIp && isIPv4(bindIp), 'NOTE_SYNC_FIXTURE_IP must be an assigned host IPv4 (127.0.0.1 for test NAT)');
assert.ok(Object.values(networkInterfaces()).flat().some(row => row?.address === bindIp), 'IP is not assigned to this host');
const androidPublishedIp = process.env.NOTE_SYNC_FIXTURE_ANDROID_PUBLISHED_IP;
assert.ok(androidPublishedIp && isIPv4(androidPublishedIp) && !androidPublishedIp.startsWith('127.'),
  'NOTE_SYNC_FIXTURE_ANDROID_PUBLISHED_IP must be an existing non-loopback host address for the opaque test NAT forwarder');
assert.ok(Object.values(networkInterfaces()).flat().some(row => row?.address === androidPublishedIp), 'Android test NAT IP is not assigned to this host');
const parent = resolve('build/verification/note-sync-android-mixed');
const reportParent = resolve('build/verification/note-sync-android-mixed/reports');
await mkdir(parent, {recursive:true});
await mkdir(reportParent, {recursive:true});
const previous = await jsonIfPresent(join(parent,'active-fixture.json'));
if (previous) {
  assert.ok(typeof previous.dir === 'string' && resolve(previous.dir).startsWith(parent+sep),
    'Existing active pointer is outside this fixture root');
  const result = await jsonIfPresent(join(previous.dir,'coordinator-result.json'));
  assert.ok(result?.coordinatorStoppedCleanly && !result?.cleanupError,
    'Existing fixture has not drained cleanly; do not replace its active pointer');
}
const runId = randomUUID();
const dir = join(parent, 'case-' + runId);
await mkdir(dir);
const reportRun = join(reportParent, basename(dir));
await mkdir(reportRun);
const windowsRoot = join(dir, 'windows');
const controlRoot = join(windowsRoot, 'control');
for (const path of [controlRoot, join(windowsRoot,'data'), join(dir,'android-res/raw'), join(dir,'android-res/xml'), join(dir,'control-host/Android')]) {
  await mkdir(path, {recursive:true});
}
export async function atomicJson(path: string, value: unknown) {
  const temporary = path + '.' + randomUUID() + '.tmp';
  await writeFile(temporary, JSON.stringify(value, null, 2), 'utf8');
  await rename(temporary, path);
}
async function jsonIfPresent(path: string): Promise<any | undefined> {
  try {return JSON.parse(await readFile(path,'utf8'));}
  catch (error: any) {if (error.code === 'ENOENT') return undefined; throw error;}
}
let app: any;
let server: ReturnType<typeof createServer> | undefined;
let child: ReturnType<typeof spawn> | undefined;
let closed: Promise<number | null> | undefined;
let exited = false;
let spawnError: Error | undefined;
const report: Record<string, any> = {runId, runDirectory:dir, fixtureOnly:true, mixedAcceptanceRun:false};
async function untilFile(path: string, milliseconds: number, requireHost = false) {
  const deadline = Date.now() + milliseconds;
  while (Date.now() < deadline) {
    const value = await jsonIfPresent(path);
    if (value !== undefined) return value;
    if (requireHost && (exited || spawnError)) throw spawnError ?? new Error('Windows host exited; see windows/process.log');
    if (await jsonIfPresent(join(dir,'stop.json'))) throw new Error('Fixture stopped before ' + path);
    await delay(100);
  }
  throw new Error('Timed out waiting for '+path);
}
try {
  const {buildApp} = await import(pathToFileURL(join(gsRoot,'server/src/server.ts')).href);
  app = await buildApp({dataDir:join(dir,'center'),publicBaseUrl:'https://fixture.invalid/gs',diskReserve:0,log:false});
  await approveFixtureApplications(app,gsRoot,['com.donglan.dongrannote']);
  await app.ready();
  const ca=keys(), pair=keys();
  const caPem=certificate(ca,'note-mixed-test-ca','note-mixed-test-ca',ca.privateKey,true);
  server=createServer({cert:certificate(pair,'localhost','note-mixed-test-ca',ca.privateKey,false,true),
    key:pair.privateKey.export({type:'pkcs8',format:'pem'})},async(req,res)=>{
    try {
      const chunks:Buffer[]=[];
      for await(const chunk of req) chunks.push(Buffer.from(chunk));
      const reply=await app.inject({method:req.method,url:req.url!,headers:req.headers,
        ...(chunks.length?{payload:Buffer.concat(chunks)}:{})});
      report.centerRequestCount=(report.centerRequestCount??0)+1;
      if (req.url === '/gs/api/sdk/v1/directory/publish' && reply.statusCode === 200) {
        const published=JSON.parse(Buffer.concat(chunks).toString('utf8'));
        if (published.service === 'syncBatch' && published.addresses?.length) {
          const sequence=report.publicationCount=(report.publicationCount??0)+1;
          await atomicJson(join(dir,`publication-${sequence}.json`),{
            service:published.service,audience:published.audience,
            ports:published.addresses.map((a:any)=>a.port),accepted:true,
          });
        }
      }
      res.writeHead(reply.statusCode,{'Content-Type':'application/json'});res.end(reply.body);
    } catch {res.writeHead(500);res.end('{}');}
  });
  await new Promise<void>((done,reject)=>{server!.once('error',reject);server!.listen(0,'127.0.0.1',done);});
  const address=server.address();assert.ok(address&&typeof address!=='string');
  const origin='https://127.0.0.1:'+address.port;
  const androidOrigin=origin;
  const caPath=join(dir,'android-res/raw/note_sync_test_ca.pem');
  const networkSecurityConfig=join(dir,'android-res/xml/note_sdk_acceptance_network.xml');
  await writeFile(caPath,caPem,'utf8');
  await writeFile(networkSecurityConfig,`<?xml version="1.0" encoding="utf-8"?>
<network-security-config>
  <domain-config cleartextTrafficPermitted="false">
    <domain includeSubdomains="false">127.0.0.1</domain>
    <trust-anchors><certificates src="@raw/note_sync_test_ca" /></trust-anchors>
  </domain-config>
</network-security-config>\n`,'utf8');
  const common={runId,prefix:'/gs',independentLogin:true,loginTestOrigin:origin};
  const windowsConfig=join(windowsRoot,'config.json');
  // Account HTTPS uses an owned ADB reverse on the same loopback origin. Android
  // publishes an existing host address forwarded opaquely to the ADB sockets.
  // Loopback advertisements are intentionally rejected by the real directory.
  await atomicJson(windowsConfig,{...common,origin,bindIp,caPem,
    testPublishedIp:'10.0.2.2',controlPort:61003,attachmentPort:61004,
    dataRoot:join(windowsRoot,'data'),controlRoot,sdk:resolve('third_party/globalsend_sdk/windows/globalsend_sdk.dll')});
  const androidConfig=join(dir,'android-config.json');
  await atomicJson(androidConfig,{...common,origin:androidOrigin,bindIp:'127.0.0.1',
    testPublishedIp:androidPublishedIp,controlPort:61001,attachmentPort:61002});
  const ready={...common,dir,origin,androidOrigin,centerPort:address.port,windowsConfig,androidConfig,caPath,networkSecurityConfig,
    windowsControlRoot:controlRoot,androidHostControlRoot:join(dir,'control-host/Android'),
    startWindows:join(dir,'start-windows.json'),stop:join(dir,'stop.json'),
    windowsBindIp:bindIp,androidReadyMirror:join(dir,'android-ready-host.json'),
    testNat:{windows:{bindIp,publishedIp:'10.0.2.2',controlPort:61003,attachmentPort:61004},
      android:{bindIp:'127.0.0.1',publishedIp:androidPublishedIp,controlPort:61001,attachmentPort:61002,requiresAdbForward:true}},
    commandProtocol:'request-N.json {id:N,op,...} -> response-N.json {id:N,ok,value/error}; sequential per boot; shutdown drains original owner',
    sdkAbi:'1.134',androidPackage:'com.donglan.dongrannote.sdkacceptance',
    androidActivity:'com.donglan.dongrannote.SdkAcceptanceActivity',
    operations:['catalog','selectTarget','allowMobile','listenerReady','approveTarget','seed','synchronize','inspect','rename','status','openNote','readPage','closeNote','shutdown'],
    androidBridge:'Caller mirrors Android files unchanged; this tool never calls ADB or starts an AVD.'};
  await atomicJson(join(dir,'fixture-ready.json'),ready);
  await atomicJson(join(parent,'active-fixture.json'),ready);
  console.log(JSON.stringify(ready));
  await untilFile(join(dir,'start-windows.json'),30*60*1000);
  const log=createWriteStream(join(windowsRoot,'process.log'));
  // Explicit BelowNormal on the owned parent; inherited by flutter_tester.
  const script="$ErrorActionPreference='Stop'; $p=Get-Process -Id $PID; if ($p.PriorityClass -notin @('Idle','BelowNormal')) {$p.PriorityClass='BelowNormal'}; & $env:NOTE_SYNC_PROJECT_RUNNER flutter --no-version-check test --no-pub test/note_sync_mixed_windows_host_test.dart --reporter expanded; exit $LASTEXITCODE";
  child=spawn('pwsh',['-NoProfile','-Command',script],{windowsHide:true,stdio:['ignore','pipe','pipe'],
    env:{...process.env,NOTE_SYNC_MIXED_CONFIG:windowsConfig,NOTE_SYNC_PROJECT_RUNNER:resolve('tool/run_project.ps1')}});
  child.stdout!.pipe(log,{end:false});child.stderr!.pipe(log,{end:false});
  child.once('error',error=>{spawnError=error;});
  closed=new Promise(done=>child!.once('close',code=>{exited=true;log.end();done(code);}));
  const windowsReady=await untilFile(join(controlRoot,'ready.json'),180000,true);
  await atomicJson(join(dir,'windows-ready-host.json'),windowsReady);
  report.windowsEndpointReady=true;
  // The resource owner coordinates requests and physical acceptance evidence.
  while (!await jsonIfPresent(join(dir,'stop.json'))) {
    if (spawnError) throw spawnError;
    // Keep this isolated center alive if a consumer must rebuild its APK.
    // The resource owner explicitly stops the fixture after exporting evidence.
    if (exited) report.windowsHostExitCode=await closed;
    await delay(200);
  }
  if (!exited) {
    const {readdir}=await import('node:fs/promises');
    const ids=(await readdir(controlRoot)).map(s=>/^request-(\d+)\.json$/.exec(s)).filter(Boolean).map(m=>Number(m![1]));
    const id=Math.max(0,...ids)+1;
    await atomicJson(join(controlRoot,`request-${id}.json`),{id,op:'shutdown'});
    assert.equal(await withTimeout(closed!,60000,'Windows shutdown timed out'),0);
  }
  report.coordinatorStoppedCleanly=true;
} catch(error) {
  report.error=error instanceof Error?error.stack:String(error);process.exitCode=1;
} finally {
  if(child&&!exited) {
    // Do not kill the PowerShell parent and strand its Dart owner. Leave the
    // control path usable for the resource owner to drain the actual endpoint.
    report.cleanupError='Windows host still active; send shutdown through '+controlRoot+' before removing its isolated identity/state';
    process.exitCode=1;
  }
  if(server?.listening) await new Promise<void>(done=>server!.close(()=>done()));
  if(app) await app.close();
  // Windows KSP test identity is removed only after its Dart owner has drained.
  const profile=await jsonIfPresent(join(windowsRoot,'data/sync-sdk-v1/com.donglan.dongrannote/profile.json'));
  if(profile&&!report.cleanupError) {
    const helper=join(dir,'cleanup.dart');
    await writeFile(helper,`import 'package:globalsend_native/globalsend_native.dart';
void main(List<String> a) { final c=GlobalSendNative.open(a[0]);
try { final k=c.openKeyStoreIdentity(applicationId:a[1],installationId:a[2]);
try { k.delete(); } finally { k.close(); } }
on GlobalSendNativeException catch(e) { if(e.callStatus!=NativeCallStatus.noContent) rethrow; } }`,'utf8');
    const cleanup=spawn(dart,['--packages='+resolve('.dart_tool/package_config.json'),helper,
      resolve('third_party/globalsend_sdk/windows/globalsend_sdk.dll'),profile.applicationId,profile.installationId],{windowsHide:true,stdio:'ignore'});
    const done=new Promise<number|null>((resolve,reject)=>{cleanup.once('error',reject);cleanup.once('close',resolve);});
    try {assert.equal(await withTimeout(done,30000,'Test KSP cleanup timeout'),0);report.windowsTestIdentityRemoved=true;}
    catch(e) {cleanup.kill();report.cleanupError=String(e);process.exitCode=1;}
  }
  assert.ok(resolve(dir).startsWith(parent+sep));
  if(!report.cleanupError) {
    await rm(join(dir,'center'),{recursive:true}).catch((e:any)=>{if(e.code!=='ENOENT') {report.centerCleanupError=String(e);process.exitCode=1;}});
  }
  await atomicJson(join(dir,'coordinator-result.json'),report);
  await atomicJson(join(reportRun,'coordinator-result.json'),report);
}
