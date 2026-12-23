// Exercise the generated Service Worker, not just its source template.
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';

const root = mkdtempSync(join(tmpdir(), 'dongran-offline-paths-'));
try {
  writeFileSync(join(root, 'index.html'), '<html>ok</html>');
  const names = ['字体 文件/笔刷.bin', 'brush #1 50%.png', 'percent%2Fname.svg'];
  // Keep the Unix-only filename case without creating invalid Windows paths.
  if (process.platform !== 'win32') names.push('brush #1? 50%.png');
  const payload = name => Buffer.concat([Buffer.from(name), Buffer.from([13, 10, 26, 255])]);
  for (const name of names) {
    const path = join(root, 'assets', name);
    mkdirSync(join(path, '..'), {recursive: true});
    writeFileSync(path, payload(name));
  }
  const python = process.env.PYTHON_BIN ?? (process.platform === 'win32' ? 'python' : 'python3');
  execFileSync(python, ['tool/offline_cache.py', root], {stdio: 'pipe'});
  const script = readFileSync(join(root, 'app_offline.js'), 'utf8');
  const handlers = {};
  let cachedRequests = [];
  const self = {
    registration: {scope: 'https://notes.example/app/'},
    addEventListener: (type, callback) => { handlers[type] = callback; },
  };
  const caches = {
    open: async () => ({addAll: async requests => { cachedRequests = requests; }}),
    delete: async () => true,
  };
  vm.runInNewContext(script, {self, URL, Request, Set, encodeURIComponent,
    decodeURIComponent, caches});
  let install;
  handlers.install({waitUntil: promise => { install = promise; }});
  await install;

  assert.equal(cachedRequests.length, names.length + 1);
  for (const name of names) {
    const encoded = name.split('/').map(encodeURIComponent).join('/');
    const request = cachedRequests.find(item => item.url.endsWith(encoded));
    assert.ok(request, `missing encoded request for ${name}`);
    const expected = 'sha256-' + createHash('sha256').update(payload(name)).digest('base64');
    assert.equal(request.integrity, expected, `incorrect SRI for ${name}`);
  }
  console.log(`PASS: generated worker caches ${names.length} special-character assets with matching SRI.`);
} finally {
  rmSync(root, {recursive: true, force: true});
}
