#!/usr/bin/env python3
"""Generate a versioned same-origin static cache; never caches notebook data."""
from __future__ import annotations
import base64
import hashlib
import json
import os
import pathlib
import stat
import sys


def _reject_symlink_components(path: pathlib.Path) -> None:
    """Reject symlinks in every existing component, not only the leaf.

    A path such as /tmp/link-parent/build is also unsafe even when `build`
    itself is a normal directory: its effective build root is redirected.
    """
    absolute = path.absolute()
    current = pathlib.Path(absolute.anchor)
    for part in absolute.parts[1:]:
        current = current / part
        try:
            mode = current.lstat().st_mode
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(mode):
            raise SystemExit(f"Refusing symlink in Web build path: {current}")


def _read_regular_file(path: pathlib.Path, root: pathlib.Path) -> bytes:
    """Read a regular file without following a final-component symlink."""
    # Windows text mode translates CRLF and treats 0x1A as EOF, corrupting
    # integrity hashes for WASM, fonts and images without changing file stats.
    flags = os.O_RDONLY | getattr(os, "O_BINARY", 0) | getattr(os, "O_NOFOLLOW", 0)
    try:
        fd = os.open(path, flags)
    except OSError as error:
        raise SystemExit(f"Cannot safely read Web asset {path.relative_to(root)}: {error}") from error
    try:
        metadata = os.fstat(fd)
        if not stat.S_ISREG(metadata.st_mode):
            raise SystemExit(f"Refusing non-regular Web asset: {path.relative_to(root)}")
        # Detect replacement between the initial tree scan and open().
        current = path.lstat()
        if stat.S_ISLNK(current.st_mode) or (current.st_dev, current.st_ino) != (
            metadata.st_dev, metadata.st_ino
        ):
            raise SystemExit(f"Web asset changed during manifest generation: {path.relative_to(root)}")
        chunks = []
        while True:
            chunk = os.read(fd, 1024 * 1024)
            if not chunk:
                break
            chunks.append(chunk)
        after = os.fstat(fd)
        if (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns) != (
            metadata.st_dev, metadata.st_ino, metadata.st_size, metadata.st_mtime_ns
        ):
            raise SystemExit(f"Web asset changed while being read: {path.relative_to(root)}")
        return b"".join(chunks)
    finally:
        os.close(fd)


def generate(build: pathlib.Path) -> dict:
    _reject_symlink_components(build)
    if not (build / "index.html").is_file():
        raise SystemExit("Missing build/web/index.html; build Flutter Web first.")
    excluded = {"app_offline.js", "offline-manifest.json", "flutter_service_worker.js"}
    entries = sorted(build.rglob("*"))
    # A symlink inside build/web can point outside the release tree. Following it
    # here would silently publish arbitrary host files into the service-worker
    # manifest (and potentially into the public application). Flutter's generated
    # release assets do not require symlinks, so fail closed before writing output.
    symlinks = [path for path in entries if path.is_symlink()]
    if symlinks:
        names = ", ".join(path.relative_to(build).as_posix() for path in symlinks[:5])
        raise SystemExit(f"Refusing symlink in Web build: {names}")
    files = sorted(path for path in entries if path.is_file()
                   and path.name not in excluded and path.suffix not in {".symbols", ".map"})
    manifest = {
        path.relative_to(build).as_posix(): hashlib.sha256(_read_regular_file(path, build)).hexdigest()
        for path in files
    }
    # Include worker-generator changes even when static inputs stay identical.
    # A failed candidate must never share (and delete) the active cache name.
    version = hashlib.sha256(json.dumps(manifest, sort_keys=True).encode() +
                             pathlib.Path(__file__).read_bytes()).hexdigest()[:20]
    source = """'use strict';
const VERSION = __VERSION__;
const FILES = __FILES__;
const INTEGRITY = __INTEGRITY__;
const SCOPE = new URL(self.registration.scope);
const PREFIX = 'qingjian-static-' + encodeURIComponent(SCOPE.pathname) + '-';
const CACHE = PREFIX + VERSION;
const URLS = new Set(FILES.map(path => new URL(path.split('/').map(encodeURIComponent).join('/'), SCOPE).href));
self.addEventListener('install', event => {
  // New versions wait for existing tabs to close: no mixed editor assets.
  // A new cache name does not invalidate the browser's HTTP cache. Reload
  // every build asset so the new worker cannot install the previous release.
  const requests = [...URLS].map(url => new Request(url, {cache: 'reload', integrity: INTEGRITY[decodeURIComponent(new URL(url).pathname.slice(SCOPE.pathname.length))]}));
  event.waitUntil(caches.open(CACHE).then(cache => cache.addAll(requests)).catch(async error => {
    await caches.delete(CACHE); // Discard only this failed candidate, keep active release.
    throw error;
  }));
});
self.addEventListener('message', event => {
  if (event.data?.type !== 'NOTE_APPLY_UPDATE') return;
  event.waitUntil((async () => {
    // Do not replace code underneath another editor window, even on this origin.
    const windows = await self.clients.matchAll({type: 'window', includeUncontrolled: true});
    const others = windows.filter(client => client.id !== event.source?.id &&
      new URL(client.url).pathname.startsWith(SCOPE.pathname));
    if (others.length) {
      event.source?.postMessage({type: 'NOTE_UPDATE_BUSY', requestId: event.data.requestId});
      return;
    }
    await self.skipWaiting();
  })());
});
self.addEventListener('activate', event => {
  event.waitUntil((async () => {
    for (const key of await caches.keys()) {
      if (key.startsWith(PREFIX) && key !== CACHE) await caches.delete(key);
    }
    await self.clients.claim();
  })());
});
// Cache Storage may be disabled, evicted or temporarily unavailable. A rejected
// cache lookup must not turn a healthy network navigation into ERR_FAILED.
// This path never clears storage or changes the user's configuration.
async function cachedOrNetwork(request, key) {
  try {
    const cache = await caches.open(CACHE);
    const hit = await cache.match(key);
    if (hit) return hit;
  } catch (_) {
    // Fail open to the same-origin network, not to a fabricated empty document.
  }
  return fetch(request);
}
self.addEventListener('fetch', event => {
  const request = event.request;
  const url = new URL(request.url);
  if (request.method !== 'GET' || url.origin !== SCOPE.origin || !url.pathname.startsWith(SCOPE.pathname)) return;
  // Only build-time static paths are cached. Imported files stay in IndexedDB.
  const canonical = url.origin + url.pathname;
  if (request.mode === 'navigate') {
    event.respondWith(cachedOrNetwork(request, new URL('index.html', SCOPE).href));
  } else if (URLS.has(canonical)) {
    event.respondWith(cachedOrNetwork(request, canonical));
  }
});
""".replace("__VERSION__", json.dumps(version)).replace("__FILES__", json.dumps(list(manifest))).replace("__INTEGRITY__", json.dumps({path: "sha256-" + base64.b64encode(bytes.fromhex(digest)).decode() for path, digest in manifest.items()}))
    (build / "app_offline.js").write_text(source, encoding="utf-8")
    summary = {"version": version, "file_count": len(files),
               "static_bytes": sum(path.stat().st_size for path in files), "sha256": manifest}
    (build / "offline-manifest.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    return summary


if __name__ == "__main__":
    result = generate(pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "build/web"))
    print(json.dumps({key: value for key, value in result.items() if key != "sha256"}))
