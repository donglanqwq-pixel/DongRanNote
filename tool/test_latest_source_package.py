import json
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest
from package_latest_source import package, git, snapshot

class LatestSourceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.root = self.base / 'repo'
        self.root.mkdir()
        git(self.root, 'init', '-q')
        git(self.root, 'config', 'user.name', 'Test')
        git(self.root, 'config', 'user.email', 'test@example.invalid')
        (self.root / '.gitignore').write_text('build/\n')
        (self.root / 'source.txt').write_text('original')
        (self.root / 'deleted.txt').write_text('delete later')
        git(self.root, 'add', '.')
        git(self.root, 'commit', '-qm', 'initial')
        git(self.root, 'tag', 'original')
        git(self.root, 'branch', 'other')
        self.out = self.base / 'latest.tar.xz'

    def test_roundtrip_dirty_tree_history_original_document_and_exclusions(self):
        (self.root / 'source.txt').write_text('newest')
        (self.root / 'deleted.txt').unlink()
        (self.root / 'ReadMeOnce.md').write_text('用户原始文档')
        (self.root / 'build').mkdir()
        (self.root / 'build' / 'artifact').write_text('not source')
        result = package(self.root, self.out)
        extracted = self.base / 'extract'
        with tarfile.open(self.out) as archive:
            archive.extractall(extracted, filter='data')
            self.assertNotIn('source/build/artifact', archive.getnames())
        restored = self.base / 'restored'
        subprocess.run(['python3', str(extracted / 'restore.py'), str(restored)], check=True, capture_output=True)
        self.assertEqual(snapshot(restored), snapshot(self.root))
        self.assertEqual(git(restored, 'show', 'original:source.txt'), b'original')
        self.assertEqual(git(restored, 'show-ref'), git(self.root, 'show-ref'))
        self.assertEqual(result['files'], 3)
        self.assertFalse((restored / 'deleted.txt').exists())
        self.assertFalse((restored / '.git/config').read_text().find('remote') >= 0)

    def test_concurrent_modification_preserves_previous_archive(self):
        package(self.root, self.out)
        previous = self.out.read_bytes()
        with self.assertRaisesRegex(ValueError, 'Concurrent'):
            package(self.root, self.out, before_recheck=lambda: (self.root / 'source.txt').write_text('raced'))
        self.assertEqual(self.out.read_bytes(), previous)

    def test_concurrent_refs_preserve_previous_archive(self):
        self.out.write_bytes(b'old valid delivery sentinel')
        with self.assertRaisesRegex(ValueError, 'Concurrent'):
            package(self.root, self.out, before_recheck=lambda: git(self.root, 'tag', 'new'))
        self.assertEqual(self.out.read_bytes(), b'old valid delivery sentinel')

    def test_reject_current_secret_and_symlink(self):
        (self.root / '.env').write_text('private')
        with self.assertRaisesRegex(ValueError, 'Credential'):
            package(self.root, self.out)
        (self.root / '.env').unlink()
        (self.root / 'external').symlink_to('/etc/passwd')
        with self.assertRaisesRegex(ValueError, 'Symlink'):
            package(self.root, self.out)

    def test_reject_deleted_secret_in_history(self):
        (self.root / 'notes.txt').write_text('-----BEGIN ' + 'PRIVATE KEY-----')
        git(self.root, 'add', '.')
        git(self.root, 'commit', '-qm', 'secret')
        git(self.root, 'rm', 'notes.txt')
        git(self.root, 'commit', '-qm', 'removed')
        with self.assertRaisesRegex(ValueError, 'history'):
            package(self.root, self.out)

    def test_reject_credentials_in_commit_or_tag_messages(self):
        package(self.root, self.out)
        previous = self.out.read_bytes()
        token = 'ghp_' + 'a' * 36
        git(self.root, 'commit', '--allow-empty', '-qm', token)
        with self.assertRaisesRegex(ValueError, 'history'):
            package(self.root, self.out)
        self.assertEqual(self.out.read_bytes(), previous)
        git(self.root, 'reset', '--hard', 'HEAD~1')
        git(self.root, 'tag', '-a', 'secret-tag', '-m', token)
        with self.assertRaisesRegex(ValueError, 'history'):
            package(self.root, self.out)
        self.assertEqual(self.out.read_bytes(), previous)

    def test_failed_attempt_does_not_replace_previous(self):
        package(self.root, self.out)
        previous = self.out.read_bytes()
        (self.root / 'credentials').write_text('secret')
        with self.assertRaises(ValueError):
            package(self.root, self.out)
        self.assertEqual(self.out.read_bytes(), previous)

if __name__ == '__main__':
    unittest.main()
