'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');
const {spawnSync} = require('node:child_process');

test('Linux build-only adapter creates private anonymous temporary files inside its selected build directory', async t => {
  if (process.platform !== 'linux') return t.skip('Only the Linux build host can use this compatibility adapter.');
  const root = path.resolve(__dirname, '..');
  const compiler = process.env.CC || 'cc';
  const probe = spawnSync(compiler, ['--version'], {encoding: 'utf8'});
  if (probe.error?.code === 'ENOENT') return t.skip('A C compiler is required only for this optional host adapter.');
  const dir = path.join(root, '.cache', 'adapter-test');
  await fs.mkdir(dir, {recursive: true});
  const library = path.join(dir, 'tmpfile.so');
  const binary = path.join(dir, 'probe');
  for (const args of [
    ['-Wall', '-Wextra', '-Werror', '-shared', '-fPIC', path.join(root, 'scripts/nsis-tmpfile.c'), '-o', library],
    ['-Wall', '-Wextra', '-Werror', path.join(root, 'test/nsis-tmpfile-probe.c'), '-o', binary],
  ]) {
    const result = spawnSync(compiler, args, {encoding: 'utf8'});
    assert.equal(result.status, 0, result.stderr);
  }
  const before = (await fs.readdir(dir)).sort();
  const result = spawnSync(binary, [], {encoding: 'utf8', env: {
    ...process.env, QINGJIAN_BUILD_TMPDIR: dir, LD_PRELOAD: library,
  }});
  assert.equal(result.status, 0, result.stderr || result.stdout);
  assert.match(result.stdout, /read\/write\/seek passed/);
  assert.deepEqual((await fs.readdir(dir)).sort(), before);
});
