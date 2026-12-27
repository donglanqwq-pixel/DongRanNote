/** Isolated real Windows Note application acceptance. Run through run_project.ps1.
 * Never installs trust, changes network configuration, or accesses production identities.
 */
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { keys, certificate } from './note_sync_test_cert.mts';
import { mkdir, mkdtemp, readFile, writeFile, rename, rm } from 'node:fs/promises';
import { createWriteStream } from 'node:fs';
import { createServer } from 'node:https';
import { networkInterfaces } from 'node:os';
import { isIPv4 } from 'node:net';
import { spawn } from 'node:child_process';
import { basename, join, resolve, sep } from 'node:path';
import { pathToFileURL } from 'node:url';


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
const parent = resolve('build/verification/note-sync-normal-runtime');
const reportParent = resolve('artifacts/reports/verification/note-sync-normal-runtime');
await mkdir(parent, {recursive: true});
const dir = await mkdtemp(join(parent, 'case-'));
await mkdir(reportParent, {recursive:true});
const reportRun = join(reportParent, basename(dir));
await mkdir(reportRun);
const runId = randomUUID();
const applicationId = 'com.donglan.dongrannote';
const installations = [randomUUID(), randomUUID()];
const sdk = resolve('third_party/globalsend_sdk/windows/globalsend_sdk.dll');
const windowUi = process.env.NOTE_SYNC_WINDOW_UI === '1';
const offlineDiscovery = process.env.NOTE_SYNC_OFFLINE_DISCOVERY === '1';
const resumeTest = process.env.NOTE_SYNC_TEST_RESUME === '1';
const queueDuringSuspension = process.env.NOTE_SYNC_QUEUE_WHILE_SUSPENDED === '1';
const openResumeEditor = process.env.NOTE_SYNC_RESUME_EDITOR === '1';
assert.ok(!openResumeEditor || (queueDuringSuspension && !windowUi),
  'Open editor scenario requires the queued-ink path starting in the main folder');
assert.ok(!queueDuringSuspension || resumeTest, 'Queued ink test requires resume acceptance');
assert.ok(!resumeTest || (process.env.NOTE_SYNC_SHORT_UI !== '1' && process.env.NOTE_SYNC_SETTINGS_HEADLESS !== '1'),
  'Resume acceptance requires the full normal runtime scenario');
