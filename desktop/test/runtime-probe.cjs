'use strict';
// Optional real Electron probe. Run with the regular Chromium sandbox enabled.
// Uses an isolated test profile; it cannot read the user's notes.
const fs = require('node:fs');
const path = require('node:path');
const {app, BrowserWindow} = require('electron');
const evidence = path.resolve(__dirname, '../evidence');
const profile = path.join(evidence, 'runtime-profile');
fs.mkdirSync(profile, {recursive: true});
app.setPath('appData', profile);
const report = {platform: process.platform, electron: process.versions.electron,
  phase: process.env.QINGJIAN_PROBE_PHASE || 'write', events: []};
app.on('web-contents-created', (_event, contents) => {
  contents.on('console-message', details => {
    if (report.events.length < 100) report.events.push({type: 'console', level: details.level, message: details.message});
  });
  contents.on('did-fail-load', (_event, code, description) => report.events.push({type: 'load-error', code, description}));
});
require('../electron/main.cjs');
app.whenReady().then(async () => {
  const started = Date.now();
  try {
    let window;
    while (!(window = BrowserWindow.getAllWindows()[0])) await new Promise(resolve => setTimeout(resolve, 50));
    while (window.webContents.isLoading()) await new Promise(resolve => setTimeout(resolve, 50));
    report.web = await window.webContents.executeJavaScript(`(async () => {
      const value = {url: location.href, secure: isSecureContext, isolated: crossOriginIsolated,
        requireType: typeof window.require, processType: typeof window.process,
        bridge: typeof window.qingjianFlushBeforeClose, clipboard: typeof navigator.clipboard?.read};
      const db = await new Promise((resolve, reject) => {
        const request = indexedDB.open('qingjian-desktop-runtime-probe', 1);
        request.onupgradeneeded = () => request.result.createObjectStore('probe');
        request.onsuccess = () => resolve(request.result); request.onerror = () => reject(request.error);
      });
      value.previous = await new Promise((resolve, reject) => {
        const tx = db.transaction('probe', 'readonly'); const request = tx.objectStore('probe').get('marker');
        request.onsuccess = () => resolve(request.result || null); request.onerror = () => reject(request.error);
      });
      await new Promise((resolve, reject) => {
        const tx = db.transaction('probe', 'readwrite'); tx.objectStore('probe').put('saved-on-disk', 'marker');
        tx.oncomplete = resolve; tx.onabort = () => reject(tx.error);
      });
      db.close();
      const resource = await fetch('canvaskit/canvaskit.wasm');
      value.wasmStatus = resource.status; value.wasmType = resource.headers.get('content-type');
      return value;
    })()`);
    while (Date.now() - started < 45000) {
      const ready = await window.webContents.executeJavaScript("Boolean(document.querySelector('flt-glass-pane'))");
      if (ready) { report.flutterStarted = true; break; }
      await new Promise(resolve => setTimeout(resolve, 100));
    }
    report.elapsedMs = Date.now() - started;
    report.passed = report.web.secure && report.web.requireType === 'undefined' &&
      report.web.processType === 'undefined' && report.web.wasmStatus === 200 && report.flutterStarted &&
      (report.phase !== 'read' || report.web.previous === 'saved-on-disk');
    if (report.flutterStarted) {
      const screenshot = await window.webContents.capturePage();
      fs.writeFileSync(path.join(evidence, `linux-runtime-${report.phase}.png`), screenshot.toPNG());
    }
    window.webContents.session.flushStorageData();
  } catch (error) { report.error = String(error.stack || error); report.passed = false; }
  fs.writeFileSync(path.join(evidence, `linux-runtime-${report.phase}.json`), `${JSON.stringify(report, null, 2)}\n`);
  app.exit(report.passed ? 0 : 1);
});
