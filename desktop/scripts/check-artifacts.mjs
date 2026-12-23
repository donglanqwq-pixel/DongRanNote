import fs from 'node:fs/promises';
import {createReadStream} from 'node:fs';
import {createHash} from 'node:crypto';
import path from 'node:path';
import {createRequire} from 'node:module';
import {spawn} from 'node:child_process';
import {desktopRoot, listFiles, sha256} from './prepare-web.mjs';

const require = createRequire(import.meta.url);
const asar = require('@electron/asar');
const {getPath7za} = require('app-builder-lib/out/toolsets/7zip.js');
const pkg = JSON.parse(await fs.readFile(path.join(desktopRoot, 'package.json'), 'utf8'));
const output = path.resolve(desktopRoot, '..', 'build', 'windows-desktop');
const allowDevelopment = process.argv.includes('--allow-development');
const web = path.join(output, 'win-unpacked', 'resources', 'web');
const metadata = JSON.parse(await fs.readFile(path.join(web, 'desktop-build.json'), 'utf8'));
if (metadata.packageVersion !== pkg.version) throw new Error('Packaged version is stale.');
if (!metadata.releaseReady && !allowDevelopment) throw new Error('Packaged Web is not ready for release.');

function inspectPE(data) {
  if (data.toString('ascii', 0, 2) !== 'MZ') throw new Error('Not a DOS/PE executable');
  const pe = data.readUInt32LE(0x3c);
  if (pe < 64 || pe + 24 >= data.length || data.toString('ascii', pe, pe + 4) !== 'PE\0\0') {
    throw new Error('Invalid PE header');
  }
  const optional = pe + 24;
  const magic = data.readUInt16LE(optional);
  const directory = optional + (magic === 0x20b ? 112 : 96);
  return {machine: `0x${data.readUInt16LE(pe + 4).toString(16)}`,
    format: magic === 0x20b ? 'PE32+' : 'PE32',
    hasCertificateTable: data.readUInt32LE(directory + 32) !== 0};
}

async function fileDigest(filename) {
  const hash = createHash('sha256');
  for await (const chunk of createReadStream(filename)) hash.update(chunk);
  return hash.digest('hex');
}

async function inspectExecutable(filename) {
  const handle = await fs.open(filename, 'r');
  try {
    const bytes = Buffer.alloc(8192);
    await handle.read(bytes, 0, bytes.length, 0);
    return inspectPE(bytes);
  } finally { await handle.close(); }
}

async function extract(archivePath, destination) {
  const archiver = await getPath7za();
  await fs.mkdir(destination, {recursive: true});
  await new Promise((resolve, reject) => {
    const child = spawn(archiver, ['x', archivePath, `-o${destination}`, '-y', '-bsp0'], {stdio: ['ignore', 'pipe', 'pipe']});
    let outputText = '';
    child.stdout.on('data', chunk => { outputText = (outputText + chunk).slice(-8000); });
    child.stderr.on('data', chunk => { outputText = (outputText + chunk).slice(-8000); });
    child.on('error', reject);
    child.on('exit', code => code === 0 ? resolve() : reject(new Error(`Installer extraction failed (${code}): ${outputText}`)));
  });
}

const archive = path.join(output, 'win-unpacked', 'resources', 'app.asar');
const entries = asar.listPackage(archive);
for (const file of ['main.cjs', 'policy.cjs', 'assets.cjs']) {
  if (!entries.includes(`/electron/${file}`)) throw new Error(`Missing main-process module: ${file}`);
  const source = await fs.readFile(path.join(desktopRoot, 'electron', file));
  if (sha256(asar.extractFile(archive, `electron/${file}`)) !== sha256(source)) {
    throw new Error(`Packaged main-process module changed: ${file}`);
  }
}
const packagedPackage = JSON.parse(asar.extractFile(archive, 'package.json'));
if (packagedPackage.version !== pkg.version) throw new Error('ASAR version mismatch');
if (entries.some(entry => entry.includes('/node_modules/') || entry.includes('/test/'))) {
  throw new Error('Development dependencies or tests leaked into the application archive');
}

