import fs from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath, pathToFileURL} from 'node:url';
import {createHash} from 'node:crypto';
import {verifySourceProvenance} from './source-provenance.mjs';

export const desktopRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
export const sha256 = data => createHash('sha256').update(data).digest('hex');

export async function listFiles(root, relative = '') {
  const files = [];
  for (const entry of await fs.readdir(path.join(root, relative), {withFileTypes: true})) {
    const next = path.posix.join(relative, entry.name);
    if (entry.isSymbolicLink()) throw new Error(`Symlinks are not packaged: ${next}`);
    if (entry.isDirectory()) files.push(...await listFiles(root, next));
    else if (entry.isFile()) files.push(next);
    else throw new Error(`Unsupported filesystem entry: ${next}`);
  }
  return files.sort();
}

export async function prepareWeb(source, {
  allowMissingCloseBridge = false,
  target = path.join(desktopRoot, 'web'),
  projectRoot = path.resolve(desktopRoot, '..'),
} = {}) {
  source = path.resolve(source);
  target = path.resolve(target);
  if (source === target || source.startsWith(`${target}${path.sep}`) || target.startsWith(`${source}${path.sep}`)) {
    throw new Error('Source and destination must be separate directories.');
  }
  const required = [
    'index.html', 'main.dart.js', 'flutter_bootstrap.js', 'offline-manifest.json',
    'canvaskit/canvaskit.wasm', 'assets/packages/pdfrx/assets/pdfium.wasm',
    'assets/assets/fonts/NotoSansSC-Regular.ttf',
  ];
  for (const file of required) {
    if (!(await fs.stat(path.join(source, file))).isFile()) throw new Error(`Missing Web asset: ${file}`);
  }
  const files = await listFiles(source);
  const hashes = {};
  let bytes = 0;
  for (const file of files) {
    const data = await fs.readFile(path.join(source, file));
    hashes[file] = sha256(data);
    bytes += data.byteLength;
  }
  const offline = JSON.parse(await fs.readFile(path.join(source, 'offline-manifest.json'), 'utf8'));
  for (const [file, hash] of Object.entries(offline.sha256 || {})) {
    if (hashes[file] !== hash) throw new Error(`Offline manifest mismatch: ${file}`);
  }
  if (!Object.keys(offline.sha256 || {}).length) throw new Error('Offline manifest is empty.');
  const compiled = await fs.readFile(path.join(source, 'main.dart.js'), 'utf8');
  const hasCloseBridge = compiled.includes('qingjianFlushBeforeClose');
  if (!allowMissingCloseBridge && !hashes['build-provenance.json']) {
    throw new Error('Web build is missing build-provenance.json. Use tool/build_web.sh for a release build.');
  }
  if (!hasCloseBridge && !allowMissingCloseBridge) {
    throw new Error('Web build is missing qingjianFlushBeforeClose. Build the current application before creating release installers.');
  }
  const pkg = JSON.parse(await fs.readFile(path.join(desktopRoot, 'package.json'), 'utf8'));
  const version = JSON.parse(await fs.readFile(path.join(source, 'version.json'), 'utf8'));
  if (!allowMissingCloseBridge && version.version !== pkg.version) {
    throw new Error(`Version mismatch: Web ${version.version}; desktop ${pkg.version}.`);
  }
  let provenance, sourceVerification;
  if (!allowMissingCloseBridge) {
    provenance = JSON.parse(await fs.readFile(path.join(source, 'build-provenance.json'), 'utf8'));
    if (provenance.schema_version !== 1 || provenance.application_version !== `${version.version}+${version.build_number}`) {
      throw new Error('Web build provenance schema or application version does not match version.json.');
    }
    sourceVerification = await verifySourceProvenance(projectRoot, provenance);
  }
  const metadata = {
    format: 1, packageVersion: pkg.version, webVersion: version.version,
    createdAt: new Date().toISOString(), sourceManifestVersion: offline.version,
    fileCount: files.length, bytes, hasCloseBridge,
    // Development staging can never produce a release-ready label, even when
    // the old bundle happens to have the current version and save bridge.
    releaseReady: !allowMissingCloseBridge,
    verifiedSourceSHA256: sourceVerification?.sourceSHA256 || null,
    sourceProvenanceSHA256: hashes['build-provenance.json'] || null,
    mainDartSHA256: hashes['main.dart.js'],
    contentDigest: sha256(JSON.stringify(hashes)), sha256: hashes,
  };
  const staging = `${target}.staging`;
  await fs.rm(staging, {recursive: true, force: true});
  await fs.mkdir(staging, {recursive: true});
  try {
    for (const file of files) {
      const out = path.join(staging, file);
      await fs.mkdir(path.dirname(out), {recursive: true});
      await fs.copyFile(path.join(source, file), out);
      if (sha256(await fs.readFile(out)) !== hashes[file]) throw new Error(`Web build changed during staging: ${file}`);
    }
    await fs.writeFile(path.join(staging, 'desktop-build.json'), `${JSON.stringify(metadata, null, 2)}\n`);
    // Catch edits made while copying the Web payload before replacing a good
    // previous staging directory. Never rewrite the build's own provenance.
    if (!allowMissingCloseBridge) await verifySourceProvenance(projectRoot, provenance);
    await fs.rm(target, {recursive: true, force: true});
    await fs.rename(staging, target);
  } catch (error) {
    await fs.rm(staging, {recursive: true, force: true});
    throw error;
  }
  return metadata;
}

if (process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href) {
  const args = process.argv.slice(2);
  const allowMissingCloseBridge = args.includes('--allow-missing-close-bridge');
  const source = args.find(arg => !arg.startsWith('--')) || path.join(desktopRoot, '..', 'build', 'web');
  const result = await prepareWeb(source, {allowMissingCloseBridge});
  console.log(JSON.stringify({version: result.packageVersion, files: result.fileCount, bytes: result.bytes,
    digest: result.contentDigest, releaseReady: result.releaseReady}, null, 2));
}
