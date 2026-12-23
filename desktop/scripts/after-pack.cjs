'use strict';
const fs = require('node:fs/promises');
const path = require('node:path');

// Only a compile-time payload manifest is generated. No Windows executable is
// run on the build machine and no installer dependency is modified.
function escapeNSIS(value) {
  if (/[\r\n\0]/.test(value)) throw new Error('Unsupported filename in installer payload');
  return value.replace(/\$/g, '$$$$').replace(/"/g, '$\\"');
}

async function entries(root, relative = '') {
  const files = [], directories = [];
  for (const entry of await fs.readdir(path.join(root, relative), {withFileTypes: true})) {
    const name = path.join(relative, entry.name);
    if (entry.isSymbolicLink()) throw new Error('Installer payload must not contain symlinks');
    if (entry.isDirectory()) {
      directories.push(name);
      const children = await entries(root, name);
      files.push(...children.files); directories.push(...children.directories);
    } else if (entry.isFile()) files.push(name);
    else throw new Error(`Unsupported payload: ${name}`);
  }
  return {files: files.sort(), directories: directories.sort((a, b) => b.length - a.length)};
}

module.exports = async context => {
  if (context.electronPlatformName !== 'win32') return;
  const metadata = JSON.parse(await fs.readFile(path.join(context.appOutDir, 'resources', 'web', 'desktop-build.json'), 'utf8'));
  if (!metadata.releaseReady && process.env.QINGJIAN_DEVELOPMENT_PACKAGE !== '1') {
    throw new Error('Refusing to package a stale Web build. Run prepare:web with the current release build.');
  }
  const {files, directories} = await entries(context.appOutDir);
  const windowsPath = value => escapeNSIS(value.split(path.sep).join('\\'));
  const generated = [
    '; Generated from the actual packaged payload by after-pack.cjs.',
    '!macro installQingjianFiles',
    '  SetOutPath "$INSTDIR"',
    `  File /r "${escapeNSIS(context.appOutDir)}/*"`,
    '!macroend',
    '!macro uninstallQingjianFiles',
    ...files.map(file => `  Delete "$INSTDIR\\${windowsPath(file)}"`),
    ...directories.map(dir => `  RMDir "$INSTDIR\\${windowsPath(dir)}"`),
    '!macroend', '',
  ].join('\n');
  const cache = path.join(context.packager.projectDir, '.cache');
  await fs.mkdir(cache, {recursive: true});
  await fs.writeFile(path.join(cache, 'installer-payload.nsh'), generated);
};