const report: Record<string, any> = {passed: false, fixtureOnly: true, runId, runDirectory: dir, realCenterClock: true};
const hosts: Host[] = [];
let requests = 0;
let app: any;
let server: ReturnType<typeof createServer> | undefined;
let failure: unknown;
const relayAdmissions: Record<string, unknown>[] = [];
const relayPreflights: Record<string, unknown>[] = [];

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
  await atomicJson(configPath, {...common, applicationId, installationId: installations[index], bindIp: process.env.NOTE_SYNC_MULTI_NIC === '1' ? null : bindIp,
    dataRoot, sdkRoot, controlRoot, createIdentity, startDispatch, windowUi, resumeTest, name: 'Note-'+index});
  const log = createWriteStream(join(controlRoot, 'process.log'));
  const child = spawn(resolve(noteExe), [configPath], {
    windowsHide: !windowUi, stdio: ['ignore', 'pipe', 'pipe'],
    env:{...process.env,DONRANNOTE_DATA_DIR:dataRoot},
  });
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
  assert.ok(!host.ready.error, label + ': ' + host.ready.error);
  assert.equal(host.ready.pid, child.pid);
  assert.equal(host.ready.applicationId, applicationId);
  if (createIdentity) installations[index] = host.ready.installationId;
  else assert.equal(host.ready.installationId, installations[index]);
  for (const field of ['deviceId', 'spaceId', 'abi']) assert.ok(host.ready[field], label + ' missing ready.' + field);
  return host;
}
function target(host: Host) {
  const {deviceId, applicationId, installationId, spaceId} = host.ready;
  return {deviceId, applicationId, installationId, spaceId};
}
function applied(value: any) { return value.stage === 3 || value.stage === 'applied'; }
function sent(value: any) { assert.equal(value.noChanges, false); assert.ok(value.batchId); return value.batchId as string; }
async function windowEvidence(pids: number[]) {
  assert.ok(pids.every(value => Number.isSafeInteger(value) && value > 0));
  const script = `$ErrorActionPreference='Stop'
[Console]::OutputEncoding=[System.Text.UTF8Encoding]::new($false)
Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class NoteWindowProbe {
 [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
}
'@
$ids=ConvertFrom-Json $env:NOTE_SYNC_WINDOW_PIDS
$rows=@(foreach($processId in $ids){
 $p=Get-Process -Id $processId
 $p.Refresh()
 [ordered]@{pid=$p.Id;windowHandle=$p.MainWindowHandle.ToInt64();visible=[NoteWindowProbe]::IsWindowVisible($p.MainWindowHandle);title=$p.MainWindowTitle}
})
ConvertTo-Json -InputObject $rows -Compress`;
  const child = spawn('pwsh', ['-NoProfile','-Command',script], {
    windowsHide:true, stdio:['ignore','pipe','pipe'],
    env:{...process.env,NOTE_SYNC_WINDOW_PIDS:JSON.stringify(pids)},
  });
  let stdout='', stderr='';
  child.stdout.on('data', value => {stdout+=String(value);});
  child.stderr.on('data', value => {stderr+=String(value);});
  const code=await new Promise<number|null>((done,reject)=>{child.once('error',reject);child.once('close',done);});
  assert.equal(code,0,'Window ownership evidence: '+stderr);
  const rows=JSON.parse(stdout);
  assert.equal(rows.length,pids.length);
  for(const row of rows){assert.ok(pids.includes(row.pid));assert.ok(row.windowHandle);assert.equal(row.visible,true);}
  return rows;
}
async function waitApplied(host: Host, batchId: string, peer: Host) {
  return until(host.label + '/applied/' + batchId, () => host.ask('status', {batchId, deviceId: peer.ready.deviceId}), applied);
}
const byId = (values: any[]) => [...values].sort((a, b) => String(a.id).localeCompare(String(b.id)));
const note = (snapshot: any, id: string) => snapshot.notes.find((item: any) => item.id === id);
function boundEndpoints(status: any): {address: string, port: number}[] {
  assert.ok(Array.isArray(status.boundEndpoints) && status.boundEndpoints.length > 0,
    'Runtime must expose at least one bound endpoint');
  return status.boundEndpoints.map((row: any) => {
    assert.ok(typeof row.address === 'string' && isIPv4(row.address));
    assert.ok(Number.isInteger(row.port) && row.port > 0 && row.port <= 65535);
    return {address: row.address as string, port: row.port as number};
  }).sort((a: {address: string}, b: {address: string}) => a.address.localeCompare(b.address));
}

