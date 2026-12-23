'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const {EventEmitter} = require('node:events');
const {createRequire} = require('node:module');

const mainFile = path.resolve(__dirname, '../electron/main.cjs');
const code = fs.readFileSync(mainFile, 'utf8');

async function boot() {
  const state = {windows: [], dialogs: [], answers: [], sandbox: false, flushes: 0, quits: 0};
  const app = new EventEmitter();
  Object.assign(app, {
    isPackaged: true, setName() {}, setAppUserModelId() {},
    getPath: name => path.resolve('/mock', name),
    setPath: (name, value) => { state[name] = value; },
    getVersion: () => require('../package.json').version, enableSandbox: () => { state.sandbox = true; },
    requestSingleInstanceLock: () => true, whenReady: () => Promise.resolve(),
    quit: () => { state.quits++; },
  });
  const ses = new EventEmitter();
  Object.assign(ses, {
    protocol: {handle: (scheme, handler) => { state.protocol = {scheme, handler}; }},
    webRequest: {onBeforeRequest: handler => { state.request = handler; }},
    setPermissionCheckHandler: handler => { state.permissionCheck = handler; },
    setPermissionRequestHandler: handler => { state.permissionRequest = handler; },
    flushStorageData: () => { state.flushes++; },
  });
  class Window extends EventEmitter {
    constructor(options) {
      super(); this.options = options; this.focused = true; this.destroyed = false;
      this.webContents = new EventEmitter();
      Object.assign(this.webContents, {
        session: ses, getURL: () => this.url || '',
        setWindowOpenHandler: handler => { this.openHandler = handler; },
        executeJavaScript: async source => {
          state.executed = source; state.saveCalls = (state.saveCalls || 0) + 1;
          return state.save ? state.save() : true;
        },
      });
      state.windows.push(this);
    }
    setMenuBarVisibility() {}
    isDestroyed() { return this.destroyed; }
    isFocused() { return this.focused; }
    isMinimized() { return false; }
    restore() {}
    show() {}
    focus() { this.focused = true; }
    async loadURL(url) { this.url = url; this.emit('ready-to-show'); }
    close() {
      const event = preventable(); this.emit('close', event);
      if (event.prevented) return;
      if (state.beforeUnloadVeto) {
        const veto = preventable(); this.webContents.emit('will-prevent-unload', veto);
        state.vetoOverridden = veto.prevented;
        if (!veto.prevented) return;
      }
      this.destroyed = true; this.emit('closed');
    }
    destroy() { state.explicitDestroys = (state.explicitDestroys || 0) + 1; this.destroyed = true; this.emit('closed'); }
  }
  const electron = {
    app, BrowserWindow: Window, session: {fromPartition: name => { state.partition = name; return ses; }},
    protocol: {registerSchemesAsPrivileged: value => { state.schemes = value; }},
    Menu: {buildFromTemplate: value => value, setApplicationMenu: menu => { state.menu = menu; }},
    dialog: {
      showMessageBox: async (_window, details) => {
        state.dialogs.push(details);
        return {response: state.answers.shift() || 0};
      },
      showErrorBox: (...details) => { state.startError = details; },
    },
  };
  const baseRequire = createRequire(mainFile);
  vm.runInNewContext(code, {
    require: name => name === 'electron' ? electron : baseRequire(name),
    __dirname: path.dirname(mainFile), process: {resourcesPath: '/mock/resources'},
    setTimeout, clearTimeout,
  }, {filename: mainFile});
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(state.startError, undefined);
  return {...state, state, ses, app, window: state.windows[0]};
}

function preventable(extra = {}) {
  return {...extra, prevented: false, preventDefault() { this.prevented = true; }};
}

test('production main installs local protocol and sandbox before creating the window', async () => {
  const {state, window} = await boot();
  assert.equal(state.sandbox, true);
  assert.equal(state.schemes[0].scheme, 'qingjian');
  assert.equal(state.schemes[0].privileges.secure, true);
  assert.equal(state.schemes[0].privileges.allowServiceWorkers, false);
  assert.equal(state.partition, 'persist:qingjian-desktop-v1');
  assert.match(state.userData, /QingjianNotes$/);
  assert.equal(window.options.webPreferences.nodeIntegration, false);
  assert.equal(window.options.webPreferences.sandbox, true);
  assert.equal(window.url, 'qingjian://app/');
  let blocked;
  state.request({url: 'https://external.test/tracker'}, value => { blocked = value.cancel; });
  assert.equal(blocked, true);
  state.request({url: 'qingjian://app/main.dart.js'}, value => { blocked = value.cancel; });
  assert.equal(blocked, false);
});

