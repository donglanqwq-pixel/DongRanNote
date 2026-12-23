"""Exercise preview control flow with mocked process/network operations only."""

import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
PROBE = r'''
param($Target, $Candidate, $Previous, $Python, $Mode, [switch]$Execute)
$ErrorActionPreference = 'Stop'
$global:previewTest = @{
    events = [Collections.Generic.List[string]]::new()
    launches = [Collections.Generic.List[object]]::new()
    live = @()
    source = ('a' * 64)
    calls = 0
}
function New-TestProcess($Id) {
    $value = [pscustomobject]@{
        Id = $Id; HasExited = $false; Handle = 1
        StartTime = [datetime]'2026-11-20T10:00:00Z'
    }
    $value | Add-Member ScriptMethod WaitForExit { param($Timeout) $this.HasExited }
    return $value
}
$global:previewTest.old = New-TestProcess 71001
$bind = if ($Mode -eq 'loopback') { '127.0.0.1' } else { '0.0.0.0' }
if ($Mode -notlike 'none*') {
    $global:previewTest.live = @([pscustomobject]@{LocalPort=8100; LocalAddress=$bind; OwningProcess=71001})
}
if ($Mode -eq 'multiple') {
    $global:previewTest.live += [pscustomobject]@{LocalPort=8100; LocalAddress='::'; OwningProcess=71009}
}
function global:Get-NetTCPConnection {
    param($State)
    $global:previewTest.calls++
    if ($Mode -eq 'none-race' -and $global:previewTest.calls -gt 1) {
        return [pscustomobject]@{LocalPort=8100; LocalAddress='0.0.0.0'; OwningProcess=71009}
    }
    return $global:previewTest.live
}
function global:Get-CimInstance {
    param($ClassName, $Filter)
    $command = '"{0}" -m http.server 8100 --bind {1} --directory "{2}"' -f $Python, $bind, $Previous
    if ($Mode -eq 'foreign') { $command = 'another service' }
    return [pscustomobject]@{
        Name='python.exe'; ExecutablePath=$Python; CommandLine=$command
        CreationDate=$global:previewTest.old.StartTime
    }
}
function global:Get-Process {
    param($Id)
    if ($Id -ne 71001) { throw 'Unexpected process lookup' }
    return $global:previewTest.old
}
function global:Invoke-RestMethod {
    param($Uri, $TimeoutSec)
    return [pscustomobject]@{source_sha256=$global:previewTest.source}
}
function global:Start-Process {
    param($FilePath, $ArgumentList, $WindowStyle, [switch]$PassThru,
          $RedirectStandardOutput, $RedirectStandardError)
    $directory = $ArgumentList[-1].Trim('"')
    $global:previewTest.events.Add("start:$directory")
    $global:previewTest.launches.Add([pscustomobject]@{
        executable=$FilePath; arguments=$ArgumentList; window=$WindowStyle
    })
    if ($Mode -eq 'switch-failure' -and $directory -eq $Candidate) {
        throw 'Synthetic launch failure'
    }
    $id = if ($directory -eq $Previous) { 71003 } else { 71002 }
    $global:previewTest.new = New-TestProcess $id
    $global:previewTest.live = @([pscustomobject]@{
        LocalPort=8100; LocalAddress=$ArgumentList[4]; OwningProcess=$id
    })
    $global:previewTest.source = if ($directory -eq $Previous) { 'a' * 64 } else { 'b' * 64 }
    if ($Mode -eq 'none-health-failure') { $global:previewTest.source = 'c' * 64 }
    return $global:previewTest.new
}
function global:Stop-Process {
    param($InputObject)
    $global:previewTest.events.Add("stop:$($InputObject.Id)")
    $InputObject.HasExited = $true
    $global:previewTest.live = @()
}
try {
    $plan = @(& $Target -OutputDirectory $Candidate -PythonBin $Python -Execute:$Execute)
    $success = $true
    $failure = $null
} catch {
    $plan = @()
    $success = $false
    $failure = $_.Exception.Message
}
[pscustomobject]@{
    success=$success; error=$failure; plan=$plan
    events=@($global:previewTest.events); launches=@($global:previewTest.launches)
    live=@($global:previewTest.live)
} | ConvertTo-Json -Depth 8 -Compress
'''