const actualFiles = (await listFiles(web)).filter(file => file !== 'desktop-build.json');
if (actualFiles.length !== metadata.fileCount) throw new Error('Web payload file count mismatch');
for (const file of actualFiles) {
  const digest = sha256(await fs.readFile(path.join(web, file)));
  if (metadata.sha256[file] !== digest) throw new Error(`Web asset digest mismatch: ${file}`);
}
const staged = JSON.parse(await fs.readFile(path.join(desktopRoot, 'web', 'desktop-build.json'), 'utf8'));
if (metadata.contentDigest !== staged.contentDigest) throw new Error('Output contains an older staged Web bundle');
const runtime = await inspectExecutable(path.join(output, 'win-unpacked', `${pkg.build.win.executableName}.exe`));
if (runtime.machine !== '0x8664') throw new Error('The application payload must be x64');

const unpacked = path.join(output, 'win-unpacked');
const payloadHashes = {};
for (const file of await listFiles(unpacked)) payloadHashes[file] = await fileDigest(path.join(unpacked, file));

const artifacts = [];
for (const kind of ['setup', 'portable']) {
  const filename = `DongRanNote-${pkg.version}-windows-x64-${kind}.exe`;
  const artifactPath = path.join(output, filename);
  const stat = await fs.stat(artifactPath);
  if (stat.size < 10 * 1024 * 1024) throw new Error(`Suspiciously small installer: ${filename}`);
  const extracted = path.join(desktopRoot, '.cache', 'artifact-extraction', kind);
  await fs.rm(extracted, {recursive: true, force: true});
  await extract(artifactPath, extracted);
  let payloadRoot = extracted;
  if (kind === 'portable') {
    const nested = (await listFiles(extracted)).filter(file => file.endsWith('.7z'));
    if (nested.length !== 1) throw new Error('Expected exactly one embedded portable payload archive');
    payloadRoot = path.join(extracted, 'verified-payload');
    await extract(path.join(extracted, nested[0]), payloadRoot);
  }
  for (const [file, hash] of Object.entries(payloadHashes)) {
    // The standard portable target appends its upstream elevation helper only
    // after the custom per-user installer has finished. Our setup explicitly
    // disables that unused helper; the portable copy is still byte-verified.
    if (kind === 'setup' && file === 'resources/elevate.exe') continue;
    if (await fileDigest(path.join(payloadRoot, file)) !== hash) throw new Error(`${kind} EXE payload differs from win-unpacked: ${file}`);
  }
  artifacts.push({filename, bytes: stat.size, sha256: await fileDigest(artifactPath),
    ...await inspectExecutable(artifactPath), verifiedEmbeddedFiles: Object.keys(payloadHashes).filter(file => kind !== 'setup' || file !== 'resources/elevate.exe').length});
  await fs.rm(extracted, {recursive: true, force: true});
}
const report = {
  version: pkg.version, buildPlatform: process.platform, buildArchitecture: process.arch,
  verifiedAt: new Date().toISOString(), electron: pkg.devDependencies.electron,
  electronBuilder: pkg.devDependencies['electron-builder'], releaseReady: metadata.releaseReady,
  webVersion: metadata.webVersion, webContentDigest: metadata.contentDigest,
  sourceProvenanceSHA256: metadata.sourceProvenanceSHA256, mainDartSHA256: metadata.mainDartSHA256,
  verifiedWebFiles: actualFiles.length, applicationPE: runtime, artifacts,
  validationScope: 'PE headers, ASAR modules, all Web digests, and every application payload file extracted from both EXEs; no Windows execution',
  windowsRuntimeTested: false,
};
await fs.writeFile(path.join(output, 'artifact-verification.json'), `${JSON.stringify(report, null, 2)}\n`);
await fs.writeFile(path.join(output, 'SHA256SUMS.txt'), artifacts.map(item => `${item.sha256}  ${item.filename}`).join('\n') + '\n');
await fs.writeFile(path.join(desktopRoot, 'evidence', 'artifact-verification.json'), `${JSON.stringify(report, null, 2)}\n`);
console.log(JSON.stringify(report, null, 2));
