"""Exercise installer path preflight without touching an installation."""

import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


@unittest.skipUnless(shutil.which('pwsh'), 'PowerShell 7 is required')
class UpdateWindowsPathsTest(unittest.TestCase):
    def setUp(self):
        parent = ROOT / 'build/tool-temp/installer-path-tests'
        parent.mkdir(parents=True, exist_ok=True)
        self.temporary = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)
        self.absent_install = self.directory / 'not-installed'
        self.assertFalse(self.absent_install.exists())

    def preflight(self, record=None):
        args = ['pwsh', '-NoProfile', '-NonInteractive', '-File',
                str(ROOT / 'tool/update_windows.ps1'),
                '-InstallDirectory', str(self.absent_install)]
        if record is not None:
            args.extend(['-PackageRecord', str(record)])
        result = subprocess.run(args, cwd=ROOT, text=True, encoding='utf-8',
                                errors='replace', capture_output=True, timeout=30)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.absent_install.exists())
        return result.stdout + result.stderr

    def test_current_release_record_reaches_installation_preflight(self):
        self.assertIn('Existing Windows installation not found:', self.preflight())

    def test_build_record_remains_supported(self):
        record = self.directory / 'legacy-package.json'
        record.write_text(json.dumps({'archive': str(self.directory / 'candidate.zip')}),
                          encoding='utf-8')
        self.assertIn('Existing Windows installation not found:', self.preflight(record))

    def test_record_outside_allowed_roots_is_rejected(self):
        for record in (ROOT / 'lib/not-a-package.json',
                       ROOT / 'artifacts/releases-other/not-a-package.json'):
            with self.subTest(record=record):
                self.assertIn('Package record must be inside', self.preflight(record))

    def test_archive_outside_allowed_roots_is_rejected(self):
        record = self.directory / 'bad-archive.json'
        record.write_text(json.dumps({'archive': str(ROOT / 'assets/not-a-package.zip')}),
                          encoding='utf-8')
        self.assertIn('Package must be a project build output.', self.preflight(record))


if __name__ == '__main__':
    unittest.main()