@unittest.skipUnless(shutil.which('pwsh'), 'PowerShell 7 is required')
class PreviewScriptTests(unittest.TestCase):
    def setUp(self):
        folder = ROOT / 'build/tool-temp/web-preview-script-tests'
        folder.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=folder)
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.candidate = self.build('new preview', 'b')
        self.previous = self.build('previous preview', 'a')
        self.probe = self.base / 'probe.ps1'
        self.probe.write_text(PROBE, encoding='utf-8')

    def build(self, name, digest):
        folder = self.base / name
        folder.mkdir()
        for name in ['index.html', 'main.dart.js', 'offline-manifest.json']:
            (folder / name).write_text('fixture', encoding='utf-8')
        (folder / 'build-provenance.json').write_text(
            json.dumps({'source_sha256': digest * 64}), encoding='utf-8')
        return folder

    def run_case(self, mode, execute=False):
        command = ['pwsh', '-NoProfile', '-File', str(self.probe),
                   '-Target', str(ROOT / 'tool/switch_web_preview.ps1'),
                   '-Candidate', str(self.candidate), '-Previous', str(self.previous),
                   '-Python', sys.executable, '-Mode', mode]
        if execute:
            command.append('-Execute')
        result = subprocess.run(command, capture_output=True, text=True,
                                encoding='utf-8', timeout=25)
        self.assertEqual(result.returncode, 0, result.stderr)
        return json.loads(result.stdout)

    def test_missing_service_dry_run_plans_lan_start_without_side_effects(self):
        result = self.run_case('none')
        self.assertTrue(result['success'], result['error'])
        self.assertEqual(result['events'], [])
        self.assertEqual(result['plan'][0]['Mode'], 'start')
        self.assertEqual(result['plan'][0]['BindAddress'], '0.0.0.0')
        self.assertIsNone(result['plan'][0]['CurrentPid'])

    def test_missing_service_starts_checked_candidate_with_quoted_path(self):
        result = self.run_case('none', execute=True)
        self.assertTrue(result['success'], result['error'])
        self.assertEqual(result['events'], [f'start:{self.candidate}'])
        self.assertEqual(result['launches'][0]['arguments'][4], '0.0.0.0')
        self.assertEqual(result['launches'][0]['arguments'][-1], f'"{self.candidate}"')
        self.assertEqual(result['launches'][0]['window'], 'Hidden')

    def test_missing_service_health_failure_stops_only_its_own_candidate(self):
        result = self.run_case('none-health-failure', execute=True)
        self.assertFalse(result['success'])
        self.assertEqual(result['events'], [f'start:{self.candidate}', 'stop:71002'])
        self.assertEqual(result['live'], [])

    def test_listener_appearing_after_preflight_is_not_stopped_or_replaced(self):
        result = self.run_case('none-race', execute=True)
        self.assertFalse(result['success'])
        self.assertEqual(result['events'], [])
        self.assertIn('已被其他进程占用', result['error'])

    def test_foreign_or_multiple_listeners_are_never_modified(self):
        for mode in ['foreign', 'multiple']:
            with self.subTest(mode=mode):
                result = self.run_case(mode, execute=True)
                self.assertFalse(result['success'])
                self.assertEqual(result['events'], [])

    def test_verified_existing_service_dry_run_does_not_change_it(self):
        result = self.run_case('existing')
        self.assertTrue(result['success'], result['error'])
        self.assertEqual(result['plan'][0]['Mode'], 'switch')
        self.assertEqual(result['events'], [])

    def test_switch_preserves_existing_ipv4_binding(self):
        for mode, binding in [('existing', '0.0.0.0'), ('loopback', '127.0.0.1')]:
            with self.subTest(binding=binding):
                result = self.run_case(mode, execute=True)
                self.assertTrue(result['success'], result['error'])
                self.assertEqual(result['events'], ['stop:71001', f'start:{self.candidate}'])
                self.assertEqual(result['live'][0]['LocalAddress'], binding)

    def test_switch_failure_restores_previous_directory_and_binding(self):
        result = self.run_case('switch-failure', execute=True)
        self.assertFalse(result['success'])
        self.assertEqual(result['events'], ['stop:71001', f'start:{self.candidate}',
                                            f'start:{self.previous}'])
        self.assertEqual(result['live'][0]['OwningProcess'], 71003)
        self.assertIn('已恢复旧版本', result['error'])


if __name__ == '__main__':
    unittest.main()
