/** Isolated real Windows Note application acceptance. Run through run_project.ps1.
 * Never installs trust, changes network configuration, or accesses production identities.
 */
import { approveFixtureApplications } from './note_fixture_approval.mts';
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
const [gsRoot, dart, noteExe] = process.argv.slice(2);
assert.ok(gsRoot && dart && noteExe, 'Pass <GS_ROOT> <DART_EXE> <WINDOWS_NOTE_FIXTURE_EXE>');
const bindIp = process.env.NOTE_SYNC_FIXTURE_IP;
assert.ok(bindIp && isIPv4(bindIp), 'NOTE_SYNC_FIXTURE_IP must be an existing numeric IPv4');
assert.ok(Object.values(networkInterfaces()).flat().some(row => row?.address === bindIp), 'Fixture IP is not assigned to this host');
const parent = resolve('build/verification/note-sync-windows');
const reportParent = resolve('artifacts/reports/verification/note-sync-windows');
await mkdir(parent, {recursive: true});
const dir = await mkdtemp(join(parent, 'case-'));
await mkdir(reportParent, {recursive:true});
const reportRun = join(reportParent, basename(dir));
await mkdir(reportRun);
const runId = randomUUID();
const applicationId = 'com.donglan.dongrannote.sync_fixture';
const installations = [randomUUID(), randomUUID()];
const sdk = resolve('third_party/globalsend_sdk/windows/globalsend_sdk.dll');
const report: Record<string, any> = {passed: false, fixtureOnly: true, runId, runDirectory: dir, realCenterClock: true};
const hosts: Host[] = [];
let requests = 0;
let app: any;
let server: ReturnType<typeof createServer> | undefined;
let failure: unknown;

async function atomicJson(path: string, value: unknown) {
  const temporary = path + '.' + randomUUID() + '.tmp';
  await writeFile(temporary, JSON.stringify(value), 'utf8');
  await rename(temporary, path);
}
async function jsonIfPresent(path: string): Promise<any | undefined> {
  try { return JSON.parse(await readFile(path, 'utf8')); }
  catch (error: any) { if (error.code === 'ENOENT') return undefined; throw error; }
}
async function until<T>(label: string, action: () => Promise<T>, accepts: (value: T) => boolean, timeout = 90000): Promise<T> {
  const deadline = Date.now() + timeout;
  let last: T | undefined;
  do {
    last = await withTimeout(action(), Math.max(1, deadline - Date.now()), label + ' exceeded total deadline');
    if (accepts(last)) return last;
    await delay(150);
  } while (Date.now() < deadline);
  throw new Error(label + ' timed out; last=' + JSON.stringify(last));
}
type Host = Awaited<ReturnType<typeof launch>>;
async function launch(label: string, common: object, index: number, createIdentity: boolean, startDispatch: boolean) {
  const root = join(dir, index === 0 ? 'a' : 'b');
  const controlRoot = join(root, 'control-' + randomUUID());
  const dataRoot = join(root, 'data'), sdkRoot = join(root, 'sdk');
  await Promise.all([controlRoot, dataRoot, sdkRoot].map(path => mkdir(path, {recursive: true})));
  const configPath = join(controlRoot, 'config.json');
  await atomicJson(configPath, {...common, applicationId, installationId: installations[index], bindIp,
    dataRoot, sdkRoot, controlRoot, createIdentity, startDispatch});
  const log = createWriteStream(join(controlRoot, 'process.log'));
  const child = spawn(resolve(noteExe), [configPath], {windowsHide: true, stdio: ['ignore', 'pipe', 'pipe']});
  child.stdout.pipe(log, {end: false}); child.stderr.pipe(log, {end: false});
  let exited = false, launchError: Error | undefined;
  child.once('error', error => {launchError = error;});
  const closed = new Promise<number | null>(done => child.once('close', code => {exited = true; log.end(); done(code);}));
  let nextId = 1;
  function alive() {
    if (launchError) throw launchError;
    assert.ok(!exited, label + ' exited before response; see ' + controlRoot);
  }
  const host = {
    label, child, controlRoot, ready: undefined as any,
    async ask(op: string, fields: Record<string, unknown> = {}): Promise<any> {
      alive();
      const id = nextId++;
      await atomicJson(join(controlRoot, 'request-' + id + '.json'), {id, op, ...fields});
      const response = await until(label + '/' + op, async () => {
        const value = await jsonIfPresent(join(controlRoot, 'response-' + id + '.json'));
        if (value === undefined) alive();
        return value;
      }, value => value !== undefined, 30000);
      assert.equal(response.id, id);
      assert.equal(response.ok, true, label + '/' + op + ': ' + JSON.stringify(response));
      return response.value;
    },
    async finish() {
      await this.ask('stop');
      const code = await withTimeout(closed, 30000, label + ' stop did not exit');
      assert.equal(code, 0, label + ' exit status');
    },
    async killOwned() {
      if (!exited && child.pid) child.kill();
      await withTimeout(closed, 10000, label + ' owned process did not exit');
    },
  };
  hosts.push(host);
  host.ready = await until(label + '/ready', async () => {
    const ready = await jsonIfPresent(join(controlRoot, 'ready.json'));
    if (!ready) alive();
    return ready;
  }, ready => ready !== undefined, 30000);
  assert.equal(host.ready.pid, child.pid);
  assert.equal(host.ready.applicationId, applicationId);
  assert.equal(host.ready.installationId, installations[index]);
  for (const field of ['deviceId', 'replicaId', 'spaceId', 'port', 'abi']) assert.ok(host.ready[field], label + ' missing ready.' + field);
  return host;
}
function target(host: Host) {
  const {deviceId, applicationId, installationId, spaceId} = host.ready;
  return {deviceId, applicationId, installationId, spaceId};
}
function applied(value: any) { return value.stage === 3 || value.stage === 'applied'; }
function sent(value: any) { assert.equal(value.noChanges, false); assert.ok(value.batchId); return value.batchId as string; }
async function waitApplied(host: Host, batchId: string, peer: Host) {
  return until(host.label + '/applied/' + batchId, () => host.ask('status', {batchId, deviceId: peer.ready.deviceId}), applied);
}
const byId = (values: any[]) => [...values].sort((a, b) => String(a.id).localeCompare(String(b.id)));
const note = (snapshot: any, id: string) => snapshot.notes.find((item: any) => item.id === id);

