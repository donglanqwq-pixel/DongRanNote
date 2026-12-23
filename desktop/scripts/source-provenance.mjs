import fs from 'node:fs/promises';
import path from 'node:path';
import {createHash} from 'node:crypto';

// Keep the input set and canonical encoding in sync with
// tool/web_provenance.py. Verification is read-only and requires only Node,
// including on a Windows packaging machine without a Python installation.
const fixedInputs = [
  'pubspec.yaml', 'pubspec.lock',
  'tool/build_web.sh', 'tool/offline_cache.py', 'tool/web_provenance.py',
];
const sourceDirectories = ['lib', 'assets', 'web'];
const digest = value => createHash('sha256').update(value).digest('hex');

function compareCodePoints(left, right) {
  const a = Array.from(left), b = Array.from(right);
  for (let i = 0; i < Math.min(a.length, b.length); i++) {
    const difference = a[i].codePointAt(0) - b[i].codePointAt(0);
    if (difference) return difference;
  }
  return a.length - b.length;
}

// Python json.dumps defaults to ensure_ascii=True, and sort_keys orders Unicode
// code points. JS's default UTF-16 sort/JSON encoding differs for some names.
function asciiJson(value) {
  return JSON.stringify(value).replace(/[\u007f-\uffff]/g,
    character => '\\u' + character.charCodeAt(0).toString(16).padStart(4, '0'));
}

export function sourceDigest(inputs) {
  const canonical = '{' + Object.keys(inputs).sort(compareCodePoints)
    .map(name => asciiJson(name) + ':' + asciiJson(inputs[name])).join(',') + '}';
  return digest(canonical);
}

async function inputNames(root) {
  const files = [...fixedInputs];
  async function walk(relative) {
    for (const entry of await fs.readdir(path.join(root, relative), {withFileTypes: true})) {
      const name = path.posix.join(relative, entry.name);
      if (entry.isSymbolicLink()) throw new Error('Source provenance cannot verify a symbolic link: ' + name);
      if (entry.isDirectory()) await walk(name);
      else if (entry.isFile()) files.push(name);
      else throw new Error('Unsupported source provenance entry: ' + name);
    }
  }
  for (const directory of sourceDirectories) await walk(directory);
  return files.sort(compareCodePoints);
}

export async function verifySourceProvenance(projectRoot, provenance) {
  const inputs = provenance.inputs;
  if (!inputs || typeof inputs !== 'object' || Array.isArray(inputs) ||
      typeof provenance.source_sha256 !== 'string' || !/^[a-f0-9]{64}$/.test(provenance.source_sha256) ||
      Object.values(inputs).some(value => typeof value !== 'string' || !/^[a-f0-9]{64}$/.test(value))) {
    throw new Error('Web provenance is missing valid source inputs or source_sha256.');
  }
  const actualNames = await inputNames(projectRoot);
  const expectedNames = Object.keys(inputs).sort(compareCodePoints);
  if (actualNames.length !== expectedNames.length ||
      actualNames.some((name, index) => name !== expectedNames[index])) {
    const actual = new Set(actualNames), expected = new Set(expectedNames);
    const added = actualNames.filter(name => !expected.has(name));
    const missing = expectedNames.filter(name => !actual.has(name));
    throw new Error('Web provenance input set differs from current source; rebuild Web. ' +
      JSON.stringify({added, missing}));
  }
  const current = Object.create(null);
  for (const name of actualNames) {
    const filename = path.join(projectRoot, ...name.split('/'));
    const stat = await fs.lstat(filename);
    if (!stat.isFile() || stat.isSymbolicLink()) throw new Error('Source input is not a regular file: ' + name);
    current[name] = digest(await fs.readFile(filename));
    if (current[name] !== inputs[name]) {
      throw new Error('Web provenance source content changed: ' + name + '; rebuild Web.');
    }
  }
  if (sourceDigest(current) !== provenance.source_sha256) {
    throw new Error('Web provenance source_sha256 does not match its source inputs.');
  }
  return {sourceSHA256: provenance.source_sha256, inputCount: actualNames.length};
}
