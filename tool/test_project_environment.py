"""Verify project-local scratch space and tool priority without running a build."""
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
foreach ($name in $before.Keys) {
    if ([Environment]::GetEnvironmentVariable($name, 'Process') -cne $before[$name]) {
        throw 'Parent environment was not restored after success'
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

    @unittest.skipUnless(sys.platform == 'win32', 'Windows process priority contract')
    def test_priority_is_inherited_and_restored_after_success_and_failure(self):
        probe = self.directory / 'priority.ps1'
        probe.write_text('''param($Helper, $Project)
$ErrorActionPreference = 'Stop'
. $Helper
$process = [Diagnostics.Process]::GetCurrentProcess()
$original = $process.PriorityClass
# Common caller locals must remain visible through the helper's dynamic scope.
$root = 'caller-root'
$temporary = 'caller-temporary'
$previous = 'caller-previous'
$name = 'caller-name'
try {
    foreach ($initial in @('Normal', 'BelowNormal', 'Idle')) {
        $process.PriorityClass = $initial
        $expected = if ($initial -eq 'Idle') { 'Idle' } else { 'BelowNormal' }
        foreach ($fail in @($false, $true)) {
            $caught = $false
            try {
                Invoke-ProjectEnvironment -ProjectRoot $Project -Action {
                    if ($root -ne 'caller-root' -or $temporary -ne 'caller-temporary' -or
                        $previous -ne 'caller-previous' -or $name -ne 'caller-name' -or
                        $process.Id -ne $PID) {
                        throw 'Caller variable was shadowed'
                    }
                    if ([Diagnostics.Process]::GetCurrentProcess().PriorityClass.ToString() -ne $expected) {
                        throw 'Wrong action priority'
                    }
                    $child = & pwsh -NoProfile -Command '[Diagnostics.Process]::GetCurrentProcess().PriorityClass.ToString()'
                    if ($LASTEXITCODE -ne 0 -or $child.Trim() -ne $expected) {
                        throw "Wrong child priority: $child (expected $expected)"
                    }
                    if ($fail) { throw 'expected failure' }
                }
            } catch {
                if ($_.Exception.Message -ne 'expected failure') { throw }
                $caught = $true
            }
            if ($caught -ne $fail) { throw 'Action failure was swallowed' }
            $process.Refresh()
            if ($process.PriorityClass.ToString() -ne $initial) {
                throw "Priority was not restored to $initial"
            }
        }
    }
    Write-Output 'priority restored; children BelowNormal/BelowNormal/Idle'
} finally {
    $process.PriorityClass = $original
    $process.Dispose()
}
''', encoding='utf-8')
        result = subprocess.run(['pwsh', '-NoProfile', '-File', str(probe),
            str(ROOT / 'tool/project_environment.ps1'), str(self.directory)],
            capture_output=True, text=True, encoding='utf-8')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(),
            'priority restored; children BelowNormal/BelowNormal/Idle')

    def test_windows_tool_entries_use_the_same_environment(self):
        for name in ['build_web.ps1', 'build_windows.ps1', 'test_windows_native.ps1',
                     'test_windows_engine.ps1', 'test_window_host.ps1',
                     'update_windows.ps1', 'run_project.ps1']:
            with self.subTest(entry=name):
                source = (ROOT / 'tool' / name).read_text(encoding='utf-8')
                self.assertIn("'project_environment.ps1'", source)
                self.assertIn('Invoke-ProjectEnvironment -ProjectRoot', source)


if __name__ == '__main__':
    unittest.main()
