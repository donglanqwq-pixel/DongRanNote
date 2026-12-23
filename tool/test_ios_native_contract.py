#!/usr/bin/env python3
"""Mock CLI contract tests, NOT Apple SDK/XCTest or device validation."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).with_name('verify_ios_native.sh')
OLD = 'AAAAAAAA-1111-2222-3333-AAAAAAAAAAAA'
NEW = 'BBBBBBBB-1111-2222-3333-BBBBBBBBBBBB'


class NativeScriptContract(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        (self.root / 'tool').mkdir()
        shutil.copyfile(SCRIPT, self.root / 'tool/verify_ios_native.sh')
        self.bin = self.root / 'bin'; self.bin.mkdir()
        self.events = self.root / 'calls.jsonl'
        self.inventory = self.root / 'inventory.json'
        self.inventory.write_text(json.dumps({'devices': {
            'com.apple.CoreSimulator.SimRuntime.iOS-9-3': [self.device(OLD)],
            'com.apple.CoreSimulator.SimRuntime.iOS-18-5': [self.device(NEW)],
        }}))
        self.env = dict(os.environ, PATH=f'{self.bin}:{os.environ["PATH"]}',
                        EVENTS=str(self.events), INVENTORY=str(self.inventory))
        self.env.pop('IOS_SIMULATOR_ID', None); self.env.pop('FLUTTER_BIN', None)
        self.stub('uname', "print('Darwin')")
        python = self.bin / 'python3'
        python.write_text(f'#!/bin/sh\nexec {sys.executable} -S "$@"\n')
        python.chmod(0o755)
        self.stub('flutter', "sys.exit(int(os.environ.get('FLUTTER_EXIT', '0'))) if 'build' in sys.argv else None")
        self.stub('xcodebuild', "sys.exit(int(os.environ.get('XCTEST_EXIT', '0'))) if 'test' in sys.argv else print('Xcode fixture')")
        self.stub('xcrun', """
if 'list' in sys.argv:
    print(Path(os.environ['INVENTORY']).read_text())
if 'bootstatus' in sys.argv:
    sys.exit(int(os.environ.get('BOOT_EXIT', '0')))
""")

    def device(self, udid, **extra):
        return dict(name='iPad fixture', udid=udid, isAvailable=True, state='Shutdown', **extra)

    def stub(self, name, body):
        path = self.bin / name
        path.write_text(f'#!{sys.executable} -S\nimport json, os, sys\nfrom pathlib import Path\n'
                        "with open(os.environ['EVENTS'], 'a') as stream:\n    stream.write(json.dumps(sys.argv) + '\\n')\n" + body + '\n')
        path.chmod(0o755)

    def tearDown(self): self.temp.cleanup()

    def run_script(self, *args):
        result = subprocess.run(['bash', 'tool/verify_ios_native.sh', *args], cwd=self.root,
                                env=self.env, capture_output=True, text=True, timeout=20)
        calls = [json.loads(line) for line in self.events.read_text().splitlines()] if self.events.exists() else []
        return result, calls

    def test_boot_precedes_simulator_build_and_xctest(self):
        result, calls = self.run_script()
        self.assertEqual(result.returncode, 0, result.stderr)
        boot = next(i for i,c in enumerate(calls) if 'bootstatus' in c)
        build = next(i for i,c in enumerate(calls) if 'build' in c)
        test = next(i for i,c in enumerate(calls) if 'test' in c)
        self.assertLess(boot, build); self.assertLess(build, test)
        self.assertIn(NEW, calls[boot])
        self.assertIn('CODE_SIGN_IDENTITY=-', calls[test])
        self.assertIn('iphonesimulator', calls[test])
        self.assertNotIn('-allowProvisioningUpdates', calls[test])
        self.assertFalse(any('iphoneos' in c for c in calls))

    def test_requested_available_device(self):
        self.env['IOS_SIMULATOR_ID'] = OLD
        result, calls = self.run_script()
        self.assertEqual(result.returncode, 0)
        self.assertIn(OLD, next(c for c in calls if 'bootstatus' in c))

    def test_invalid_requested_device_fails_without_fallback(self):
        self.env['IOS_SIMULATOR_ID'] = 'invalid'
        result, calls = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('bootstatus' in c or 'test' in c for c in calls))

    def test_no_available_ipad_fails(self):
        self.inventory.write_text('{"devices":{}}')
        result, calls = self.run_script()
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any('test' in c for c in calls))

    def test_boot_failure_blocks_tests(self):
        self.env['BOOT_EXIT'] = '7'
        result, calls = self.run_script()
        self.assertEqual(result.returncode, 7)
        self.assertFalse(any('build' in c or 'test' in c for c in calls))

    def test_build_failure_blocks_tests(self):
        self.env['FLUTTER_EXIT'] = '8'
        result, calls = self.run_script()
        self.assertEqual(result.returncode, 8)
        self.assertFalse(any('test' in c for c in calls))

    def test_xctest_failure_is_not_masked_by_tee(self):
        self.env['XCTEST_EXIT'] = '65'
        result, _ = self.run_script()
        self.assertEqual(result.returncode, 65)
        self.assertTrue(list(self.root.glob('artifacts/reports/verification/*/tests.log')))

    def test_help_does_not_run_any_tools(self):
        result, calls = self.run_script('--help')
        self.assertEqual(result.returncode, 0)
        self.assertEqual(calls, [])

    def test_unknown_argument_is_rejected(self):
        result, calls = self.run_script('--no-tests')
        self.assertEqual(result.returncode, 2)
        self.assertEqual(calls, [])

    def test_non_mac_fails_without_claiming_execution(self):
        self.stub('uname', "print('Linux')")
        result, calls = self.run_script()
        self.assertEqual(result.returncode, 2)
        self.assertEqual(len(calls), 1)


if __name__ == '__main__': unittest.main(verbosity=2)
