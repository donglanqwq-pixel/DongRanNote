/** Local-only integration fixture. Certificate helpers reused from GlobalSend's
 * sdk_center_client.test.ts. Test identities are explicitly user-authorized.
 * Requires its existing server dependencies. Scratch data stays in build;
 * retained results are written to artifacts/reports.
 */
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
assert.ok(gsRoot && dart, 'Pass the GlobalSend source root and Dart executable');
const parent = resolve('build/verification/native-sync-transport');
const reportParent = resolve('artifacts/reports/verification/native-sync-transport');
await mkdir(parent, {recursive: true});
const dir = await mkdtemp(join(parent, 'case-'));
await mkdir(reportParent, {recursive:true});
const reportRun = join(reportParent, basename(dir));
await mkdir(reportRun);
const sdk = resolve('third_party/globalsend_sdk/windows/globalsend_sdk.dll');
const applicationId = 'com.donglan.dongrannote.transport_fixture';
const installations = [randomUUID(), randomUUID()];
const payload = await readFile('artifacts/reports/verification/native-sync-sdk/note-fixture.dlbackup');
const payload64 = payload.toString('base64');
const driverSource = await readFile(join(gsRoot, 'packages/globalsend_core/bindings/dart/test/batch_network_driver.dart'), 'utf8');
const oldPayload = 'Uint8List.fromList([0x4e, 0, 0x6f, 0xff, 0x74, 0x65])';
assert.equal(driverSource.split(oldPayload).length, 2, 'Upstream fixture payload seam changed');
await writeFile(join(dir, 'driver.dart'), driverSource
  .replace(oldPayload, "base64Decode(field('payloadBase64'))")
  .replaceAll("'replicaId': replicaId,", "'replicaId': replicaId, 'membershipIssuedAt': jsonDecode(copy(NativeCenterField.membershipPayload))['issuedAt'],")
  .replace("'generation': grant.version.generation,", "'listedIssuedAt': jsonDecode(jsonDecode(utf8.decode(page.copyJson()))['devices'][0]['installations'][0]['credential']['payload'])['issuedAt'], 'generation': grant.version.generation,"));
await writeFile(join(dir, 'main.dart'), `import 'dart:convert';
import 'dart:io';
import 'package:globalsend_native/globalsend_native.dart';
import 'driver.dart';
Future<void> main(List<String> args) async {
  if (args[1] == 'cleanup') {
    try {
      final core = GlobalSendNative.open(args[0]);
      final key = core.openKeyStoreIdentity(applicationId: args[2], installationId: args[3]);
      try { key.delete(); } finally { key.close(); }
    } on GlobalSendNativeException catch (error) {
      if (error.callStatus != NativeCallStatus.noContent) rethrow;
    }
    return;
  }
  final result = args[1] == 'receive'
      ? await runBatchListenerFixture(args) : await runListedBatchFixture(args);
  stdout.writeln(jsonEncode(result));
}
`);
const {buildApp} = await import(pathToFileURL(join(gsRoot, 'server/src/server.ts')).href);
const fixedClock = process.env.NOTE_SYNC_FIXTURE_FIXED_CLOCK === '1' ? Date.now() : undefined;
const app = await buildApp({dataDir: join(dir, 'center'), publicBaseUrl: 'https://fixture.invalid/gs', diskReserve: 0, log: false,
  ...(fixedClock ? {sdkIdentityNow:()=>fixedClock} : {})});
