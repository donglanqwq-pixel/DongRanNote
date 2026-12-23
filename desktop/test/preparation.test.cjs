'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs/promises');
const path = require('node:path');
const packageVersion = require('../package.json').version;

async function fixture(t, {bridge = true, corrupt = false, version = packageVersion, provenance = true, provenanceVersion} = {}) {
  const {sha256} = await import('../scripts/prepare-web.mjs');
  const base = path.resolve(__dirname, '../.cache/tmp');
  await fs.mkdir(base, {recursive: true});
  const dir = await fs.mkdtemp(path.join(base, 'web-'));
  t.after(() => fs.rm(dir, {recursive: true, force: true}));
  const source = path.join(dir, 'source');
  const projectRoot = path.join(dir, 'project');
  const sourceData = {
    'pubspec.yaml': 'name: synthetic\nversion: ' + packageVersion + '+2\n',
    'pubspec.lock': '# synthetic dependency lock\n',
    'lib/main.dart': 'void main() {}\n',
    'assets/source-font.txt': 'synthetic source font',
    'web/index.html': '<!doctype html><title>Source</title>',
    'tool/build_web.sh': '#!/bin/sh\n',
    'tool/offline_cache.py': '# synthetic offline generator\n',
    'tool/web_provenance.py': '# synthetic provenance generator\n',
  };
  const inputs = {};
  // This ASCII-only fixture generates its proof independently of the verifier.
  // A separate Python-produced golden value covers non-ASCII canonicalization.
  for (const name of Object.keys(sourceData).sort()) {
    await fs.mkdir(path.dirname(path.join(projectRoot, name)), {recursive: true});
    await fs.writeFile(path.join(projectRoot, name), sourceData[name]);
    inputs[name] = sha256(sourceData[name]);
  }
  const buildProvenance = {
    schema_version: 1,
    application_version: provenanceVersion || version + '+2',
    inputs,
    source_sha256: sha256(JSON.stringify(inputs)),
  };
  const hashes = {};
  const data = {
    'index.html': '<!doctype html>',
    'main.dart.js': bridge ? 'window.qingjianFlushBeforeClose=async()=>true;' : 'console.log("old");',
    'flutter_bootstrap.js': '// synthetic build fixture',
    'canvaskit/canvaskit.wasm': 'synthetic wasm fixture',
    'assets/packages/pdfrx/assets/pdfium.wasm': 'synthetic pdf fixture',
    'assets/assets/fonts/NotoSansSC-Regular.ttf': 'synthetic font fixture',
    'version.json': JSON.stringify({version, build_number: '2'}),
    ...(provenance ? {'build-provenance.json': JSON.stringify(buildProvenance)} : {}),
  };
  for (const [file, content] of Object.entries(data)) {
    await fs.mkdir(path.dirname(path.join(source, file)), {recursive: true});
    await fs.writeFile(path.join(source, file), content);
    hashes[file] = sha256(content);
  }
  if (corrupt) hashes['main.dart.js'] = 'bad';
  await fs.writeFile(path.join(source, 'offline-manifest.json'), JSON.stringify({version: 'synthetic', sha256: hashes}));
  return {source, target: path.join(dir, 'staged'), projectRoot, buildProvenance};
}

async function replaceProof(source, proof) {
  const {sha256} = await import('../scripts/prepare-web.mjs');
  const serialized = JSON.stringify(proof);
  await fs.writeFile(path.join(source, 'build-provenance.json'), serialized);
  const manifestPath = path.join(source, 'offline-manifest.json');
  const manifest = JSON.parse(await fs.readFile(manifestPath));
  manifest.sha256['build-provenance.json'] = sha256(serialized);
  await fs.writeFile(manifestPath, JSON.stringify(manifest));
}

test('release staging verifies manifest bytes, version, save bridge, and current source', async t => {
  const {prepareWeb} = await import('../scripts/prepare-web.mjs');
  const {source, target, projectRoot, buildProvenance} = await fixture(t);
  const result = await prepareWeb(source, {target, projectRoot});
  assert.equal(result.releaseReady, true);
  assert.equal(result.verifiedSourceSHA256, buildProvenance.source_sha256);
  assert.equal(result.fileCount, 9);
  const stored = JSON.parse(await fs.readFile(path.join(target, 'desktop-build.json')));
  assert.equal(stored.contentDigest, result.contentDigest);
  assert.equal(await fs.readFile(path.join(target, 'main.dart.js'), 'utf8'), 'window.qingjianFlushBeforeClose=async()=>true;');
});

