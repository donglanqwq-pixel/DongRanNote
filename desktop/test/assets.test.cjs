'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');
const {createAssetHandler} = require('../electron/assets.cjs');

test('protocol serves actual bytes, HEAD metadata, and required security headers', async t => {
  const base = path.resolve(__dirname, '../.cache/tmp');
  await fs.mkdir(base, {recursive: true});
  const root = await fs.mkdtemp(path.join(base, 'assets-'));
  t.after(() => fs.rm(root, {recursive: true, force: true}));
  await fs.writeFile(path.join(root, 'index.html'), '<!doctype html><title>local</title>');
  const wasm = Buffer.from([0, 97, 115, 109, 1, 0, 0, 0]);
  await fs.writeFile(path.join(root, 'runtime.wasm'), wasm);
  const handle = createAssetHandler(root);
  const index = await handle(new Request('qingjian://app/'));
  assert.equal(index.status, 200);
  assert.match(await index.text(), /local/);
  const response = await handle(new Request('qingjian://app/runtime.wasm'));
  assert.deepEqual(Buffer.from(await response.arrayBuffer()), wasm);
  assert.equal(response.headers.get('content-type'), 'application/wasm');
  assert.equal(response.headers.get('cross-origin-embedder-policy'), 'require-corp');
  assert.equal(response.headers.get('cross-origin-opener-policy'), 'same-origin');
  assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
  assert.match(response.headers.get('content-security-policy'), /default-src 'self'/);
  const head = await handle(new Request('qingjian://app/runtime.wasm', {method: 'HEAD'}));
  assert.equal(head.headers.get('content-length'), '8');
  assert.equal((await head.arrayBuffer()).byteLength, 0);
});

test('protocol rejects mutations, other origins, missing files, and escaping symlinks', async t => {
  const base = path.resolve(__dirname, '../.cache/tmp');
  await fs.mkdir(base, {recursive: true});
  const dir = await fs.mkdtemp(path.join(base, 'escape-'));
  t.after(() => fs.rm(dir, {recursive: true, force: true}));
  const root = path.join(dir, 'web');
  await fs.mkdir(root);
  await fs.writeFile(path.join(dir, 'private.txt'), 'must remain inaccessible');
  let canCreateSymlink = true;
  try { await fs.symlink(path.join(dir, 'private.txt'), path.join(root, 'escape.txt')); }
  catch (error) {
    if (process.platform !== 'win32' || !['EPERM', 'EACCES'].includes(error.code)) throw error;
    canCreateSymlink = false;
    t.diagnostic('Windows did not grant symlink creation; only that assertion is unavailable on this host.');
  }
  const handle = createAssetHandler(root);
  for (const [request, status] of [
    [new Request('qingjian://app/', {method: 'POST', body: 'x'}), 405],
    [new Request('https://example.test/'), 403],
    [new Request('qingjian://app/missing'), 404],
    ...(canCreateSymlink ? [[new Request('qingjian://app/escape.txt'), 403]] : []),
    [new Request('qingjian://app/..%2fprivate.txt'), 403],
  ]) assert.equal((await handle(request)).status, status, request.url);
});
