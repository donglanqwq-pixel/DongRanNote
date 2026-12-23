"""Source proof coverage for the independent Web build and local dependencies."""

from pathlib import Path
import tempfile
import unittest

from web_provenance import create_provenance, verify_provenance


class WebProvenanceTests(unittest.TestCase):
    def setUp(self):
        self.project = Path(__file__).resolve().parents[1]
        temporary = self.project / 'build/tool-temp/web-provenance-fixtures'
        temporary.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=temporary)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        for name in ['pubspec.yaml', 'pubspec.lock', 'lib/main.dart', 'assets/font.ttf',
                     'web/index.html', 'tool/build_web.ps1', 'tool/offline_cache.py',
                     'tool/web_provenance.py', 'tool/project_environment.ps1']:
            self.write(name, 'version: 1.0.0\n' if name == 'pubspec.yaml' else name)

    def write(self, name, content):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding='utf-8')
        return path

    def verify_source(self, proof, okay=True):
        from types import SimpleNamespace
        try:
            verify_provenance(self.root, proof)
            result = SimpleNamespace(returncode=0, stderr='')
        except ValueError as error:
            result = SimpleNamespace(returncode=1, stderr=str(error).lower())
        self.assertEqual(result.returncode == 0, okay, result.stderr)
        return result

    def test_without_local_dependencies(self):
        self.verify_source(create_provenance(self.root))

    def test_windows_proof_covers_runner_and_build_without_browser_inputs(self):
        for name in ['windows/runner/main.cpp', 'windows/runner/resources/app_icon.ico',
                     'windows/CMakeLists.txt', 'windows/flutter/CMakeLists.txt',
                     'tool/build_windows.ps1']:
            self.write(name, name)
        proof = create_provenance(self.root, 'windows')
        self.assertIn('windows/runner/main.cpp', proof['inputs'])
        self.assertIn('windows/runner/resources/app_icon.ico', proof['inputs'])
        self.assertNotIn('web/index.html', proof['inputs'])
        self.write('web/index.html', 'independent browser page')
        self.assertEqual(verify_provenance(self.root, proof, 'windows'), proof)
        self.write('windows/runner/main.cpp', 'changed runner')
        with self.assertRaisesRegex(ValueError, 'Source content changed'):
            verify_provenance(self.root, proof, 'windows')

    def test_project_temporary_environment_is_a_bound_build_input(self):
        proof = create_provenance(self.root)
        self.assertIn('tool/project_environment.ps1', proof['inputs'])
        self.write('tool/project_environment.ps1', '# changed tool environment')
        self.assertIn('source content changed', self.verify_source(proof, okay=False).stderr)

    def test_local_dependency_changes_and_additions_invalidate_proof(self):
        prefix = 'third_party/lucide_icons_flutter/'
        for name in ['pubspec.yaml', 'lib/lucide_icons.dart', 'assets/lucide.ttf', 'LICENSE', 'README.md']:
            self.write(prefix + name, name)
        proof = create_provenance(self.root)
        self.assertEqual(len([name for name in proof['inputs'] if name.startswith(prefix)]), 5)
        self.verify_source(proof)
        self.write(prefix + 'assets/lucide.ttf', 'changed font')
        self.assertNotEqual(create_provenance(self.root), proof)
        self.assertIn('source content changed', self.verify_source(proof, okay=False).stderr)
        self.write(prefix + 'new.txt', 'new package input')
        self.assertNotEqual(create_provenance(self.root), proof)
        self.assertIn('input set differs', self.verify_source(proof, okay=False).stderr)

    def test_new_local_dependency_invalidates_old_proof(self):
        proof = create_provenance(self.root)
        self.write('third_party/new_package/pubspec.yaml', 'new package')
        self.assertNotEqual(create_provenance(self.root), proof)
        self.assertIn('input set differs', self.verify_source(proof, okay=False).stderr)

    def test_linked_package_file_or_directory_is_rejected(self):
        proof = create_provenance(self.root)
        package = self.root / 'third_party'
        package.mkdir()
        for directory in [False, True]:
            with self.subTest(directory=directory):
                link = package / 'linked'
                try:
                    link.symlink_to(self.root / ('lib' if directory else 'pubspec.yaml'),
                                    target_is_directory=directory)
                except OSError as error:
                    self.skipTest(f'Symlink creation unavailable: {error}')
                try:
                    with self.assertRaisesRegex(ValueError, 'symbolic link'):
                        create_provenance(self.root)
                    self.assertIn('symbolic link', self.verify_source(proof, okay=False).stderr)
                finally:
                    link.unlink()


if __name__ == '__main__':
    unittest.main()
