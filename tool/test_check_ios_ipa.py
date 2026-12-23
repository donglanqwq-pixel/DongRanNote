"""IPA inventory and Mac command contract checks, without real signing material."""

import io
import json
import plistlib
import stat
import subprocess
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import patch
from zipfile import ZipFile, ZipInfo

import check_ios_ipa as checker


BUNDLE = 'com.donglan.dongrannote'
APP = 'Payload/Runner.app/'


class IpaCheck(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.directory = Path(temp.name)

    def fixture(self, name, build, *, signed=True, bundle=BUNDLE, font=None, entry=None):
        path = self.directory / f'{name}.ipa'
        with ZipFile(path, 'w') as zip_file:
            zip_file.writestr(APP + 'Info.plist', plistlib.dumps({
                'CFBundleIdentifier': bundle,
                'CFBundleVersion': str(build),
                'CFBundleShortVersionString': '0.3.2',
            }))
            prefix = APP + 'Frameworks/App.framework/flutter_assets/'
            zip_file.writestr(prefix + 'AssetManifest.bin', b'manifest')
            if signed:
                zip_file.writestr(APP + '_CodeSignature/CodeResources', str(build))
            if font:
                zip_file.writestr(prefix + font, b'font')
            if entry:
                zip_file.writestr(entry, b'unexpected')
        return path

    def command(self, path, *args):
        output = io.StringIO()
        with patch.object(sys, 'argv', ['check_ios_ipa.py', str(path), *map(str, args)]), redirect_stdout(output):
            result = checker.main()
        return result, json.loads(output.getvalue())

    def signed_result(self, old, new, *, new_prefix='LEGACYPFX', new_team='TEAM000001', error=False):
        verified = []
        extracted = []

        def codesign(arguments, **options):
            self.assertEqual(arguments[0], '/usr/bin/codesign')
            self.assertEqual(options, {'capture_output': True, 'check': True, 'timeout': 90})
            app = Path(arguments[-1])
            extracted.append(app)
            self.assertTrue(app.is_dir())
            self.assertEqual(app.name, 'Runner.app')
            build = (app / '_CodeSignature/CodeResources').read_text()
            if '--verify' in arguments:
                self.assertEqual(arguments[1:-1], ['--verify', '--deep', '--strict'])
                if error and build == '8':
                    raise subprocess.CalledProcessError(1, arguments, stderr=b'PRIVATE_MARKER')
                verified.append(build)
                payload = b''
            else:
                self.assertEqual(verified[-1], build)
                self.assertEqual(arguments[1:-1], ['--display', '--entitlements', '-', '--xml'])
                payload = plistlib.dumps({
                    'application-identifier': (new_prefix if build == '8' else 'LEGACYPFX') + '.' + BUNDLE,
                    'com.apple.developer.team-identifier': new_team if build == '8' else 'TEAM000001',
                })
            return subprocess.CompletedProcess(arguments, 0, payload, b'')

        with patch.object(checker.sys, 'platform', 'darwin'), patch.object(checker.subprocess, 'run', codesign):
            result = self.command(new, '--previous-signed-ipa', old)
        self.assertTrue(all(not app.exists() for app in extracted))
        return result

    def test_inventory_does_not_mistake_code_resources_for_signing(self):
        new = self.fixture('unsigned', 8, signed=False)
        result, report = self.command(new, '--newer-than', 7)
        self.assertEqual(result, 0)
        self.assertEqual(report['scope'], 'inventory')
        self.assertFalse(report['signature_resources_present'])

    def test_web_text_font_or_older_build_fails(self):
        new = self.fixture('with-font', 7, font='assets/fonts/NotoSansSC-Regular.ttf')
        result, report = self.command(new, '--newer-than', 7)
        self.assertEqual(result, 1)
        self.assertEqual(len(report['failures']), 2)

    def test_unsigned_previous_and_candidate_stop_before_codesign(self):
        old = self.fixture('unsigned-old', 7, signed=False)
        new = self.fixture('unsigned-new', 8, signed=False)
        with patch.object(checker, '_signed_identity') as native:
            result, report = self.command(new, '--previous-signed-ipa', old)
        native.assert_not_called()
        self.assertEqual(result, 1)
        self.assertEqual(len(report['failures']), 2)

    def test_wrong_bundle_or_build_stops_before_codesign(self):
        old = self.fixture('other', 9, bundle='example.different')
        new = self.fixture('current', 8)
        with patch.object(checker, '_signed_identity') as native:
            result, report = self.command(new, '--previous-signed-ipa', old)
        native.assert_not_called()
        self.assertEqual(result, 1)
        self.assertEqual(len(report['failures']), 2)

    def test_mac_is_required_for_identity_comparison(self):
        old = self.fixture('old', 7)
        new = self.fixture('new', 8)
        with patch.object(checker.sys, 'platform', 'win32'), patch.object(checker, '_signed_identity') as native:
            result, report = self.command(new, '--previous-signed-ipa', old)
        native.assert_not_called()
        self.assertEqual(result, 1)
        self.assertIn('macOS', report['failures'][0])

    def test_same_signed_identity_and_newer_build_pass(self):
        result, report = self.signed_result(self.fixture('old', 7), self.fixture('new', 8))
        self.assertEqual(result, 0)
        self.assertEqual(report['scope'], 'signed_upgrade_identity')
        self.assertTrue(report['passed'])
        self.assertNotIn('LEGACYPFX', repr(report))

    def test_same_bundle_different_prefix_or_team_is_rejected(self):
        old, new = self.fixture('old', 7), self.fixture('new', 8)
        for options, error in [({'new_prefix': 'OTHER'}, 'application-identifier'),
                               ({'new_team': 'TEAM000002'}, 'Signed Team')]:
            with self.subTest(options=options):
                result, report = self.signed_result(old, new, **options)
                self.assertEqual(result, 1)
                self.assertIn(error, report['failures'][0])

    def test_rejected_signature_skips_entitlements_and_hides_raw_tool_output(self):
        result, report = self.signed_result(self.fixture('old', 7), self.fixture('new', 8), error=True)
        self.assertEqual(result, 1)
        self.assertEqual(report['failures'], ['Candidate app signature did not verify'])
        self.assertNotIn('PRIVATE_MARKER', repr(report))

    def test_no_dubious_paths_or_symlinks_are_expanded(self):
        link = ZipInfo(APP + 'link')
        link.create_system = 3
        link.external_attr = (stat.S_IFLNK | 0o777) << 16
        for number, entry in enumerate([APP + '../outside', link, APP + 'info.plist']):
            with self.subTest(entry=entry):
                candidate = self.fixture(f'unsafe-{number}', 8, entry=entry)
                with patch.object(checker, '_run_apple_tool') as native, self.assertRaisesRegex(ValueError, 'unsafe'):
                    checker._signed_identity(candidate, BUNDLE, 'Candidate')
                native.assert_not_called()


if __name__ == '__main__':
    unittest.main(verbosity=2)
