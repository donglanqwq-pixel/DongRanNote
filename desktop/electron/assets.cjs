'use strict';

const fs = require('node:fs/promises');
const {resolveAssetURL, isPathInside, assetHeaders} = require('./policy.cjs');

/** Local protocol adapter. It never fetches a network URL or follows a symlink
 * outside the packaged web directory. Separate from Electron for real FS tests. */
function createAssetHandler(webRoot) {
  return async request => {
    if (request.method !== 'GET' && request.method !== 'HEAD') {
      return new Response('Method not allowed', {status: 405, headers: {Allow: 'GET, HEAD'}});
    }
    const candidate = resolveAssetURL(request.url, webRoot);
    if (!candidate) return new Response('Forbidden', {status: 403});
    try {
      const [root, filename] = await Promise.all([fs.realpath(webRoot), fs.realpath(candidate)]);
      if (!isPathInside(root, filename)) return new Response('Forbidden', {status: 403});
      const stat = await fs.stat(filename);
      if (!stat.isFile()) return new Response('Not found', {status: 404});
      const headers = assetHeaders(filename, stat.size);
      return new Response(request.method === 'HEAD' ? null : await fs.readFile(filename), {headers});
    } catch (error) {
      return new Response('Not found', {status: error.code === 'EACCES' ? 403 : 404});
    }
  };
}

module.exports = {createAssetHandler};