test('the actual event handlers block external/subframe navigation, webviews, and popups', async () => {
  const {window} = await boot();
  for (const [name, details] of [
    ['will-navigate', {url: 'https://example.test/'}],
    ['will-navigate', {url: 'qingjian://app/evil.html'}],
    ['will-frame-navigate', {url: 'qingjian://app/', isMainFrame: false}],
    ['will-frame-navigate', {url: 'file:///outside', isMainFrame: true}],
    ['will-attach-webview', {}], ['will-redirect', {}],
  ]) {
    const event = preventable(details); window.webContents.emit(name, event);
    assert.equal(event.prevented, true, name);
  }
  assert.equal(window.openHandler({url: 'https://example.test/'}).action, 'deny');
});

test('clipboard read is explicit, one request at a time, focused local main frame only', async () => {
  const {state, window} = await boot();
  const details = {requestingUrl: 'qingjian://app/', isMainFrame: true};
  assert.equal(state.permissionCheck(window.webContents, 'clipboard-read', '', details), false);
  assert.equal(state.permissionCheck(window.webContents, 'clipboard-sanitized-write', '', details), true);
  state.answers.push(1);
  let allowed;
  await state.permissionRequest(window.webContents, 'clipboard-read', result => { allowed = result; }, details);
  assert.equal(allowed, true);
  assert.equal(state.dialogs.length, 1);
  window.focused = false;
  await state.permissionRequest(window.webContents, 'clipboard-read', result => { allowed = result; }, details);
  assert.equal(allowed, false);
  window.focused = true;
  await state.permissionRequest(window.webContents, 'clipboard-read', result => { allowed = result; }, {...details, isMainFrame: false});
  assert.equal(allowed, false);
  await state.permissionRequest(window.webContents, 'camera', result => { allowed = result; }, details);
  assert.equal(allowed, false);
  assert.equal(state.dialogs.length, 1);
  state.answers.push(1);
  const pending = state.permissionRequest(window.webContents, 'clipboard-read', result => { allowed = result; }, details);
  window.destroy();
  await pending;
  assert.equal(allowed, false, 'A dialog result arriving after window destruction must reject with a boolean');
});

test('local export downloads use Save As while external downloads are cancelled', async () => {
  const {ses, window} = await boot();
  const item = new EventEmitter();
  Object.assign(item, {
    getURL: () => 'blob:qingjian://app/123', getFilename: () => '../../note.pdf',
    setSaveDialogOptions: options => { item.saveOptions = options; },
  });
  const event = preventable(); ses.emit('will-download', event, item, window.webContents);
  assert.equal(event.prevented, false);
  assert.equal(path.basename(item.saveOptions.defaultPath), 'note.pdf');
  item.getURL = () => 'https://external.test/evil.exe';
  const blocked = preventable(); ses.emit('will-download', blocked, item, window.webContents);
  assert.equal(blocked.prevented, true);
});

test('close waits for the real page bridge and flushes storage only after success', async () => {
  const {state, window} = await boot();
  let resolve;
  state.save = () => new Promise(done => { resolve = done; });
  const first = preventable();
  const pending = window.listeners('close')[0](first);
  assert.equal(first.prevented, true);
  assert.equal(window.destroyed, false);
  const duplicate = preventable();
  await window.listeners('close')[0](duplicate);
  assert.equal(duplicate.prevented, true);
  assert.equal(state.saveCalls, 1);
  resolve(true);
  await pending;
  assert.equal(window.destroyed, true);
  assert.equal(state.flushes, 1);
  assert.match(state.executed, /qingjianFlushBeforeClose/);
  assert.equal(state.dialogs.length, 0);
  assert.equal(state.explicitDestroys, undefined);
});

test('failed save keeps the window open unless the user explicitly chooses force quit', async () => {
  const {state, window} = await boot();
  state.save = () => Promise.reject(new Error('disk full'));
  state.beforeUnloadVeto = true;
  await window.listeners('close')[0](preventable());
  assert.equal(window.destroyed, false);
  assert.equal(state.flushes, 0);
  assert.equal(state.explicitDestroys, undefined);
  assert.equal(state.dialogs[0].defaultId, 0);
  state.answers.push(1);
  await window.listeners('close')[0](preventable());
  assert.equal(window.destroyed, true);
  assert.equal(state.flushes, 1);
  assert.equal(state.explicitDestroys, 1);
});

test('a page unload veto after a successful flush requires a fresh bridge call on the next close', async () => {
  const {state, window} = await boot();
  state.beforeUnloadVeto = true;
  state.save = () => true;
  await window.listeners('close')[0](preventable());
  assert.equal(window.destroyed, false);
  assert.equal(state.vetoOverridden, false);
  assert.equal(state.saveCalls, 1);
  state.save = () => false;
  const second = preventable();
  await window.listeners('close')[0](second);
  assert.equal(second.prevented, true);
  assert.equal(state.saveCalls, 2);
  assert.equal(window.destroyed, false);
  assert.equal(state.dialogs.length, 1);
  assert.equal(state.explicitDestroys, undefined);
});
