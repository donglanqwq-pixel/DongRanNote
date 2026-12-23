#!/usr/bin/env python3
"""Synthetic bundle tests: these do NOT build, sign, or validate iOS runtime behavior."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import stat
import struct
import tempfile
import unittest
import zipfile

from package_unsigned_ios import PackageError, package_app


class UnsignedPackagingTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.app = self.root / 'Runner.app'
        self.app.mkdir()
        self.info = {'CFBundlePackageType': 'APPL', 'CFBundleIdentifier': 'test.dongran.notes',
                     'CFBundleExecutable': 'Runner', 'CFBundleSupportedPlatforms': ['iPhoneOS'],
                     'DTPlatformName': 'iphoneos', 'CFBundleShortVersionString': '0.3.0',
                     'CFBundleVersion': '3'}
        self.write_info()
        # Synthetic header, intentionally not a runnable Mach-O binary.
        (self.app / 'Runner').write_bytes(struct.pack('<8I', 0xFEEDFACF, 0x0100000C, 0, 2, 0, 0, 0, 0))
        (self.app / 'Runner').chmod(0o755)
        self.out = self.root / 'dist' / 'DongRanNote-unsigned.ipa'

    def tearDown(self):
        self.temp.cleanup()

    def write_info(self):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(self.info))

    def package(self):
        return package_app(self.app, self.out, 'a' * 40)

    def test_manifest_archive_checksum_and_permissions(self):
        report = self.package()
        self.assertFalse(report['installable_without_signing'])
        self.assertFalse(report['signed_by_this_tool'])
        self.assertFalse(report['device_tested'])
        self.assertEqual(report['native_test_status'], 'not-run-by-packager')
        self.assertEqual(report['source_commit'], 'a' * 40)
        self.assertEqual(report['sha256'], hashlib.sha256(self.out.read_bytes()).hexdigest())
        self.assertEqual(json.loads(self.out.with_suffix('.ipa.json').read_text()), report)
        self.assertIn(report['sha256'], self.out.with_suffix('.ipa.sha256').read_text())
        with zipfile.ZipFile(self.out) as archive:
            self.assertIsNone(archive.testzip())
            self.assertTrue(archive.getinfo('Payload/Runner.app/Runner').external_attr >> 16 & 0o111)
            self.assertEqual(plistlib.loads(archive.read('Payload/Runner.app/Info.plist')), self.info)

    def test_preserves_internal_symlink(self):
        (self.app / 'asset').write_text('fixture')
        (self.app / 'linked').symlink_to('asset')
        self.package()
        with zipfile.ZipFile(self.out) as archive:
            item = archive.getinfo('Payload/Runner.app/linked')
            self.assertTrue(stat.S_ISLNK(item.external_attr >> 16))
            self.assertEqual(archive.read(item), b'asset')

    def test_rejects_missing_app(self):
        with self.assertRaises(PackageError):
            package_app(self.root / 'Missing.app', self.out)

    def test_rejects_missing_plist(self):
        (self.app / 'Info.plist').unlink()
        with self.assertRaises(PackageError): self.package()

    def test_rejects_invalid_plist(self):
        (self.app / 'Info.plist').write_text('not a plist')
        with self.assertRaises(PackageError): self.package()

    def test_rejects_non_dictionary_plist(self):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(['bad']))
        with self.assertRaises(PackageError): self.package()

    def test_rejects_simulator_bundle(self):
        self.info['CFBundleSupportedPlatforms'] = ['iPhoneSimulator']; self.write_info()
        with self.assertRaises(PackageError): self.package()

    def test_rejects_simulator_platform_name(self):
        self.info['DTPlatformName'] = 'iphonesimulator'; self.write_info()
        with self.assertRaises(PackageError): self.package()

    def test_rejects_invalid_executable_names(self):
        for name in ('../Runner', '.', '', 'dir/Runner', 'dir\\Runner'):
            with self.subTest(name=name):
                self.info['CFBundleExecutable'] = name; self.write_info()
                with self.assertRaises(PackageError): self.package()

    def test_rejects_lost_executable_bit(self):
        (self.app / 'Runner').chmod(0o644)
        with self.assertRaises(PackageError): self.package()

    def test_rejects_text_instead_of_macho(self):
        (self.app / 'Runner').write_text('not a binary' * 4)
        with self.assertRaises(PackageError): self.package()

    def test_rejects_truncated_binary(self):
        (self.app / 'Runner').write_bytes(b'\xcf\xfa\xed\xfe')
        with self.assertRaises(PackageError): self.package()

    def test_rejects_x86_binary(self):
        (self.app / 'Runner').write_bytes(struct.pack('<8I', 0xFEEDFACF, 0x01000007, 0, 2, 0, 0, 0, 0))
        with self.assertRaises(PackageError): self.package()

    def test_rejects_missing_identifier(self):
        del self.info['CFBundleIdentifier']; self.write_info()
        with self.assertRaises(PackageError): self.package()

    def test_rejects_signing_material(self):
        for name in ('embedded.mobileprovision', 'private.p12', 'key.p8', 'private.key'):
            with self.subTest(name=name):
                file = self.app / name; file.write_text('fixture')
                with self.assertRaises(PackageError): self.package()
                file.unlink()

    def test_rejects_escape_and_broken_links(self):
        for target in ('../outside', '/etc/passwd', 'missing'):
            with self.subTest(target=target):
                link = self.app / 'escape'; link.symlink_to(target)
                with self.assertRaises(PackageError): self.package()
                link.unlink()

    def test_rejects_symlink_app(self):
        alias = self.root / 'Alias.app'; alias.symlink_to(self.app, target_is_directory=True)
        with self.assertRaises(PackageError): package_app(alias, self.out)

    def test_rejects_output_inside_source(self):
        with self.assertRaises(PackageError): package_app(self.app, self.app / 'bad.ipa')

    def test_rejects_incorrect_output_extension(self):
        with self.assertRaises(PackageError): package_app(self.app, self.root / 'bad.zip')

    def test_failure_preserves_existing_output(self):
        self.out.parent.mkdir(); self.out.write_bytes(b'previous archive')
        (self.app / 'Runner').unlink()
        with self.assertRaises(PackageError): self.package()
        self.assertEqual(self.out.read_bytes(), b'previous archive')
        self.assertFalse(list(self.out.parent.glob('.unsigned-*')))

    def test_preserves_unicode_resource_name(self):
        (self.app / '冬冉.txt').write_text('hello', encoding='utf-8')
        self.package()
        with zipfile.ZipFile(self.out) as archive:
            self.assertEqual(archive.read('Payload/Runner.app/冬冉.txt'), b'hello')


if __name__ == '__main__':
    unittest.main(verbosity=2)
