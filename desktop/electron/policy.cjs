'use strict';

const path = require('node:path');

const APP_SCHEME = 'qingjian';
const APP_HOST = 'app';
const APP_URL = `${APP_SCHEME}://${APP_HOST}/`;
const PARTITION = 'persist:qingjian-desktop-v1';
const CONTENT_SECURITY_POLICY = [
  "default-src 'self'",
  "script-src 'self' 'wasm-unsafe-eval'",
  "style-src 'self' 'unsafe-inline'",
  "img-src 'self' data: blob:",
  "font-src 'self' data:",
  "connect-src 'self' blob:",
  "worker-src 'self' blob:",
  "media-src 'self' blob: data:",
  "object-src 'none'",
  "frame-src 'none'",
  "base-uri 'self'",
  "form-action 'none'",
  "frame-ancestors 'none'",
].join('; ');

function parseTrustedURL(value) {
  try {
    const url = new URL(value);
    if (url.protocol !== `${APP_SCHEME}:` || url.hostname !== APP_HOST ||
        url.port || url.username || url.password) return null;
    return url;
  } catch { return null; }
}

function isTrustedURL(value) { return parseTrustedURL(value) !== null; }

function isAllowedResourceURL(value) {
  if (isTrustedURL(value)) return true;
  if (typeof value !== 'string') return false;
  if (value.startsWith('blob:')) return isTrustedURL(value.slice(5));
  // Only image/font/media data URLs can be fetched by the restrictive CSP.
  return /^data:(?:image\/|font\/|audio\/|video\/|application\/octet-stream)/i.test(value);
}

function isAllowedDownloadURL(value) {
  if (isTrustedURL(value)) return true;
  if (typeof value !== 'string') return false;
  return value.startsWith('blob:') && isTrustedURL(value.slice(5)) ||
    /^data:(?:application\/|image\/|text\/plain)/i.test(value);
}

function isPathInside(root, filename, paths = path) {
  const relative = paths.relative(paths.resolve(root), paths.resolve(filename));
  return relative !== '..' && !relative.startsWith(`..${paths.sep}`) && !paths.isAbsolute(relative);
}

function resolveAssetURL(value, root, paths = path) {
  const url = parseTrustedURL(value);
  if (!url) return null;
  let pathname;
  try { pathname = decodeURIComponent(url.pathname); } catch { return null; }
  if (pathname.includes('\\') || pathname.includes('\0') ||
      pathname.split('/').some(segment => segment.includes(':'))) return null;
  if (pathname === '' || pathname === '/') pathname = '/index.html';
  const result = paths.resolve(root, `.${pathname}`);
  return isPathInside(root, result, paths) ? result : null;
}

function safeDownloadName(value) {
  let name = String(value || 'DongRanNote-export').split(/[\\/]/).pop()
    .replace(/[\x00-\x1f<>:"/\\|?*]/g, '_')
    .slice(0, 160).replace(/[. ]+$/g, '');
  if (!name || /^\.+$/.test(name)) name = 'DongRanNote-export';
  if (/^(?:CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(?:\.|$)/i.test(name)) name = `_${name}`;
  return name;
}

const MIME_TYPES = Object.freeze({
  '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8',
  '.mjs': 'text/javascript; charset=utf-8', '.json': 'application/json; charset=utf-8',
  '.css': 'text/css; charset=utf-8', '.wasm': 'application/wasm',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg',
  '.webp': 'image/webp', '.gif': 'image/gif', '.svg': 'image/svg+xml',
  '.ico': 'image/x-icon', '.ttf': 'font/ttf', '.otf': 'font/otf',
  '.woff': 'font/woff', '.woff2': 'font/woff2', '.txt': 'text/plain; charset=utf-8',
  '.pdf': 'application/pdf',
});

function assetHeaders(filename, size) {
  return {
    'Content-Type': MIME_TYPES[path.extname(filename).toLowerCase()] || 'application/octet-stream',
    'Content-Length': String(size),
    'Content-Security-Policy': CONTENT_SECURITY_POLICY,
    'Cross-Origin-Opener-Policy': 'same-origin',
    'Cross-Origin-Embedder-Policy': 'require-corp',
    'Cross-Origin-Resource-Policy': 'same-origin',
    'X-Content-Type-Options': 'nosniff',
    'Referrer-Policy': 'no-referrer',
    'Cache-Control': 'no-cache',
  };
}

function browserOptions(packaged) {
  return {
    width: 1360, height: 940, minWidth: 420, minHeight: 640,
    title: '冬冉Note', backgroundColor: '#f6f4f1', show: false,
    webPreferences: {
      partition: PARTITION,
      contextIsolation: true,
      nodeIntegration: false,
      nodeIntegrationInWorker: false,
      nodeIntegrationInSubFrames: false,
      sandbox: true,
      webSecurity: true,
      allowRunningInsecureContent: false,
      webviewTag: false,
      navigateOnDragDrop: false,
      spellcheck: false,
      devTools: !packaged,
    },
  };
}

module.exports = {
  APP_SCHEME, APP_HOST, APP_URL, PARTITION, CONTENT_SECURITY_POLICY,
  isTrustedURL, isAllowedResourceURL, isAllowedDownloadURL, isPathInside,
  resolveAssetURL, safeDownloadName, assetHeaders, browserOptions,
};
