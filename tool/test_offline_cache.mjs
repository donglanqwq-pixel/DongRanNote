// Contract tests for generated offline worker, independent of a browser host.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { resolve } from 'node:path';
import { createHash } from 'node:crypto';
import vm from 'node:vm';

const root = resolve(process.argv[2] ?? 'build/web');
const manifest = JSON.parse(await readFile(resolve(root, 'offline-manifest.json'), 'utf8'));
const script = await readFile(resolve(root, 'app_offline.js'), 'utf8');
const handlers = new Map();
const entries = new Map();
const removed = [];
const requested = [];
let claimed = false;
let prefetched = [];
const scope = 'https://example.test/notes/';
const prefix = 'qingjian-static-%2Fnotes%2F-';
const name = prefix + manifest.version;
const cache = {
  async addAll(requests) {
    prefetched = requests;
    for (const request of requests) {
      entries.set(request.url, { url: request.url, source: 'cache' });
    }
  },
  async match(url) { return entries.get(String(url)); },
};
const self = {
  registration: { scope },
  clients: { async claim() { claimed = true; } },
  addEventListener(type, handler) { handlers.set(type, handler); },
};
const caches = {
  async open(value) { assert.equal(value, name); return cache; },
  async keys() { return [name, prefix + 'old', 'other-app-cache']; },
  async delete(value) { removed.push(value); return true; },
};
vm.runInNewContext(script, {
  self, caches, URL, Request, Set, encodeURIComponent,
  async fetch(request) { requested.push(request.url); return { source: 'network' }; },
});

for (const [file, expected] of Object.entries(manifest.sha256)) {
  assert.ok(!file.includes('..') && !file.startsWith('/'));
  assert.ok(!file.includes('ml_workspace'), 'Developer training assets must stay out of release');
  const hash = createHash('sha256').update(await readFile(resolve(root, file))).digest('hex');
  assert.equal(hash, expected, `Manifest hash mismatch: ${file}`);
}
assert.equal(Object.keys(manifest.sha256).length, manifest.file_count);
assert.ok(manifest.sha256['main.dart.js']);
assert.ok(manifest.sha256['archive_deflate_worker.js'], 'Archive worker must ship offline');
assert.ok(manifest.sha256['assets/packages/pdfrx/assets/pdfium.wasm']);
assert.ok(manifest.sha256['assets/assets/fonts/NotoSansSC-Regular.ttf']);

async function lifecycle(type) {
  let promise;
  handlers.get(type)({ waitUntil(value) { promise = value; } });
  await promise;
}
await lifecycle('install');
assert.equal(prefetched.length, manifest.file_count);
assert.ok(prefetched.every(request => request.url.startsWith(scope)));
assert.ok(prefetched.every(request => request.cache === 'reload'),
  'A new worker must bypass fresh HTTP entries belonging to an older build');
await lifecycle('activate');
assert.deepEqual(removed, [prefix + 'old']);
assert.equal(claimed, true);

async function request(path, { method = 'GET', mode = 'cors' } = {}) {
  let response;
  handlers.get('fetch')({ request: { url: new URL(path, scope).href, method, mode },
    respondWith(value) { response = value; } });
  return response ? await response : undefined;
}
assert.equal((await request('main.dart.js?v=1')).source, 'cache');
assert.equal((await request('page/123', { mode: 'navigate' })).url, scope + 'index.html');
assert.equal(await request('main.dart.js', { method: 'POST' }), undefined);
assert.equal(await request('https://other.test/main.dart.js'), undefined);
assert.equal(await request('private-note.dlnote'), undefined);
entries.delete(scope + 'main.dart.js');
assert.equal((await request('main.dart.js')).source, 'network');
assert.deepEqual(requested, [scope + 'main.dart.js']);

console.log(JSON.stringify({
  result: 'passed', files_verified: manifest.file_count, static_bytes: manifest.static_bytes,
  checks: ['manifest SHA-256', 'local PDF/font/renderer assets', 'no training files',
    'subdirectory scope', 'install precache', 'fresh HTTP assets on upgrade',
    'version-scoped cleanup', 'navigation fallback',
    'same-origin GET only', 'private imports excluded', 'network fallback'],
  limitation: 'VM contract tests do not prove real browser service-worker or IndexedDB behavior.',
}, null, 2));