test('release staging refuses a stale bridge, mismatched version/provenance, and corrupt offline manifest', async t => {
  const {prepareWeb} = await import('../scripts/prepare-web.mjs');
  for (const [options, message] of [
    [{bridge: false}, /missing qingjianFlushBeforeClose/],
    [{version: '0.1.0'}, /Version mismatch/],
    [{corrupt: true}, /Offline manifest mismatch/],
    [{provenance: false}, /missing build-provenance/],
    [{provenanceVersion: packageVersion + '+1'}, /provenance schema or application version/],
  ]) {
    const {source, target, projectRoot} = await fixture(t, options);
    await assert.rejects(prepareWeb(source, {target, projectRoot}), message);
    await assert.rejects(fs.stat(target), {code: 'ENOENT'});
  }
});

test('development staging marks a stale bundle as not release ready', async t => {
  const {prepareWeb} = await import('../scripts/prepare-web.mjs');
  const {source, target, projectRoot} = await fixture(t, {bridge: false, version: '0.1.0'});
  assert.equal((await prepareWeb(source, {target, projectRoot, allowMissingCloseBridge: true})).releaseReady, false);
});

test('the same application version cannot hide changed source or replace prior good staging', async t => {
  const {prepareWeb} = await import('../scripts/prepare-web.mjs');
  const {source, target, projectRoot} = await fixture(t);
  await prepareWeb(source, {target, projectRoot});
  const previous = await fs.readFile(path.join(target, 'desktop-build.json'), 'utf8');
  await fs.appendFile(path.join(projectRoot, 'lib/main.dart'), '// changed with no version bump\n');
  await assert.rejects(prepareWeb(source, {target, projectRoot}), /source content changed: lib\/main.dart/);
  assert.equal(await fs.readFile(path.join(target, 'desktop-build.json'), 'utf8'), previous);
  await assert.rejects(fs.stat(target + '.staging'), {code: 'ENOENT'});
});

test('release staging rejects a newly added source input absent from the proof', async t => {
  const {prepareWeb} = await import('../scripts/prepare-web.mjs');
  const {source, target, projectRoot} = await fixture(t);
  await fs.writeFile(path.join(projectRoot, 'lib/new_feature.dart'), 'class NewFeature {}\n');
  await assert.rejects(prepareWeb(source, {target, projectRoot}), /input set differs.*new_feature.dart/);
  await assert.rejects(fs.stat(target), {code: 'ENOENT'});
});

test('release staging rejects a deleted source input still present in the proof', async t => {
  const {prepareWeb} = await import('../scripts/prepare-web.mjs');
  const {source, target, projectRoot} = await fixture(t);
  await fs.rm(path.join(projectRoot, 'assets/source-font.txt'));
  await assert.rejects(prepareWeb(source, {target, projectRoot}), /input set differs.*source-font.txt/);
  await assert.rejects(fs.stat(target), {code: 'ENOENT'});
});

test('release staging rejects a forged aggregate even when offline and per-file hashes match', async t => {
  const {prepareWeb} = await import('../scripts/prepare-web.mjs');
  const {source, target, projectRoot, buildProvenance} = await fixture(t);
  await replaceProof(source, {...buildProvenance, source_sha256: '0'.repeat(64)});
  await assert.rejects(prepareWeb(source, {target, projectRoot}), /source_sha256 does not match/);
  await assert.rejects(fs.stat(target), {code: 'ENOENT'});
});

test('a version-only provenance object cannot certify a release', async t => {
  const {prepareWeb} = await import('../scripts/prepare-web.mjs');
  const {source, target, projectRoot, buildProvenance} = await fixture(t);
  await replaceProof(source, {schema_version: 1, application_version: buildProvenance.application_version});
  await assert.rejects(prepareWeb(source, {target, projectRoot}), /missing valid source inputs/);
  await assert.rejects(fs.stat(target), {code: 'ENOENT'});
});

test('explicit development staging is never release ready even for a valid current build', async t => {
  const {prepareWeb} = await import('../scripts/prepare-web.mjs');
  const {source, target, projectRoot} = await fixture(t);
  const result = await prepareWeb(source, {target, projectRoot, allowMissingCloseBridge: true});
  assert.equal(result.releaseReady, false);
  assert.equal(result.verifiedSourceSHA256, null);
  assert.equal(JSON.parse(await fs.readFile(path.join(target, 'desktop-build.json'))).releaseReady, false);
});

test('source digest matches the Python producer for Unicode names and non-BMP ordering', async () => {
  const {sourceDigest} = await import('../scripts/source-provenance.mjs');
  const inputs = {
    'assets/纸张/😀.txt': 'a'.repeat(64),
    'assets/\ue000.txt': 'b'.repeat(64),
    'lib/main.dart': 'c'.repeat(64),
    'assets/😀.txt': 'd'.repeat(64),
  };
  // Generated independently with Python hashlib.sha256(json.dumps(inputs,
  // sort_keys=True, separators=(',', ':')).encode()).hexdigest().
  assert.equal(sourceDigest(inputs), 'cd27a71363112131f66f64e264bee56d446821c1c4c7e6723be7058e5c009d3e');
});
