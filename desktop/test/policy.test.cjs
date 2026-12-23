'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const path = require('node:path');
const policy = require('../electron/policy.cjs');

test('only the exact local origin is trusted', () => {
  for (const url of ['qingjian://app/', 'qingjian://app/assets/a.js?x=1', 'qingjian://app/#/library']) {
    assert.equal(policy.isTrustedURL(url), true, url);
  }
  for (const url of ['https://app/', 'http://127.0.0.1:80/', 'file:///etc/passwd', 'qingjian://other/',
    'qingjian://app.evil/', 'qingjian://user@app/', 'qingjian://app:80/', 'javascript:alert(1)', null, '']) {
    assert.equal(policy.isTrustedURL(url), false, String(url));
  }
});

test('resource policy rejects external blob origins and active data documents', () => {
  assert.equal(policy.isAllowedResourceURL('blob:qingjian://app/abc'), true);
  assert.equal(policy.isAllowedResourceURL('data:image/png;base64,AA=='), true);
  for (const url of ['https://cdn.example/script.js', 'blob:https://evil.test/id',
    'blob:null/opaque', 'data:text/html,<script>alert(1)</script>', 'data:application/javascript,x']) {
    assert.equal(policy.isAllowedResourceURL(url), false, url);
  }
});

test('download policy permits local export blobs, rejects network/file URLs', () => {
  for (const url of ['blob:qingjian://app/export-id', 'data:application/pdf;base64,AA==', 'qingjian://app/a.pdf']) {
    assert.equal(policy.isAllowedDownloadURL(url), true, url);
  }
  for (const url of ['https://evil.test/export.exe', 'file:///secret', 'blob:https://evil.test/id']) {
    assert.equal(policy.isAllowedDownloadURL(url), false, url);
  }
});

test('asset mapping contains encoded traversal on POSIX and Windows', () => {
  assert.equal(policy.resolveAssetURL('qingjian://app/', '/package/web', path.posix), '/package/web/index.html');
  assert.equal(policy.resolveAssetURL('qingjian://app/a%20b.png?x=1', '/package/web', path.posix), '/package/web/a b.png');
  for (const url of ['qingjian://app/..%2f..%2fsecret', 'qingjian://app/%5c..%5csecret',
    'qingjian://app/%00secret', 'qingjian://app/C%3a/Windows', 'qingjian://app/%E0%A4%A']) {
    assert.equal(policy.resolveAssetURL(url, '/package/web', path.posix), null, url);
    assert.equal(policy.resolveAssetURL(url, 'C:\\package\\web', path.win32), null, url);
  }
  assert.equal(policy.isPathInside('C:\\app\\web', 'D:\\secret', path.win32), false);
  assert.equal(policy.isPathInside('/app/web', '/app/web-other/a', path.posix), false);
});

test('export filenames cannot select a path or Windows reserved device', () => {
  assert.equal(policy.safeDownloadName('../../notes.pdf'), 'notes.pdf');
  assert.equal(policy.safeDownloadName('C:\\secret\\notes.pdf'), 'notes.pdf');
  assert.equal(policy.safeDownloadName('CON.pdf'), '_CON.pdf');
  assert.equal(policy.safeDownloadName('.. '), 'DongRanNote-export');
  assert.equal(policy.safeDownloadName('notes:?.pdf'), 'notes__.pdf');
  assert.ok(!policy.safeDownloadName(`${'a'.repeat(159)}.suffix`).endsWith('.'));
  assert.ok(policy.safeDownloadName('a'.repeat(500)).length <= 160);
});

test('production BrowserWindow keeps sandbox, isolation, and a stable disk partition', () => {
  const prefs = policy.browserOptions(true).webPreferences;
  assert.equal(prefs.contextIsolation, true);
  assert.equal(prefs.sandbox, true);
  assert.equal(prefs.nodeIntegration, false);
  assert.equal(prefs.nodeIntegrationInWorker, false);
  assert.equal(prefs.nodeIntegrationInSubFrames, false);
  assert.equal(prefs.webSecurity, true);
  assert.equal(prefs.webviewTag, false);
  assert.equal(prefs.devTools, false);
  assert.equal(prefs.partition, policy.PARTITION);
  assert.match(prefs.partition, /^persist:/);
  assert.equal(prefs.preload, undefined);
  assert.doesNotMatch(policy.CONTENT_SECURITY_POLICY, /https:|http:|'unsafe-eval'/);
  assert.match(policy.CONTENT_SECURITY_POLICY, /frame-src 'none'/);
});
