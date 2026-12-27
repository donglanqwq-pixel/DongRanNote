"""Isolated current-source ZIP tests; no Flutter, network, or real delivery writes."""

import errno
import json
import os
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
import zipfile

from package_latest_source import git
from package_source_zip import contains_credential, package, publish_candidate, source_snapshot, verify_zip


class SourceZipTests(unittest.TestCase):
    def setUp(self):
        # Keep all fixture/cache outputs inside this project, never system TEMP.
        temp_root = Path(__file__).resolve().parents[1] / 'build' / 'source-zip-tests'
        temp_root.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=temp_root)
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.root = self.base / 'repo'
        self.root.mkdir()
        git(self.root, 'init', '-q')
        git(self.root, 'config', 'user.name', 'Test')
        git(self.root, 'config', 'user.email', 'test@example.invalid')
        git(self.root, 'config', 'commit.gpgsign', 'false')
        self.write('.gitignore', 'ignored/\n')
        self.write('pubspec.yaml', 'name: notes\nversion: 0.3.2+5\n')
        self.write('lib/main.dart', 'original')
        self.write('deleted.txt', 'delete later')
        git(self.root, 'add', '.')
        git(self.root, 'commit', '-qm', 'initial')
        self.out = self.base / 'source.zip'

    def write(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding='utf-8')
        return path

    def test_runner_without_sdk_must_not_be_delivered(self):
        self.write('ios/Runner.xcodeproj/project.pbxproj', 'fixture')
        with self.assertRaisesRegex(FileNotFoundError, 'GlobalSend-AppleSDK-source'):
            package(self.root, self.out)
        self.assertFalse(self.out.exists())

    def test_dirty_deleted_added_roundtrip_and_git_unchanged(self):
        self.write('lib/main.dart', '实际当前源码')
        (self.root / 'deleted.txt').unlink()
        self.write('assets/new.txt', 'new asset')
        self.write('test/new_test.dart', 'test')
        self.write('pubspec.lock', 'locked')
        before = git(self.root, 'status', '--porcelain', '-z')
        expected = source_snapshot(self.root)
        import package_source_zip
        original_mkdtemp = package_source_zip.tempfile.mkdtemp
        with patch('package_source_zip.tempfile.mkdtemp', wraps=original_mkdtemp) as make_temp:
            result = package(self.root, self.out)
        self.assertEqual(Path(make_temp.call_args.kwargs['dir']),
                         self.root / 'build' / 'tool-temp')
        self.assertEqual(git(self.root, 'status', '--porcelain', '-z'), before)
        self.assertEqual(result['version'], '0.3.2+5')
        self.assertEqual(result['files'], len(expected))
        with zipfile.ZipFile(self.out) as archive:
            self.assertIsNone(archive.testzip())
            manifest = json.loads(archive.read('DongRanNote-0.3.2/MANIFEST.json'))
            self.assertEqual(manifest['files'], expected)
            self.assertEqual(manifest['archive'], self.out.name)
            self.assertFalse(manifest['git_history_included'])
            self.assertNotIn('DongRanNote-0.3.2/deleted.txt', archive.namelist())
            self.assertFalse(any('/.git/' in name for name in archive.namelist()))
            for name in expected:
                self.assertEqual(archive.read(f'DongRanNote-0.3.2/{name}'),
                                 (self.root / name).read_bytes())

    def test_uncommitted_local_dependency_is_included(self):
        names = ['pubspec.yaml', 'lib/lucide_icons.dart', 'assets/lucide.ttf', 'LICENSE', 'README.md']
        for name in names:
            self.write(f'third_party/lucide_icons_flutter/{name}', f'local package {name}')
        package(self.root, self.out)
        with zipfile.ZipFile(self.out) as archive:
            for name in names:
                relative = f'third_party/lucide_icons_flutter/{name}'
                self.assertEqual(archive.read(f'DongRanNote-0.3.2/{relative}'),
                                 (self.root / relative).read_bytes())

    def test_ignored_and_local_only_and_build_paths_excluded_before_secret_scan(self):
        for name in ['ignored/cache', '.codex/credentials', 'docs/Pencil/.env',
                     'ReadMeOnce.md', 'build/cache', '.dart_tool/cache',
                     'tools/node_modules/cache', 'ios/Pods/cache',
                     'test/failures/generated-diff.png',
                     'linux/flutter/ephemeral/cache', 'generated.apk']:
            self.write(name, '-----BEGIN ' + 'PRIVATE KEY-----')
        # Exclusions also apply to tracked artifacts, not merely untracked ignores.
        self.write('artifacts/test-data/private-fixture.txt', 'local test data')
        git(self.root, 'add', '-f', '.codex', 'docs/Pencil', 'build', 'artifacts', 'ReadMeOnce.md',
            'test/failures')
        self.write('docs/BUILDING.md', 'keep documentation')
        package(self.root, self.out)
        with zipfile.ZipFile(self.out) as archive:
            names = archive.namelist()
            self.assertIn('DongRanNote-0.3.2/docs/BUILDING.md', names)
            self.assertEqual(len(names), 6)  # four base files + docs + manifest

    def test_secret_path_and_content_refused(self):
        for name, content in [('credentials', 'private'),
                              ('notes.txt', '-----BEGIN ' + 'PRIVATE KEY-----')]:
            with self.subTest(name=name):
                path = self.write(name, content)
                with self.assertRaisesRegex(ValueError, 'credential|Credential'):
                    package(self.root, self.out)
                self.assertFalse(self.out.exists())
                path.unlink()

    def test_compiled_pem_parser_delimiters_have_no_key_body(self):
        marker = b'-----BEGIN ' + b'PRIVATE KEY-----'
        for header in (b'MZ', b'\x7fELF'):
            with self.subTest(header=header):
                self.assertFalse(contains_credential(header + b'\0' + marker + b'\0'))
                self.assertTrue(contains_credential(header + b'\0' + marker + b'\nMII...'))
                self.assertTrue(contains_credential(header + b'\0' + marker + b'\0' +
                                                   b'ghp_' + b'A' * 32))
        self.assertTrue(contains_credential(b'text\0' + marker + b'\0'))

    def test_symlink_refused(self):
        link = self.root / 'linked'
        try:
            link.symlink_to(self.root / 'pubspec.yaml')
        except OSError as error:
            self.skipTest(f'Symlink creation unavailable: {error}')
        with self.assertRaisesRegex(ValueError, 'Symlink'):
            package(self.root, self.out)

    def test_existing_archive_is_never_overwritten(self):
        self.out.write_bytes(b'user existing file')
        with self.assertRaises(FileExistsError):
            package(self.root, self.out)
        self.assertEqual(self.out.read_bytes(), b'user existing file')

    @unittest.skipUnless(os.name == 'nt', 'Windows cross-drive delivery')
    def test_cross_drive_publication_preserves_exclusive_destination(self):
        candidate = self.base / 'candidate.zip'
        candidate.write_bytes(b'verified source package')
        with patch('package_source_zip.os.rename', side_effect=OSError(errno.EXDEV, 'different drive')):
            publish_candidate(candidate, self.out)
            self.assertEqual(self.out.read_bytes(), candidate.read_bytes())
            with self.assertRaises(FileExistsError):
                publish_candidate(candidate, self.out)
        self.assertEqual(self.out.read_bytes(), b'verified source package')

    @unittest.skipUnless(os.name == 'nt', 'Windows cross-drive delivery')
    def test_failed_cross_drive_copy_removes_only_its_partial_output(self):
        candidate = self.base / 'candidate.zip'
        candidate.write_bytes(b'verified source package')
        with patch('package_source_zip.os.rename', side_effect=OSError(errno.EXDEV, 'different drive')):
            with patch('package_source_zip.shutil.copyfileobj', side_effect=OSError('copy failed')):
                with self.assertRaisesRegex(OSError, 'copy failed'):
                    publish_candidate(candidate, self.out)
        self.assertFalse(self.out.exists())
        self.assertEqual(candidate.read_bytes(), b'verified source package')

    def test_destination_appearing_during_packaging_is_never_overwritten(self):
        with self.assertRaises(FileExistsError):
            package(self.root, self.out,
                    before_recheck=lambda: self.out.write_bytes(b'concurrent output'))
        self.assertEqual(self.out.read_bytes(), b'concurrent output')

    def test_concurrent_source_changes_refused(self):
        mutations = [lambda: self.write('lib/main.dart', 'raced'),
                     lambda: self.write('new.txt', 'raced'),
                     lambda: (self.root / 'deleted.txt').unlink()]
        for mutation in mutations:
            with self.subTest(mutation=mutation):
                with self.assertRaisesRegex(ValueError, 'Concurrent'):
                    package(self.root, self.out, before_recheck=mutation)
                self.assertFalse(self.out.exists())

    def test_concurrent_index_change_refused(self):
        git(self.root, 'config', 'core.filemode', 'true')
        with self.assertRaisesRegex(ValueError, 'Concurrent'):
            package(self.root, self.out,
                    before_recheck=lambda: git(self.root, 'update-index', '--chmod=+x', 'lib/main.dart'))
        self.assertFalse(self.out.exists())

    def test_concurrent_refs_change_refused(self):
        with self.assertRaisesRegex(ValueError, 'Concurrent'):
            package(self.root, self.out,
                    before_recheck=lambda: git(self.root, 'tag', 'new-tag'))
        self.assertFalse(self.out.exists())

    def test_repository_output_or_wrong_extension_refused(self):
        for output in [self.root / 'source.zip', self.base / 'source.tar.xz']:
            with self.subTest(output=output), self.assertRaises(ValueError):
                package(self.root, output)
            self.assertFalse(output.exists())

    def test_missing_and_unknown_zip_entries_refused(self):
        package(self.root, self.out)
        with zipfile.ZipFile(self.out) as archive:
            data = {name: archive.read(name) for name in archive.namelist()}
            metadata = json.loads(data['DongRanNote-0.3.2/MANIFEST.json'])
        for label in ['missing', 'unknown', 'duplicate', 'content']:
            bad = self.base / f'{label}.zip'
            with zipfile.ZipFile(self.out) as source, zipfile.ZipFile(bad, 'w') as archive:
                for info in source.infolist():
                    if label == 'missing' and info.filename.endswith('main.dart'):
                        continue
                    content = source.read(info)
                    if label == 'content' and info.filename.endswith('main.dart'):
                        content = b'wrong'
                    archive.writestr(info, content)
                if label == 'unknown':
                    archive.writestr('unexpected.txt', 'unexpected')
                elif label == 'duplicate':
                    with self.assertWarns(UserWarning):
                        archive.writestr(source.infolist()[0], b'duplicate')
            with self.subTest(label=label), self.assertRaisesRegex(ValueError, 'verification'):
                verify_zip(bad, self.base / f'extract-{label}', 'DongRanNote-0.3.2', metadata)

    def test_corrupt_zip_crc_refused(self):
        package(self.root, self.out)
        with zipfile.ZipFile(self.out) as archive:
            metadata = json.loads(archive.read('DongRanNote-0.3.2/MANIFEST.json'))
        with patch.object(zipfile.ZipFile, 'testzip', return_value='bad-entry'):
            with self.assertRaisesRegex(ValueError, 'CRC'):
                verify_zip(self.out, self.base / 'crc-check', 'DongRanNote-0.3.2', metadata)

    def test_no_temporary_outputs_remain_after_success_or_failure(self):
        package(self.root, self.out)
        self.assertFalse(list(self.base.glob('.source-zip-*')))
        self.out.unlink()
        with self.assertRaisesRegex(ValueError, 'Concurrent'):
            package(self.root, self.out, before_recheck=lambda: self.write('new', 'raced'))
        self.assertFalse(list(self.base.glob('.source-zip-*')))


if __name__ == '__main__':
    unittest.main()