try {
  const {buildApp} = await import(pathToFileURL(join(gsRoot, 'server/src/server.ts')).href);
  app = await buildApp({dataDir: join(dir, 'center'), publicBaseUrl: 'https://fixture.invalid/gs', diskReserve: 0, log: false});
  await approveFixtureApplications(app, gsRoot, ['com.donglan.dongrannote.sync_fixture']);
  await app.ready();
  const ca = keys(), serverKeys = keys();
  const caPem = certificate(ca, 'note-fixture-ca', 'note-fixture-ca', ca.privateKey, true);
  const serverPem = certificate(serverKeys, 'localhost', 'note-fixture-ca', ca.privateKey, false, true);
  server = createServer({cert: serverPem, key: serverKeys.privateKey.export({type: 'pkcs8', format: 'pem'})}, async (req, res) => {
    requests++;
    try {
      const chunks: Buffer[] = [];
      for await (const chunk of req) chunks.push(Buffer.from(chunk));
      const response = await app.inject({method: req.method, url: req.url!, headers: req.headers,
        ...(chunks.length ? {payload: Buffer.concat(chunks)} : {})});
      res.writeHead(response.statusCode, {'Content-Type': 'application/json'}); res.end(response.body);
    } catch { res.writeHead(500); res.end('{}'); }
  });
  await new Promise<void>((done, reject) => {server!.once('error', reject); server!.listen(0, '127.0.0.1', done);});
  const address = server.address(); assert.ok(address && typeof address !== 'string');
  const trust = (await app.inject({method: 'POST', url: '/gs/api/sdk/v1/info', payload: {}})).json();
  const common = {origin: 'https://127.0.0.1:' + address.port, prefix: '/gs', caPem,
    instanceId: trust.instanceId, issuerPem: trust.issuerPublicKeyPem};
  const a = await launch('A', common, 0, true, true);
  const b = await launch('B', common, 1, true, true);
  assert.notEqual(a.ready.pid, b.ready.pid);
  assert.notEqual(a.ready.deviceId, b.ready.deviceId);
  report.initialPids = [a.ready.pid, b.ready.pid];
  report.separateApplicationProcesses = true;
  await a.ask('configurePeer', {...target(b), publish: true, approve: false});
  await b.ask('configurePeer', {...target(a), publish: true, approve: false});
  const seed = await a.ask('seed');
  assert.equal(seed.noteId, 'sync-note'); assert.equal(seed.otherId, 'independent-note');
  await b.ask('deferNextApply');
  const initial = await a.ask('send'), initialBatch = sent(initial);
  await until('authorization refusal', () => a.ask('status', {batchId: initialBatch, deviceId: b.ready.deviceId}), value => value.waitingAuthorization > 0);
  assert.deepEqual((await b.ask('snapshot')).notes, []);
  report.authorizationRejectedBeforeApproval = true;
  await b.ask('configurePeer', {...target(a), publish: true, approve: true});
  await a.ask('configurePeer', {...target(b), publish: true, approve: true});
  await waitApplied(a, initialBatch, b);
  const source = await a.ask('snapshot'), received = await b.ask('snapshot');
  assert.equal(received.notes.length, 2);
  const noteFields = (snapshot: any) => byId(snapshot.notes).map(({id, title, folderId, deletedAt}: any) => ({id, title, folderId, deletedAt}));
  assert.deepEqual(noteFields(received), noteFields(source));
  assert.deepEqual(byId(received.notes), byId(source.notes), 'Complete Note models, including precise ink and page relationships');
  assert.deepEqual(byId(received.folders), byId(source.folders));
  assert.deepEqual(byId(received.assets), byId(source.assets));
  assert.ok(received.assets.some((asset: any) => asset.id === seed.assetId && asset.sha256 && asset.size > 0));
  assert.ok(initial.attachmentCount > 0);
  report.snapshotAttachments = {passed: true, assets: received.assets, send: initial};

  await a.ask('edit', {noteId: seed.noteId, title: '增量更新', text: '只改变这个文字对象'});
  const delta = await a.ask('send'); await waitApplied(a, sent(delta), b);
  assert.equal(note(await b.ask('snapshot'), seed.noteId).title, '增量更新');
  assert.equal(note(await b.ask('snapshot'), seed.noteId).pages[0].objects.find((o: any) => o.id === 'text').text, '只改变这个文字对象');
  assert.equal(delta.attachmentCount, 0); assert.equal(delta.inkUpsertCount, 0);
  assert.ok(delta.noteKinds.includes('delta'), 'Expected object delta: ' + JSON.stringify(delta));
  const proofBefore = (await b.ask('snapshot')).proofCount;
  assert.equal((await a.ask('send')).noChanges, true);
  assert.equal((await b.ask('snapshot')).proofCount, proofBefore);
  report.delta = {passed: true, send: delta, unchangedProofCount: proofBefore};

  await a.ask('removeObject', {noteId: seed.noteId, objectId: 'text'});
  const removed = await a.ask('send'); await waitApplied(a, sent(removed), b);
  const afterRemoval = note(await b.ask('snapshot'), seed.noteId);
  assert.equal(afterRemoval.pages[0].objects.some((o: any) => o.id === 'text'), false);
  assert.deepEqual(afterRemoval.pages[0].objects.find((o: any) => o.id === 'ink'),
    note(source, seed.noteId).pages[0].objects.find((o: any) => o.id === 'ink'));
  report.objectRemoval = {passed: true, originalInkPreserved: true};

  const disposable = await a.ask('createDisposable');
  await waitApplied(a, sent(await a.ask('send')), b);
  assert.ok(note(await b.ask('snapshot'), disposable.noteId));
  await a.ask('trash', {folderId: disposable.folderId});
  await waitApplied(a, sent(await a.ask('send')), b);
  const trashed = await b.ask('snapshot');
  assert.ok(note(trashed, disposable.noteId).deletedAt);
  assert.ok(trashed.folders.find((f: any) => f.id === disposable.folderId).deletedAt);
  await a.ask('purge', {folderId: disposable.folderId});
  await waitApplied(a, sent(await a.ask('send')), b);
  const purged = await b.ask('snapshot');
  assert.equal(note(purged, disposable.noteId), undefined);
  assert.equal(purged.folders.some((f: any) => f.id === disposable.folderId), false);
  assert.equal(purged.notes.length, 2);
  report.relatedDeletion = {passed: true, trashAtomic: true, purgeAtomic: true, otherNotebooksPreserved: true};

  await a.ask('stopDispatch'); await b.ask('stopDispatch');
  await a.ask('edit', {noteId: seed.noteId, title: 'A本地'});
  await b.ask('edit', {noteId: seed.noteId, title: 'B本地'});
  await a.ask('edit', {noteId: seed.otherId, title: '独立更新'});
  const concurrentA = sent(await a.ask('send')), concurrentB = sent(await b.ask('send'));
  await a.ask('startDispatch'); await b.ask('startDispatch');
  await Promise.all([waitApplied(a, concurrentA, b), waitApplied(b, concurrentB, a)]);
  const stateA = await a.ask('snapshot'), stateB = await b.ask('snapshot');
  assert.equal(note(stateA, seed.noteId).title, 'A本地');
  assert.equal(note(stateB, seed.noteId).title, 'B本地');
  assert.ok(stateA.conflictCount > 0 && stateB.conflictCount > 0);
  assert.equal(note(stateB, seed.otherId).title, '独立更新');
  report.concurrent = {passed: true, aConflicts: stateA.conflictCount, bConflicts: stateB.conflictCount, independentApplied: true};

  await a.ask('stopDispatch');
  await a.ask('edit', {noteId: seed.otherId, title: '恢复稿'});
  const queued = sent(await a.ask('send'));
  const beforeStatus = await a.ask('status', {batchId: queued, deviceId: b.ready.deviceId});
  assert.equal(applied(beforeStatus), false);
  assert.deepEqual(beforeStatus.route, target(b));
  const beforeReopenRequests = requests;
  await a.finish();
  const reopened = await launch('A-reopened', common, 0, false, false);
  assert.equal(reopened.ready.deviceId, a.ready.deviceId);
  assert.equal(reopened.ready.replicaId, a.ready.replicaId);
  assert.notEqual(reopened.ready.pid, b.ready.pid);
  await reopened.ask('setTarget', {...target(b), spaceId: 'future-wrong-space'});
  await reopened.ask('startDispatch');
  const finalStatus = await waitApplied(reopened, queued, b);
  assert.deepEqual(finalStatus.route, target(b));
  assert.equal(note(await b.ask('snapshot'), seed.otherId).title, '恢复稿');
  assert.equal(requests - beforeReopenRequests, 0, 'Recovery must use original cached route without center requests');
  report.reopen = {passed: true, originalBatchId: queued, route: finalStatus.route, pid: reopened.ready.pid, centerRequestDifference: 0};
  await Promise.all([reopened.finish(), b.finish()]);
  report.passed = true;
} catch (error) {
  failure = error;
  report.error = error instanceof Error ? error.stack : String(error);
} finally {
  const cleanupErrors: string[] = [];
  for (const host of hosts) {
    try { await host.killOwned(); } catch (error) {cleanupErrors.push(String(error));}
  }
  if (server?.listening) await new Promise<void>(done => server!.close(() => done()));
  if (app) {try {await app.close();} catch (error) {cleanupErrors.push(String(error));}}
  const helper = join(dir, 'cleanup.dart');
  await writeFile(helper, `import 'package:globalsend_native/globalsend_native.dart';
void main(List<String> args) {
  final core = GlobalSendNative.open(args[0]);
  try {
    final key = core.openKeyStoreIdentity(applicationId: args[1], installationId: args[2]);
    try { key.delete(); } finally { key.close(); }
  } on GlobalSendNativeException catch (error) {
    if (error.callStatus != NativeCallStatus.noContent) rethrow;
  }
}
`, 'utf8');
  let removed = 0;
  for (const installation of installations) {
    try {
      const log = createWriteStream(join(dir, 'cleanup-' + installation + '.log'));
      const child = spawn(dart, ['--packages=' + resolve('.dart_tool/package_config.json'), helper, sdk, applicationId, installation], {stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true});
      child.stdout.pipe(log, {end: false}); child.stderr.pipe(log, {end: false});
      const closed = new Promise<number | null>((done, reject) => {child.once('error', reject); child.once('close', done);});
      let timer: ReturnType<typeof setTimeout> | undefined;
      try {
        const code = await Promise.race([closed, new Promise<never>((_, reject) => {timer = setTimeout(() => {child.kill(); reject(new Error('Identity cleanup timeout'));}, 30000);})]);
        assert.equal(code, 0, 'Isolated KSP cleanup failed: ' + installation);
        removed++;
      } finally {clearTimeout(timer); log.end();}
    } catch (error) {cleanupErrors.push(String(error));}
  }
  report.testIdentitiesRemoved = removed === installations.length;
  // Only this run's center contains its synthetic signing key. Preserve app data
  // and process logs for diagnosis, but remove the disposable center/key material.
  assert.ok(resolve(dir).startsWith(parent + sep));
  try {await rm(join(dir, 'center'), {recursive: true});}
  catch (error: any) {if (error.code !== 'ENOENT') cleanupErrors.push(String(error));}
  if (cleanupErrors.length) {report.cleanupErrors = cleanupErrors; report.passed = false;}
  report.centerRequests = requests;
  await writeFile(join(dir, 'result.json'), JSON.stringify(report, null, 2), 'utf8');
  await writeFile(join(reportRun, 'result.json'), JSON.stringify(report, null, 2), 'utf8');
  await writeFile(join(reportParent, 'last-result.json'), JSON.stringify(report, null, 2), 'utf8');
}
console.log(JSON.stringify(report));
if (failure || !report.passed) process.exitCode = 1;
