import fs from 'node:fs/promises';
import path from 'node:path';
import {spawn} from 'node:child_process';
import {createRequire} from 'node:module';
import {desktopRoot} from './prepare-web.mjs';

const require = createRequire(import.meta.url);
const environment = {...process.env};
const quote = value => `'${value.replaceAll("'", "'\\''")}'`;

async function run(command, args, env = environment) {
  await new Promise((resolve, reject) => {
    const child = spawn(command, args, {cwd: desktopRoot, env, stdio: 'inherit'});
    child.on('error', reject);
    child.on('exit', (code, signal) => code === 0 ? resolve() : reject(new Error(`${path.basename(command)} failed (${signal || code})`)));
  });
}

if (process.platform === 'linux') {
  let missingTemporaryDirectory = false;
  try { await fs.stat('/tmp'); }
  catch (error) {
    if (error.code !== 'ENOENT') throw error;
    missingTemporaryDirectory = true;
  }
  if (missingTemporaryDirectory) {
    if (environment.ELECTRON_BUILDER_NSIS_DIR) {
      throw new Error('/tmp is missing and an external NSIS override is set; select one explicit build tool configuration.');
    }
    const {getMakeNsisPath, getNsisElevatePath} = require('app-builder-lib/out/toolsets/windows.js');
    const original = await getMakeNsisPath();
    const adapter = path.join(desktopRoot, '.cache', 'nsis-tmp-adapter');
    const temporary = path.join(desktopRoot, '.cache', 'tmp');
    await fs.mkdir(adapter, {recursive: true});
    await fs.mkdir(temporary, {recursive: true});
    // electron-builder also resolves this unmodified upstream resource through
    // the tool-directory override for its portable target. It is never run by
    // the build adapter and is unrelated to the tmpfile compatibility library.
    await fs.copyFile(await getNsisElevatePath(), path.join(adapter, 'elevate.exe'));
    const library = path.join(adapter, 'libnsis-tmpfile.so');
    await run(environment.CC || 'cc', ['-shared', '-fPIC', '-O2', '-Wall', '-Wextra', '-Werror',
      path.join(desktopRoot, 'scripts', 'nsis-tmpfile.c'), '-o', library]);
    // Only this compiler entrypoint sees LD_PRELOAD. npm, node, archive tools,
    // the renderer and every release artifact keep their ordinary environment.
    const lines = ['#!/bin/sh', 'set -eu',
      `export QINGJIAN_BUILD_TMPDIR=${quote(temporary)}`,
      `export LD_PRELOAD=${quote(library)}`,
      ...Object.entries(original.env || {}).map(([name, value]) => `export ${name}=${quote(value)}`),
      `exec ${quote(original.path)} "$@"`, ''];
    await fs.writeFile(path.join(adapter, 'makensis'), lines.join('\n'), {mode: 0o755});
    environment.ELECTRON_BUILDER_NSIS_DIR = adapter;
    await fs.mkdir(path.join(desktopRoot, 'evidence'), {recursive: true});
    await fs.writeFile(path.join(desktopRoot, 'evidence', 'nsis-temporary-directory.json'), JSON.stringify({
      reason: '/tmp is absent (ENOENT); libc tmpfile ignores TMPDIR',
      compiler: original.path, temporaryDirectory: temporary, compilerOnly: true,
      sandboxOrPermissionsChanged: false, packagedIntoWindows: false,
    }, null, 2) + '\n');
    console.log('NSIS: /tmp is absent; compiler-only temporary files use desktop/.cache/tmp.');
  }
}

const argumentsFromUser = process.argv.slice(2);
let targets = ['--win', 'nsis', 'portable'];
if (argumentsFromUser.length === 1 && argumentsFromUser[0] === '--portable-from-unpacked') {
  // Rebuild only the portable launcher after a launcher-only setting change.
  // The existing application bytes stay untouched and check-artifacts still
  // verifies both deliverables against them after this operation.
  targets = ['--win', 'portable', '--prepackaged', path.resolve(desktopRoot, '..', 'build', 'windows-desktop', 'win-unpacked')];
} else if (argumentsFromUser.length) {
  throw new Error('Supported optional argument: --portable-from-unpacked');
}
await run(process.execPath, [require.resolve('electron-builder/cli.js'),
  ...targets, '--x64', '--publish', 'never']);