const ca = keys(), serverKeys = keys();
const caPem = certificate(ca, 'note-fixture-ca', 'note-fixture-ca', ca.privateKey, true);
const serverPem = certificate(serverKeys, 'localhost', 'note-fixture-ca', ca.privateKey, false, true);
let requests = 0;
const server = createServer({cert: serverPem, key: serverKeys.privateKey.export({type:'pkcs8', format:'pem'})}, async (req, res) => {
  try {
    requests++;
    const chunks: Buffer[] = [];
    for await (const chunk of req) chunks.push(Buffer.from(chunk));
    const response = await app.inject({method: req.method as 'GET'|'POST', url:req.url!, headers:req.headers,
      ...(chunks.length ? {payload:Buffer.concat(chunks)} : {})});
    res.writeHead(response.statusCode, {'Content-Type':'application/json'}); res.end(response.body);
  } catch { res.writeHead(500); res.end('{}'); }
});
const hosts: ReturnType<typeof host>[] = [];
function host(mode: string, config: string) {
  const child = spawn(dart, ['--packages='+resolve('.dart_tool/package_config.json'), join(dir,'main.dart'), sdk, mode, config], {stdio:'pipe', windowsHide:true});
  let diagnostic = '';
  child.stderr.on('data', data => diagnostic = (diagnostic + data).slice(-2000));
  const closed = new Promise<number|null>(done => child.once('close', done));
  const lines = createInterface({input:child.stdout})[Symbol.asyncIterator]();
  return {
    async ask(command?: string|object): Promise<any> {
      if (command) child.stdin.write((typeof command === 'string' ? command : JSON.stringify(command))+'\n');
      let timer: ReturnType<typeof setTimeout>;
      try {
        const row = await Promise.race([lines.next(), new Promise<never>((_, reject) => timer=setTimeout(()=>reject(new Error('Fixture timed out: '+mode)),15000))]);
        assert.ok(!row.done, 'Fixture exited: '+diagnostic);
        return JSON.parse(row.value);
      } finally { clearTimeout(timer!); }
    },
    async finish(command: string) {
      assert.deepEqual(await this.ask(command), {ok:true}); child.stdin.end();
      assert.equal(await closed, 0, diagnostic);
    },
    async stop() {
      if (child.exitCode === null && child.signalCode === null) child.kill();
      await closed;
    },
  };
}
const report: Record<string,unknown> = {passed:false, payloadBytes:payload.length, fixtureOnly:true, fixedCenterClock:fixedClock!==undefined};
try {
  await app.ready();
  await new Promise<void>(done=>server.listen(0,'127.0.0.1',done));
  const address=server.address(); assert.ok(address && typeof address !== 'string');
  const trust=(await app.inject({method:'POST',url:'/gs/api/sdk/v1/info',payload:{}})).json();
  const common={origin:'https://127.0.0.1:'+address.port,prefix:'/gs',caPem,instanceId:trust.instanceId,
    issuerPem:trust.issuerPublicKeyPem,applicationId};
  const bindIp=process.env.NOTE_SYNC_FIXTURE_IP;
  assert.ok(bindIp, 'Set an existing host-only IPv4; fixture changes no network configuration');
  const inbox=join(dir,'inbox'),outbox=join(dir,'outbox');
  await Promise.all([mkdir(inbox),mkdir(outbox)]);
  const receiverConfig=join(dir,'receiver.json'),senderConfig=join(dir,'sender.json');
  await writeFile(receiverConfig,JSON.stringify({...common,installationId:installations[0],inbox,bindIp}));
  const receiver=host('receive',receiverConfig);hosts.push(receiver);
  const ready=await receiver.ask();assert.equal(ready.ok,true);assert.equal(ready.idleTimedOut,true);
  const batchId=randomUUID();
  await writeFile(senderConfig,JSON.stringify({...common,installationId:installations[1],targetDevice:ready.deviceId,
    targetApp:applicationId,targetInstall:installations[0],outbox,requestId:batchId,payloadBase64:payload64,
    fixtureEndpoint:{ip:bindIp,port:ready.port}}));
  const sender=host('send',senderConfig);hosts.push(sender);
  const source=await sender.ask();assert.equal(source.ok,true);assert.equal(source.groupId,ready.groupId);
  assert.deepEqual(await receiver.ask({op:'publish',deviceId:source.deviceId,installationId:installations[1]}),{ok:true});
  assert.deepEqual(await sender.ask('publish'),{ok:true});assert.equal((await sender.ask('list')).ok,true);
  async function exchange(op:string,reply:number,stage:number,pending:boolean,commits:number) {
    const before=requests;
    const [received,sent]=await Promise.all([receiver.ask({op:'serve'}),sender.ask(op)]);
    assert.deepEqual(received,{served:true,pending,commits,note:commits?payload64:null},'Peer result: '+JSON.stringify(sent));
    assert.deepEqual(sent,{ok:true,status:0,reply,stage,receiptHex:stage===3?'9100ff':''});
    assert.equal(requests,before,'Selected peer exchange must not call the center');
  }
  await exchange('receive',3,1,false,0);
  assert.deepEqual(await receiver.ask({op:'check-absent',sourceReplicaId:source.replicaId,batchId}),{absent:true});
  const approval=await receiver.ask({op:'approve'});
  assert.equal(approval.generation,1);assert.equal(approval.revision,1);
  report.senderCredentialIssuedAt=source.membershipIssuedAt;
  report.approvedDirectoryCredentialIssuedAt=approval.listedIssuedAt;
  report.credentialIssuedDifferenceMs=approval.listedIssuedAt-source.membershipIssuedAt;
  const selected=requests;
  await exchange('receive',1,2,true,0);await exchange('apply',8,2,true,0);
  assert.deepEqual(await receiver.ask({op:'commit'}),{commits:1,receipt:'kQD/'});
  assert.deepEqual(await receiver.ask({op:'reopen'}),{ok:true});
  await exchange('apply',2,3,false,1);await exchange('receive',1,3,true,1);
  assert.deepEqual(await receiver.ask({op:'commit'}),{commits:1,receipt:'kQD/'});
  await exchange('apply',2,3,false,1);assert.equal(requests,selected);
  const row=JSON.parse(await readFile(join(inbox,'note-repository.json'),'utf8'));
  assert.equal(row.note,payload64);assert.equal(row.commits,1);
  await Promise.all([receiver.finish('exit'),sender.finish('close')]);
  Object.assign(report,{passed:true,idleTimeoutRecovered:true,unauthorizedNotStored:true,noteArchiveBytesPreserved:true,
    syntheticBusinessCommits:1,receiptAfterReopen:true,centerRequestsAfterSelection:0});
} finally {
  await Promise.all(hosts.map(h=>h.stop()));
  await new Promise<void>(done=>server.close(()=>done()));await app.close();
  // Delete only the two test identities allocated by this run, including after
  // a child failure. Never enumerate or touch real application identities.
  for (const installation of installations) {
    const child=spawn(dart,['--packages='+resolve('.dart_tool/package_config.json'),join(dir,'main.dart'),sdk,'cleanup',applicationId,installation],{stdio:'pipe',windowsHide:true});
    let diagnostic='';child.stderr.on('data',data=>diagnostic+=data);
    const code=await new Promise<number|null>(done=>child.once('close',done));
    assert.equal(code,0,'Test identity cleanup failed; retained run directory: '+dir+' '+diagnostic);
  }
  report.testIdentitiesRemoved=true;
  // The center's generated issuer private key is confined to this run root.
  assert.ok(resolve(dir).startsWith(parent+sep));
  await rm(dir,{recursive:true});
  await writeFile(join(reportRun,'result.json'),JSON.stringify(report,null,2));
  await writeFile(join(reportParent,fixedClock===undefined?'real-clock-result.json':'fixed-clock-result.json'),JSON.stringify(report,null,2));
}
console.log(JSON.stringify(report));

