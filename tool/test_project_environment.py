"""Verify project-local tool scratch space without running a build."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class ProjectEnvironmentTests(unittest.TestCase):
    def setUp(self):
        parent = ROOT / 'build/tool-temp/project-environment'
        parent.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(self.temp.cleanup)
        self.directory = Path(self.temp.name)

    def test_wrapper_preserves_arguments_and_exit_code(self):
        probe = self.directory / 'probe.py'
        probe.write_text('''import json, os, sys, tempfile
print(json.dumps(dict(temp=tempfile.gettempdir(), cwd=os.getcwd(), args=sys.argv[1:])))
sys.exit(7)
''', encoding='utf-8')
        result = subprocess.run(['pwsh', '-NoProfile', '-File', str(ROOT / 'tool/run_project.ps1'),
            sys.executable, str(probe), '--label', 'two words', '-p', 'pattern', '-v', '-c', 'code'], cwd=self.directory,
            capture_output=True, text=True, encoding='utf-8')
        self.assertEqual(result.returncode, 7, result.stderr)
        value = json.loads(result.stdout)
        self.assertEqual(Path(value['temp']).resolve(), (ROOT / 'build/tool-temp').resolve())
        self.assertEqual(Path(value['cwd']).resolve(), ROOT)
        self.assertEqual(value['args'], ['--label', 'two words', '-p', 'pattern', '-v', '-c', 'code'])

    def test_environment_is_restored_after_success_and_failure(self):
        probe = self.directory / 'restore.ps1'
        probe.write_text('''param($Helper, $Root)
$ErrorActionPreference = 'Stop'
. $Helper
[Environment]::SetEnvironmentVariable('TMPDIR', $null, 'Process')
$before = @{}
foreach ($name in @('TEMP', 'TMP', 'TMPDIR')) {
    $before[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}
Invoke-ProjectEnvironment -ProjectRoot $Root -Action {
    $expected = Join-Path $Root 'build/tool-temp'
    foreach ($name in @('TEMP', 'TMP', 'TMPDIR')) {
        if ([Environment]::GetEnvironmentVariable($name, 'Process') -ne $expected) {
            throw 'Wrong child temporary directory'
        }
    }
}
$caught = $false
try { Invoke-ProjectEnvironment -ProjectRoot $Root -Action { throw 'expected failure' } }
catch { $caught = $true }
if (-not $caught) { throw 'Tool failure was swallowed' }
foreach ($name in $before.Keys) {
    if ([Environment]::GetEnvironmentVariable($name, 'Process') -cne $before[$name]) {
        throw 'Parent environment was not restored'
    }
}
Write-Output 'restored'
''', encoding='utf-8')
        result = subprocess.run(['pwsh', '-NoProfile', '-File', str(probe),
            str(ROOT / 'tool/project_environment.ps1'), str(self.directory)],
            capture_output=True, text=True, encoding='utf-8')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), 'restored')

    def test_existing_build_entries_use_the_same_environment(self):
        for name in ['build_web.ps1', 'build_windows.ps1']:
            source = (ROOT / 'tool' / name).read_text(encoding='utf-8')
            self.assertIn("'project_environment.ps1'", source)
            self.assertIn('Invoke-ProjectEnvironment -ProjectRoot', source)


if __name__ == '__main__':
    unittest.main()