try {
  const {buildApp} = await import(pathToFileURL(join(gsRoot, 'server/src/server.ts')).href);
  app = await buildApp({dataDir: join(dir, 'center'), publicBaseUrl: 'https://fixture.invalid/gs', diskReserve: 0, log: false});
  await app.ready();
  const {accountFixture} = await import(pathToFileURL(join(gsRoot, 'server/test/sdk_account_fixture.ts')).href);
  const accounts = accountFixture(app, '/gs');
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
      if (req.method === 'POST' && req.url === '/gs/api/sdk/v1/authorization' && response.statusCode === 200) {
        await accounts.approve('note-live', response.json().id, applicationId);
      }
      if (req.method === 'POST' && req.url === '/gs/api/sdk/v1/relay/batches/preflight') {
        const offer = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        const result = response.json();
        // Synthetic routing identifiers and availability only. Signed controls,
        // authentication headers and content never enter the report.
        relayPreflights.push({batchId: offer.batchId, target: offer.target,
          spaceId: offer.spaceId, status: response.statusCode,
          eligible: result.eligible === true, validForMs: result.validForMs ?? null,
          responseBatchId: result.batchId ?? null, responseTarget: result.target ?? null});
        await atomicJson(join(dir, 'relay-preflights.json'), relayPreflights);
      }
      if (req.method === 'POST' && req.url === '/gs/api/sdk/v1/relay/batches' && response.statusCode < 300) {
        const offer = JSON.parse(Buffer.concat(chunks).toString('utf8'));
        const admitted = response.json();
        // Public batch routing only: never persist authentication headers or
        // signed controls. Record the real center response, not just a request.
        assert.equal(admitted.batch.batchId, offer.batchId);
        relayAdmissions.push({batchId: offer.batchId, target: offer.target,
          spaceId: offer.spaceId, transferId: admitted.batch.transferId,
          replayed: admitted.replayed});
        await atomicJson(join(dir, 'relay-admissions.json'), relayAdmissions);
        await writeFile(join(dir, 'relay-accepted'), 'yes');
      }
      report.centerCalls ??= []; report.centerCalls.push({path:req.url?.split('?')[0],status:response.statusCode});
      res.writeHead(response.statusCode, response.headers); res.end(response.rawPayload);
    } catch {
      report.centerCalls ??= [];
      report.centerCalls.push({path:req.url?.split('?')[0],status:500,fixtureFailure:true});
      res.writeHead(500); res.end('{}');
    }
  });
  await new Promise<void>((done, reject) => {server!.once('error', reject); server!.listen(0, '127.0.0.1', done);});
  const address = server.address(); assert.ok(address && typeof address !== 'string');
  const trust = (await app.inject({method: 'POST', url: '/gs/api/sdk/v1/info', payload: {}})).json();
  const common = {origin: 'https://127.0.0.1:' + address.port, prefix: '/gs', caPem,
    instanceId: trust.instanceId, issuerPem: trust.issuerPublicKeyPem};
  if (process.env.NOTE_SYNC_SETTINGS_HEADLESS === '1') {
    const configuration = join(dir, 'live-settings-config.json');
    await writeFile(configuration, JSON.stringify({...common, root:dir, sdk, bindIp}), 'utf8');
    const log = createWriteStream(join(dir, 'live-settings-process.log'));
    const child = spawn('pwsh', ['-NoProfile', '-File', resolve('tool/run_project.ps1'),
      'flutter', 'test', '--no-pub', 'test/note_sync_live_settings_test.dart', '--reporter', 'expanded'], {
      windowsHide:true, stdio:['ignore','pipe','pipe'], env:{...process.env, NOTE_SYNC_LIVE_CONFIG:configuration},
    });
    child.stdout.pipe(log, {end:false}); child.stderr.pipe(log, {end:false});
    const code = await new Promise<number|null>((done,reject)=>{child.once('error',reject);child.once('close',done);});
    log.end();
    assert.equal(code,0,'Headless actual settings chain failed: '+join(dir,'live-settings-process.log'));
    report.liveSettings = await jsonIfPresent(join(dir,'live-settings-result.json'));
    assert.equal(report.liveSettings?.passed,true);
    // Include uploads after the initial approval too. A second queued batch
    // must have gone direct when the receiver returned, never via that click.
    const approved = report.liveSettings.relayDestinationWithMultipleQueuedBatches;
    assert.ok(relayPreflights.some(row => row.batchId === approved.batchId &&
      row.responseBatchId === approved.batchId && row.eligible === true && row.status === 200));
    approved.centerPreflights = relayPreflights;
    assert.ok(relayAdmissions.length > 0);
    for (const admission of relayAdmissions) {
      assert.equal(admission.batchId, approved.batchId);
      assert.deepEqual(admission.target, approved.centerAdmissions[0].target);
      assert.equal(admission.spaceId, approved.centerAdmissions[0].spaceId);
    }
    approved.centerAdmissions = relayAdmissions;
    report.passed=true;
  } else {
  const a = await launch('A', common, 0, true, true);
  const b = await launch('B', common, 1, true, true);
  report.initialPids = [a.ready.pid, b.ready.pid];
  report.normalControllerAndRuntime = true;
  if (windowUi) {
    assert.equal(a.ready.windowUi, true); assert.equal(b.ready.windowUi, true);
    report.nativeWindowUi = {enrollmentInBothWindows:true, windows:await windowEvidence([a.ready.pid,b.ready.pid]), captures:[]};
  }
  const expectedAbi = Number(process.env.NOTE_SYNC_EXPECTED_ABI ?? '0x10086');
  assert.equal(a.ready.abi, expectedAbi); assert.equal(b.ready.abi, expectedAbi);
  report.sdkAbi=a.ready.abi;
  const rosterA = await a.ask('catalog'), rosterB = await b.ask('catalog');
  assert.ok(rosterA.some((r:any) => r.installationId === b.ready.installationId && typeof r.name === 'string'));
  assert.ok(rosterB.some((r:any) => r.installationId === a.ready.installationId && typeof r.name === 'string'));
  report.catalogBeforeAudience = true;
  await a.ask('targets', {installations: [b.ready.installationId]});
  await b.ask('targets', {installations: [a.ready.installationId]});
  if (windowUi) {
    report.nativeWindowUi.captures.push(await a.ask('capture',{name:'window-selected-unapproved'}));
    report.nativeWindowUi.captures.push(await b.ask('capture',{name:'window-selected-unapproved'}));
  }
  if (process.env.NOTE_SYNC_SHORT_UI === '1') {
    assert.equal(windowUi, true);
    await b.ask('approve', {installationId:a.ready.installationId});
    await a.ask('approve', {installationId:b.ready.installationId});
    await a.ask('createUiNote', {title:'双窗口正常同步笔记'});
    const received = await until('UI-created note received', () => b.ask('snapshot'),
      v => v.notes.some((n:any) => n.title === '双窗口正常同步笔记'));
    const source = await a.ask('snapshot');
    assert.deepEqual(byId(received.notes), byId(source.notes));
    assert.ok(source.notes.some((n:any) => n.pages.some((p:any) => p.objects.length > 0)), 'Created note must contain the drawn ink');
    await until('UI-created note applied', () => a.ask('status'), v => v.pendingCount === 0);
    await b.ask('openUiNote', {title:'双窗口正常同步笔记'});
    report.shortUiPath = {loginThroughQrControl:true, targetsAndApprovalThroughControls:true,
      createdThroughControls:true, openedOnReceiver:true, identicalNotes:true};
    report.passed = true;
  } else {
  let seed: any;
  if (offlineDiscovery) {
    // No notebook batch exists yet, so the dispatch journal has not acquired
    // persistent peer hints. First data transfer must use native LAN discovery.
    await b.ask('approve', {installationId:a.ready.installationId});
    await a.ask('approve', {installationId:b.ready.installationId});
    const seenA=await until('A authenticated multicast hint',()=>a.ask('status'),v=>v.localDiscovery?.active && v.localDiscovery.hintUpdates>0);
    const seenB=await until('B authenticated multicast hint',()=>b.ask('status'),v=>v.localDiscovery?.active && v.localDiscovery.hintUpdates>0);
    await new Promise<void>(done=>server!.close(()=>done()));
    report.offlineDiscovery={centerStoppedBeforeFirstBatch:true,centerRequestsAtStop:requests,hints:[seenA.localDiscovery,seenB.localDiscovery]};
    seed=await a.ask('seed', {spaceObjects: openResumeEditor});
  } else {
    seed = await a.ask('seed', {spaceObjects: openResumeEditor});
    await until('unauthorized original queue', () => a.ask('status'), v => v.waitingAuthorization > 0);
    assert.equal((await b.ask('snapshot')).notes.length, 0);
    report.explicitScopeBeforeWrite = true;
    await b.ask('approve', {installationId: a.ready.installationId});
    await a.ask('approve', {installationId: b.ready.installationId});
  }
  if (windowUi) {
    report.nativeWindowUi.captures.push(await a.ask('capture',{name:'window-approved'}));
    report.nativeWindowUi.captures.push(await b.ask('capture',{name:'window-approved'}));
  }
  const initial = await until('automatic snapshot and attachment', () => b.ask('snapshot'), v => v.notes.length === 2);
  const source = await a.ask('snapshot');
  assert.deepEqual(byId(initial.notes), byId(source.notes));
  assert.deepEqual(byId(initial.folders), byId(source.folders));
  assert.deepEqual(byId(initial.assets), byId(source.assets));
  assert.ok(initial.assets.some((v:any)=>v.id === seed.assetId && v.size > 0));
  await until('initial applied', () => a.ask('status'), v => v.pendingCount === 0);
  report.automaticSnapshot = {passed: true, notes: initial.notes.length, attachmentCount: initial.assets.length};
  const receivedImage = await b.ask('readImage', {assetId: seed.assetId});
  assert.equal(receivedImage.bytes, initial.assets.find((v:any) => v.id === seed.assetId).size);
  assert.ok(receivedImage.width > 1 && receivedImage.height > 1);
  report.automaticSnapshot.decodedImage = receivedImage;
  if (openResumeEditor) {
    const page = await b.ask('openResumePage', {folderId: seed.folderId, noteId: seed.noteId});
    assert.equal(page.noteId, seed.noteId);
    assert.equal(page.title, '原稿');
    assert.equal(page.text, '完整中文正文');
    assert.equal(page.assetId, seed.assetId);
    assert.deepEqual(page.ink, ['ink']);
    report.openEditor = {before: page};
  }
  const change = {noteId: seed.noteId, title: '自动增量', text: '第二次中文正文', addInk: queueDuringSuspension};
  let unlockAt = 0;
  if (resumeTest) {
    const before = boundEndpoints(await b.ask('status'));
    if (queueDuringSuspension) {
      const paused = await b.ask('checkpoint');
      assert.deepEqual(paused.boundEndpoints, [], 'No listener may advertise while suspended');
      const savedAt = Date.now();
      await a.ask('edit', change);
      const queued = await until('automatic admission while peer suspended', () => a.ask('status'),
        v => v.pendingCount === 1 && v.pendingBatches?.length === 1);
      const admissionMs = Date.now() - savedAt;
      // Span a full control I/O budget. The first dial can connect to a
      // suspended socket without any receiver being available to handle it.
      await delay(6500);
      const waiting = await a.ask('status');
      assert.deepEqual(waiting.pendingBatches, queued.pendingBatches);
      const sleeping = await b.ask('snapshot');
      assert.deepEqual(note(sleeping,seed.noteId), note(initial,seed.noteId));
      assert.equal(sleeping.proofCount, initial.proofCount);
      report.queuedInk = {admissionMs, pendingBeforeUnlock: waiting.pendingCount,
        originalStillVisible: true, stablePending: true, sentBefore: waiting.sentCount};
    }
    const resumedAt = Date.now();
    unlockAt = resumedAt;
    const foreground = await b.ask('foregroundAfterSuspension');
    if (queueDuringSuspension) {
      assert.ok(Array.isArray(foreground.foregroundEndpoints));
      assert.ok(foreground.foregroundEndpoints.every((row: any) =>
        !before.some(old => old.address === row.address && old.port === row.port)),
        'A parked endpoint was briefly advertised as usable on unlock');
      report.queuedInk.parkedEndpointReadmitted = false;
    }
    // Status reads only the original controller callback snapshot. They do not
    // refresh the receiver or trigger another lifecycle opportunity.
    const restored = await until('same-IP receiver rebuilt after suspension', () => b.ask('status'), value => {
      if (!Array.isArray(value.boundEndpoints) || value.boundEndpoints.length !== before.length) return false;
      const after = boundEndpoints(value);
      return after.every((endpoint, i) => endpoint.address === before[i].address && endpoint.port !== before[i].port);
    });
    report.foregroundAfterSuspension = {
      before, after: boundEndpoints(restored), receiverPid: b.ready.pid,
      rebuiltWithinMs: Date.now() - resumedAt, sameIpNewPorts: true,
      receiverManuallyRefreshed: false,
    };
  }
  if (!queueDuringSuspension) await a.ask('edit', change);
  const delta = await until('automatic delta', () => b.ask('snapshot'), v => note(v,seed.noteId)?.title === '自动增量');
  const readAt = Date.now();
  assert.deepEqual(note(delta,seed.noteId), note(await a.ask('snapshot'),seed.noteId));
  const settled = await until('delta applied', () => a.ask('status'), v => v.pendingCount === 0);
  if (queueDuringSuspension) {
    const objects = note(delta,seed.noteId).pages[0].objects;
    for (const id of ['ink', 'locked-ink-1', 'locked-ink-2']) {
      assert.equal(objects.filter((o:any) => o.id === id).length, 1, 'expected one stroke: ' + id);
    }
    assert.equal(delta.proofCount, initial.proofCount + 1);
    assert.equal(settled.sentCount, report.queuedInk.sentBefore + 1);
    Object.assign(report.queuedInk, {readAfterUnlockMs: readAt - unlockAt,
      appliedAfterUnlockMs: Date.now() - unlockAt, originalAndCrossOnce: true, newProofs: 1});
  }
  if (resumeTest) {
    assert.ok(delta.proofCount > initial.proofCount, 'Post-resume delta must create a business application receipt');
    for (const [host, peer] of [[a, b], [b, a]]) {
      const live = await until('direct evidence on ' + host.label, () => host.ask('status'),
        s => s.routes?.some((r:any) => r.installationId === peer.ready.installationId && r.kind === 'direct'));
      assert.equal(live.failure, null, host.label + ': working LAN transfer marked as failed');
      report.foregroundAfterSuspension[host.label + 'Direct'] = live.routes.some((r:any) =>
        r.installationId === peer.ready.installationId && r.kind === 'direct');
    }
    // An idle LAN announcement is not another exchange. It must neither
    // erase nor extend the sender's reply or the receiver's receipt.
    const idleStart = Date.now();
    if (process.env.NOTE_SYNC_TEST_HINT_AFTER_RECEIPT === '1') {
      await Promise.all([[a,b], [b,a]].map(async ([host,peer]) => {
        const previous = await host.ask('status');
        const direct = (s:any) => s.routes.find((r:any) =>
          r.installationId === peer.ready.installationId && r.kind === 'direct');
        assert.ok(direct(previous), host.label + ': missing exchange before hint');
        const next = await until('next verified LAN hint on ' + host.label, () => host.ask('status'),
          s => s.localDiscovery.hintUpdates > previous.localDiscovery.hintUpdates, 11500);
        assert.equal(direct(next)?.observedAtMs, direct(previous).observedAtMs,
          host.label + ': discovery changed the timestamp of the last real exchange');
      }));
      report.foregroundAfterSuspension.outboundReplySurvivedDiscovery = true;
      report.foregroundAfterSuspension.inboundReceiptSurvivedDiscovery = true;
    }
    // Read the last pushed state without triggering a refresh or another send.
    await delay(Math.max(0, 15500 - (Date.now() - idleStart)));
    for (const host of [a, b]) {
      const quiet = await host.ask('status');
      assert.deepEqual(quiet.routes, [], 'Idle route evidence must expire on ' + host.label);
      assert.equal(quiet.failure, null, host.label + ': stale failure after a successful transfer');
    }
    report.foregroundAfterSuspension.idleEvidenceExpired = true;
    report.foregroundAfterSuspension.noFalseSyncAlert = true;
    report.foregroundAfterSuspension.postResumeDeltaReadBack = true;
    report.foregroundAfterSuspension.postResumeDeltaApplied = true;
    report.foregroundAfterSuspension.businessProofCountBefore = initial.proofCount;
    report.foregroundAfterSuspension.businessProofCountAfter = delta.proofCount;
  }
  if (openResumeEditor) {
    const page = await b.ask('inspectResumePage');
    assert.equal(page.noteId, seed.noteId);
    assert.equal(page.pageId, report.openEditor.before.pageId);
    assert.equal(page.title, change.title);
    assert.equal(page.text, change.text);
    assert.equal(page.assetId, seed.assetId);
    assert.deepEqual([...page.ink].sort(), ['ink', 'locked-ink-1', 'locked-ink-2']);
    report.openEditor.after = page;
  }
  const before = delta.proofCount;
  await a.ask('send'); await delay(500);
  assert.equal((await b.ask('snapshot')).proofCount,before);
  report.automaticDeltaAndIdempotency = true;
  if (openResumeEditor) {
    const edited = await b.ask('continueResumePage');
    const added = edited.ink.filter((id: string) => !report.openEditor.after.ink.includes(id));
    assert.equal(edited.ink.length, 4);
    assert.equal(edited.assetId, seed.assetId);
    assert.equal(added.length, 1);
    const returned = await until('stylus input from the same editor', () => a.ask('snapshot'),
      v => note(v,seed.noteId)?.pages[0].objects.some((o:any) => o.id === added[0]));
    assert.deepEqual(note(returned,seed.noteId), note(await b.ask('snapshot'),seed.noteId));
    await until('stylus input acknowledged', () => b.ask('status'), v => v.pendingCount === 0);
    report.openEditor.writtenBack = edited;
  }
  await b.ask('edit', {noteId: seed.otherId, title: '反向更新'});
  await until('reverse direction', () => a.ask('snapshot'), v => note(v,seed.otherId)?.title === '反向更新');
  await until('reverse applied', () => b.ask('status'), v => v.pendingCount === 0);
  report.bidirectional = true;
  if (windowUi) {
    report.nativeWindowUi.captures.push(await a.ask('capture',{name:'window-bidirectional'}));
    report.nativeWindowUi.captures.push(await b.ask('capture',{name:'window-bidirectional'}));
  }
  await b.finish();
  await a.ask('edit', {noteId: seed.otherId, title: '离线保存后恢复'});
  await until('durable pending before close', () => a.ask('status'), v => v.pendingCount > 0);
  await a.finish();
  const reopened = await launch('A-reopened', common, 0, false, true);
  assert.equal(reopened.ready.deviceId, a.ready.deviceId);
  await reopened.ask('targets', {installations: []});
  const reopenedB = await launch('B-reopened', common, 1, false, true);
  const recovered = await until('original queue after reopen and target removal', () => reopenedB.ask('snapshot'), v => note(v,seed.otherId)?.title === '离线保存后恢复');
  assert.equal(note(recovered,seed.otherId).title,'离线保存后恢复');
  await until('original task applied', () => reopened.ask('status'), v => v.pendingCount === 0);
  assert.deepEqual((await reopened.ask('status')).targets, []);
  report.reopenOriginalTarget = {passed: true, newPid: reopened.ready.pid, deviceId: reopened.ready.deviceId};
  assert.deepEqual(await reopenedB.ask('readImage', {assetId: seed.assetId}), receivedImage);
  report.reopenOriginalTarget.imageReadBack = true;
  if (offlineDiscovery && openResumeEditor) {
    for (const host of [reopened, reopenedB]) {
      assert.equal((await host.ask('status')).failure, null, host.label + ': cold start marked as failed');
    }
    // Only now ask for a manual refresh; it must explain the failed directory
    // request without retroactively declaring an applied LAN task failed.
    await assert.rejects(reopenedB.ask('catalog'), /暂时无法刷新设备目录，请稍后重试/);
    assert.equal((await reopenedB.ask('status')).failure, null);
    report.offlineDiscovery.manualRefreshReportedSeparately = true;
  }
  if (windowUi) {
    report.nativeWindowUi.captures.push(await reopened.ask('capture',{name:'window-recovered'}));
    report.nativeWindowUi.captures.push(await reopenedB.ask('capture',{name:'window-recovered'}));
    report.nativeWindowUi.selectionApprovalAndSyncThroughControls = true;
  }
  if (process.env.NOTE_SYNC_HOLD_UI === '1') {
    await atomicJson(join(parent, 'ui-ready.json'), {runId, dir, pids:[reopened.ready.pid,reopenedB.ready.pid]});
    await until('UI inspection completion', () => jsonIfPresent(join(dir,'ui-reviewed.json')), v => v?.done === true, 180000);
  }
  await Promise.all([reopened.finish(), reopenedB.finish()]);
  if (offlineDiscovery) {
    assert.equal(requests,report.offlineDiscovery.centerRequestsAtStop);
    report.offlineDiscovery.firstSnapshotDeltaReverseAndReopenPassed=true;
    report.offlineDiscovery.centerRequestsDuringTransfer=0;
  }
  report.passed = true;
  }
  }
} catch (error) {
  failure = error;
  report.error = error instanceof Error ? error.stack : String(error);
  report.finalStatuses=[];
  for(const host of hosts){
    try{report.finalStatuses.push({label:host.label,status:await host.ask('status')});}
    catch { /* Closed hosts have already released their SDK resources. */ }
  }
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
  const actualInstallations = new Set<string>();
  for (const name of ['a','b']) {
    const base = join(dir,name,'data/sync-sdk-v1/com.donglan.dongrannote');
    const active = await readFile(base+'.active','utf8').catch(e=>{if(e.code!=='ENOENT')throw e;return '';});
    if (active) assert.match(active,/^sync_[0-9a-z]+_[0-9a-z]+$/);
    for(const path of active ? [base,base+'.'+active] : [base]){
      const profile = await jsonIfPresent(join(path,'profile.json'));
      if (profile) {assert.equal(profile.applicationId, applicationId); actualInstallations.add(profile.installationId);}
    }
  }
  let removed = 0;
  for (const installation of actualInstallations) {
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
  report.testIdentitiesRemoved = removed === actualInstallations.size;
  // Only this run's center contains its synthetic signing key. Preserve app data
  // and process logs for diagnosis, but remove the disposable center/key material.
  assert.ok(resolve(dir).startsWith(parent + sep));
  try {await rm(join(dir, 'center'), {recursive: true});}
  catch (error: any) {if (error.code !== 'ENOENT') cleanupErrors.push(String(error));}
  if (cleanupErrors.length) {report.cleanupErrors = cleanupErrors; report.passed = false;}
  report.centerRequests = requests;
  report.relayPreflights = relayPreflights;
  await writeFile(join(dir, 'result.json'), JSON.stringify(report, null, 2), 'utf8');
  await writeFile(join(reportRun, 'result.json'), JSON.stringify(report, null, 2), 'utf8');
  const pointer = process.env.NOTE_SYNC_SETTINGS_HEADLESS === '1' ? 'last-settings-result.json' : resumeTest ? 'last-resume-result.json' : offlineDiscovery ? 'last-offline-discovery-result.json' : windowUi ? 'last-window-ui-result.json' : 'last-result.json';
  await writeFile(join(reportParent, pointer), JSON.stringify(report, null, 2), 'utf8');
}
console.log(JSON.stringify(report));
if (failure || !report.passed) process.exitCode = 1;
