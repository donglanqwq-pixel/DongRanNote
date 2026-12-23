import hashlib
import importlib.util
import json
import os
import pathlib
import tempfile
import unittest


MODULE_PATH = pathlib.Path(__file__).with_name("offline_cache.py")
SPEC = importlib.util.spec_from_file_location("offline_cache", MODULE_PATH)
offline_cache = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(offline_cache)


class OfflineCacheTests(unittest.TestCase):
    def test_binary_asset_hash_uses_exact_bytes(self):
        with tempfile.TemporaryDirectory() as temp:
            build = pathlib.Path(temp)
            (build / "index.html").write_text("<html>ok</html>", encoding="utf-8")
            payload = b"\x00asm\r\n\x1afont\r\n\xff"
            (build / "runtime.wasm").write_bytes(payload)
            manifest = offline_cache.generate(build)
            self.assertEqual(
                manifest["sha256"]["runtime.wasm"],
                hashlib.sha256(payload).hexdigest(),
            )

    def test_manifest_hashes_only_regular_files_and_is_deterministic(self):
        with tempfile.TemporaryDirectory() as temp:
            build = pathlib.Path(temp)
            (build / "index.html").write_text("<html>ok</html>", encoding="utf-8")
            (build / "main.dart.js").write_bytes(b"compiled-app")
            (build / "debug.map").write_text("not shipped", encoding="utf-8")
            first = offline_cache.generate(build)
            second = offline_cache.generate(build)
            self.assertEqual(first, second)
            self.assertEqual(first["file_count"], 2)
            manifest = json.loads((build / "offline-manifest.json").read_text())
            self.assertNotIn("debug.map", manifest["sha256"])
            expected = hashlib.sha256(b"<html>ok</html>").hexdigest()
            self.assertEqual(manifest["sha256"]["index.html"], expected)

    def test_service_worker_decodes_url_escaped_asset_paths_for_integrity(self):
        with tempfile.TemporaryDirectory() as temp:
            build = pathlib.Path(temp)
            (build / "index.html").write_text("<html>ok</html>", encoding="utf-8")
            assets = [
                build / "assets" / "字体 文件" / "笔刷.bin",
                build / "assets" / "brush #1 50%.png",
                build / "assets" / "percent%2Fname.svg",
            ]
            # A literal '?' is a valid asset filename on Unix, but not Windows.
            if os.name != "nt":
                assets.append(build / "assets" / "brush #1? 50%.png")
            for asset in assets:
                asset.parent.mkdir(parents=True, exist_ok=True)
                asset.write_bytes(asset.name.encode("utf-8"))
            offline_cache.generate(build)
            worker = (build / "app_offline.js").read_text(encoding="utf-8")
            lookup = "decodeURIComponent(new URL(url).pathname.slice(SCOPE.pathname.length))"
            self.assertIn(lookup, worker)
            self.assertIn("path.split('/').map(encodeURIComponent).join('/')", worker)
            self.assertIn(r'assets/\u5b57\u4f53 \u6587\u4ef6/\u7b14\u5237.bin', worker)
            self.assertIn("brush #1 50%.png", worker)
            self.assertIn("percent%2Fname.svg", worker)
            if os.name != "nt":
                self.assertIn("brush #1? 50%.png", worker)

    def test_external_file_symlink_is_rejected_before_outputs_are_written(self):
        with tempfile.TemporaryDirectory() as temp:
            root = pathlib.Path(temp)
            build = root / "build"
            build.mkdir()
            (build / "index.html").write_text("<html>ok</html>", encoding="utf-8")
            secret = root / "host-secret.txt"
            secret.write_text("must never be published", encoding="utf-8")
            (build / "leaked.txt").symlink_to(secret)
            with self.assertRaisesRegex(SystemExit, "Refusing symlink in Web build"):
                offline_cache.generate(build)
            self.assertFalse((build / "app_offline.js").exists())
            self.assertFalse((build / "offline-manifest.json").exists())

    def test_symlinked_directory_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = pathlib.Path(temp)
            build = root / "build"
            outside = root / "outside"
            build.mkdir()
            outside.mkdir()
            (build / "index.html").write_text("<html>ok</html>", encoding="utf-8")
            (outside / "payload.js").write_text("outside", encoding="utf-8")
            (build / "assets-link").symlink_to(outside, target_is_directory=True)
            with self.assertRaisesRegex(SystemExit, "Refusing symlink in Web build"):
                offline_cache.generate(build)

    def test_symlinked_build_root_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = pathlib.Path(temp)
            actual = root / "actual"
            actual.mkdir()
            (actual / "index.html").write_text("<html>ok</html>", encoding="utf-8")
            alias = root / "build-link"
            alias.symlink_to(actual, target_is_directory=True)
            with self.assertRaisesRegex(SystemExit, "Refusing symlink in Web build path"):
                offline_cache.generate(alias)
            self.assertFalse((actual / "app_offline.js").exists())


    def test_symlinked_parent_of_build_root_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            root = pathlib.Path(temp)
            actual_parent = root / "actual-parent"
            actual_parent.mkdir()
            build = actual_parent / "build"
            build.mkdir()
            (build / "index.html").write_text("<html>ok</html>", encoding="utf-8")
            alias_parent = root / "alias-parent"
            alias_parent.symlink_to(actual_parent, target_is_directory=True)
            with self.assertRaisesRegex(SystemExit, "Refusing symlink in Web build path"):
                offline_cache.generate(alias_parent / "build")
            self.assertFalse((build / "app_offline.js").exists())


    def test_asset_mutation_during_read_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            build = pathlib.Path(temp)
            (build / "index.html").write_text("<html>ok</html>", encoding="utf-8")
            asset = build / "main.dart.js"
            asset.write_bytes(b"a" * (2 * 1024 * 1024))
            original_read = offline_cache.os.read
            mutated = False

            def read_and_mutate(fd, size):
                nonlocal mutated
                chunk = original_read(fd, size)
                if not mutated and chunk and os.fstat(fd).st_ino == asset.stat().st_ino:
                    mutated = True
                    asset.write_bytes(b"replacement")
                return chunk

            offline_cache.os.read = read_and_mutate
            try:
                with self.assertRaisesRegex(SystemExit, "changed while being read"):
                    offline_cache.generate(build)
            finally:
                offline_cache.os.read = original_read
            self.assertFalse((build / "app_offline.js").exists())
            self.assertFalse((build / "offline-manifest.json").exists())

if __name__ == "__main__":
    unittest.main()
