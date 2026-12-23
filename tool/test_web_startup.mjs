import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const bootstrap = readFileSync(new URL('../web/flutter_bootstrap.js', import.meta.url), 'utf8');
const main = readFileSync(new URL('../lib/main.dart', import.meta.url), 'utf8');
const bridge = readFileSync(new URL('../lib/platform/window_lifecycle_web.dart', import.meta.url), 'utf8');
const stub = readFileSync(new URL('../lib/platform/window_lifecycle_stub.dart', import.meta.url), 'utf8');
const html = readFileSync(new URL('../web/index.html', import.meta.url), 'utf8');
let options;
let removals = 0;
const context = vm.createContext({
  URL,
  console,
  document: {
    baseURI: 'https://example.test/notes/',
    getElementById: () => ({remove: () => removals++}),
  },
  window: {},
  _flutter: {loader: {load: async value => {options = value;}}},
});
vm.runInContext(bootstrap.replace(/\{\{flutter_(?:js|build_config)\}\}/g, ''), context);
await options.onEntrypointLoaded({
  initializeEngine: async () => ({runApp: async () => {}}),
});
assert.equal(removals, 0, 'appRunner completion must not remove HTML loading');
assert.match(main, /await binding\.waitUntilFirstFrameRasterized;\s*(?:markLibraryPhase\('startup\.first_flutter_frame'\);\s*)?removeStartupLoading\(\);/);
assert.match(main, /if \(kIsWeb\)\s*\{\s*try\s*\{\s*await loadWebNoteFonts\(\);/);
assert.match(main, /showStartupLoadingFailure\([\s\S]*?return;[\s\S]*?runApp\(/);
assert.match(main, /NoteStartup\([\s\S]*openRepository: \(\) => LibraryRepository\.openCatalog\(\)/);
assert.doesNotMatch(main, /await LibraryRepository\.open\(/);
assert.match(bridge, /void removeStartupLoading\(\)\s*\{\s*web\.document\.getElementById\('loading'\)\?\.remove\(\);\s*\}/);
assert.match(stub, /void removeStartupLoading\(\)\s*\{\}/);
assert.match(html, /#loading\s*\{[^}]*position:fixed;[^}]*inset:0;[^}]*z-index:[^;]+;[^}]*background:var\(--paper\)/);
assert.match(readFileSync(new URL('../web/app_startup.js', import.meta.url), 'utf8'), /window\.noteUpdates\?\.start\(\)/);
console.log('Web startup first-frame contract passed.');

// The update offer retains its native dialog during exit and can reverse it.
const updates = readFileSync(new URL('../web/app_updates.js', import.meta.url), 'utf8');
const elements = new Map();
const timers = new Map();
const frames = [];
let timerId = 0;
function element(id) {
  const classes = new Set();
  const listeners = new Map();
  return {open: false, hidden: false, inert: false, textContent: '',
    classList: {add: v => classes.add(v), remove: v => classes.delete(v), contains: v => classes.has(v)},
    addEventListener: (type, callback) => listeners.set(type, callback),
    setAttribute() { this.open = true; },
    removeAttribute() { this.open = false; },
    close() { this.open = false; },
    showModal() { this.open = true; this.modal = true; },
    focus() {},
    fire(type) { return listeners.get(type)?.({preventDefault() {}}); },
  };
}
for (const id of ['note-update', 'note-update-title', 'note-update-message',
  'note-update-actions', 'note-update-progress', 'note-update-apply', 'note-update-later']) {
  elements.set(id, element(id));
}
const worker = {postMessage() {}};
const registration = {waiting: worker, update: async () => {}, addEventListener() {}};
const updateWindow = {isSecureContext: true, addEventListener() {}, qingjianFlushBeforeClose: async () => false};
vm.runInNewContext(updates, {
  document: {baseURI: 'https://example.test/', getElementById: id => elements.get(id), addEventListener() {}},
  window: updateWindow,
  navigator: {serviceWorker: {controller: {}, register: async () => registration, addEventListener() {}}},
  URL, console, location: {reload() {}},
  requestAnimationFrame: callback => frames.push(callback),
  setTimeout: (callback, delay) => { const id = ++timerId; timers.set(id, {callback, delay}); return id; },
  clearTimeout: id => timers.delete(id), setInterval() {},
});
await updateWindow.noteUpdates.start();
for (const frame of frames.splice(0)) frame();
const panel = elements.get('note-update');
assert.equal(panel.open, true);
assert.equal(panel.classList.contains('visible'), true);
elements.get('note-update-later').fire('click');
assert.equal(panel.open, true, 'outgoing offer must stay mounted');
assert.equal(panel.inert, true, 'outgoing commands must be disabled');
assert.equal(panel.classList.contains('visible'), false);
assert.equal([...timers.values()][0].delay, 180);
// Applying during dismissal cancels the close timer; a failed save restores the offer.
await elements.get('note-update-apply').fire('click');
for (const frame of frames.splice(0)) frame();
assert.equal(timers.size, 0);
assert.equal(panel.open, true);
assert.equal(panel.inert, false);
assert.equal(elements.get('note-update-title').textContent, '还不能更新');
panel.fire('cancel');
assert.equal(panel.open, true, 'Escape keeps the surface during its exit');
assert.equal(panel.inert, true);
for (const timer of [...timers.values()]) timer.callback();
assert.equal(panel.open, false);
assert.doesNotMatch(html, /prefers-reduced-motion/);
assert.match(html, /--note-glass:#1c1c1e9e/);
assert.match(html, /--note-glass:#2c2e36b8/);
assert.match(html, /:root\[data-note-theme="light"\]/);
assert.match(html, /:root\[data-note-theme="dark"\]/);
assert.match(main, /synchronizeWindowTheme\(Theme\.of\(context\)\.brightness == Brightness\.dark\)/);
console.log('Web update retained exit, reverse, save failure and theme contracts passed.');
