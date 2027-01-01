"""Offline checks for official-source staging and the Runner link contract."""

import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import sys
import tarfile
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest.mock import MagicMock, patch
from zipfile import ZipFile, ZipInfo

import apple_sdk_build as production
import prepare_apple_sync as prepare


class AppleSyncPreparation(unittest.TestCase):
    def setUp(self):
        directory = prepare.PROJECT / 'build/tool-temp'
        directory.mkdir(parents=True, exist_ok=True)
        temporary = tempfile.TemporaryDirectory(dir=directory, prefix='apple-sync-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def source(self, extra=None, *, include_script=True):
        archive = self.root / 'official-source.zip'
        with ZipFile(archive, 'w') as z:
            z.writestr('packages/globalsend_core/CMakeLists.txt', 'cmake_minimum_required(VERSION 3.20)\n')
            if include_script:
                z.writestr(prepare.SDK_SCRIPT, 'param()\n# upstream build entry\n')
            z.writestr('packages/globalsend_core/bindings/dart/pubspec.yaml', 'name: globalsend_native')
            if extra is not None:
                if isinstance(extra, str):
                    # ZipInfo's Windows constructor normalizes backslashes;
                    # retain the raw member name to exercise hostile archives.
                    info = ZipInfo()
                    info.filename = extra
                    info.orig_filename = extra
                    extra = info
                z.writestr(extra, 'unexpected')
        return archive

    def framework(self, *, architectures=None, archive_missing=False):
        framework = self.root / 'SDK with spaces' / 'GlobalSendCore.xcframework'
        libraries = []
        for identifier, variant, archs in (
            ('ios-arm64', None, ['arm64']),
            ('ios-arm64_x86_64-simulator', 'simulator', ['arm64', 'x86_64']),
        ):
            directory = framework / identifier
            headers = directory / 'Headers'
            headers.mkdir(parents=True)
            (headers / 'GlobalSendCore.h').write_text('// public header', encoding='utf-8')
            if not archive_missing:
                (directory / 'libGlobalSendCore.a').write_bytes(b'!<arch>\nfixture')
            row = dict(LibraryIdentifier=identifier, LibraryPath='libGlobalSendCore.a',
                       HeadersPath='Headers', SupportedPlatform='ios',
                       SupportedArchitectures=architectures or archs)
            if variant is not None:
                row['SupportedPlatformVariant'] = variant
            libraries.append(row)
        with (framework / 'Info.plist').open('wb') as target:
            plistlib.dump(dict(AvailableLibraries=libraries), target)
        return framework

    def command(self, *args):
        output = io.StringIO()
        with patch.object(prepare, 'PROJECT', self.root), \
                patch.object(sys, 'argv', ['prepare_apple_sync.py', *map(str, args)]), \
                redirect_stdout(output):
            prepare.main()
        return json.loads(output.getvalue())

    def test_bundled_source_has_current_abi_and_offline_https_dependencies(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        prepare.validate_bundle(bundle)
        dependency_root = 'artifacts/downloads/cpp-sdk/https-deps/'
        with ZipFile(bundle) as archive:
            with tarfile.open(fileobj=io.BytesIO(archive.read(
                    dependency_root + 'curl-8.23.0.tar.xz'))) as source:
                self.assertIn('curl-8.23.0/CMakeLists.txt', source.getnames())
            with tarfile.open(fileobj=io.BytesIO(archive.read(
                    dependency_root + 'mbedtls-4.1.2.tar.bz2'))) as source:
                names = set(source.getnames())
                for name in ('CMakeLists.txt', 'framework/CMakeLists.txt',
                             'tf-psa-crypto/CMakeLists.txt',
                             'tf-psa-crypto/framework/CMakeLists.txt'):
                    self.assertIn('mbedtls-4.1.2/' + name, names)

    def test_staged_peer_tls_keeps_mapped_data_alive_with_an_explicit_objc_type(self):
        output = self.root / 'staging-peer-tls'
        output.mkdir()
        source = prepare.extract_source(prepare.PROJECT / prepare.BUNDLED_SOURCE, output)
        peer_tls = (source / production.CORE / 'src/platform/apple_peer_tls.mm').read_text(
            encoding='utf-8')
        self.assertIn(
            '__attribute__((objc_precise_lifetime)) dispatch_data_t const mapped =\n'
            '        dispatch_data_create_map(read->data, &bytes, &received);', peer_tls)
        self.assertIn('std::memcpy(output, bytes, received);', peer_tls)
        for path in (source / production.CORE / 'src').rglob('*'):
            if path.suffix not in ('.mm', '.m', '.cpp', '.h'):
                continue
            with self.subTest(source=path.relative_to(source)):
                self.assertNotRegex(path.read_text(encoding='utf-8'),
                                    r'objc_precise_lifetime\)\)\s+(?:const\s+)?auto\b')

    def test_bundle_requires_new_production_sync_and_peer_inputs(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        for relative in ('src/folder/pair_stream.cpp', 'src/folder/pair_store.cpp',
                         'src/transfer/pair_stream_channel.cpp'):
            member = production.CORE + '/' + relative
            self.assertIn(member, production.REQUIRED_FILES)
            with self.subTest(member=member), ZipFile(bundle) as original:
                stripped = self.root / 'missing-production-input.zip'
                with ZipFile(stripped, 'w') as target:
                    for entry in original.infolist():
                        if entry.filename != member:
                            target.writestr(entry, original.read(entry))
                with self.assertRaisesRegex(ValueError, 'Incomplete Apple SDK'):
                    prepare.validate_bundle(stripped)

    def test_required_account_and_file_exports_remain_in_official_source(self):
        with ZipFile(prepare.PROJECT / prepare.BUNDLED_SOURCE) as archive:
            declarations = '\n'.join(archive.read(name).decode('utf-8')
                                     for name in archive.namelist()
                                     if name.startswith(production.CORE + '/include/globalsend/')
                                     and name.endswith('.h'))
            implementations = '\n'.join(archive.read(name).decode('utf-8')
                                        for name in archive.namelist()
                                        if name.startswith(production.CORE + '/src/')
                                        and name.endswith('.cpp'))
        for symbol in prepare.REQUIRED_EXPORTS:
            with self.subTest(symbol=symbol):
                self.assertRegex(declarations, r'\b' + symbol + r'\s*\(')
                self.assertRegex(implementations, r'\b' + symbol + r'\s*\(')

    def test_object_exchange_exports_and_apple_production_link_are_required(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        cases = [(production.CORE + '/src/' + source, symbol.encode())
                 for symbol, _, source in prepare.OBJECT_EXPORT_SOURCES]
        cases.append((production.CORE + '/CMakeLists.txt',
                      b'GS_HAS_FOLDER_MANIFEST=1 GS_OBJECT_ONLY=1'))
        for member, token in cases:
            with self.subTest(member=member), ZipFile(bundle) as archive:
                original_read = archive.read

                def read(name, *args, **kwargs):
                    content = original_read(name, *args, **kwargs)
                    return content.replace(token, b'removed_object_support') if name == member else content

                with patch.object(archive, 'read', side_effect=read), \
                        patch.object(prepare, 'ZipFile', return_value=archive), \
                        self.assertRaises(ValueError):
                    prepare.validate_bundle(bundle)

    def test_image_edit_exports_and_production_inputs_are_required(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        for symbol in ('gs_image_edit_turn_bind', 'gs_object_turn_read',
                       'gs_object_turn_reply', 'gs_object_turn_close',
                       'gs_center_send_listed_object_frame_apple',
                       'gs_center_device_catalog_list', 'gs_center_peer_status_refresh',
                       'gs_center_peer_is_denied'):
            self.assertIn(symbol, prepare.REQUIRED_EXPORTS)
        for relative in prepare.IMAGE_EDIT_REQUIRED_FILES:
            member = production.CORE + '/' + relative
            with self.subTest(member=member), ZipFile(bundle) as archive:
                stripped = self.root / 'missing-image-edit-input.zip'
                with ZipFile(stripped, 'w') as target:
                    for entry in archive.infolist():
                        if entry.filename != member:
                            target.writestr(entry, archive.read(entry))
                with self.assertRaisesRegex(ValueError, 'Incomplete Apple SDK'):
                    prepare.validate_bundle(stripped)
        for symbol, header, implementation in prepare.IMAGE_EDIT_EXPORT_SOURCES:
            for member, reason in (
                (production.CORE + '/include/globalsend/' + header, 'public declaration'),
                (production.CORE + '/src/' + implementation, 'implementation'),
            ):
                with self.subTest(symbol=symbol, member=member), ZipFile(bundle) as archive:
                    original_read = archive.read

                    def read(name, *args, **kwargs):
                        content = original_read(name, *args, **kwargs)
                        if name == member:
                            return content.replace(symbol.encode(), b'removed_image_edit_export')
                        return content

                    with patch.object(archive, 'read', side_effect=read), \
                            patch.object(prepare, 'ZipFile', return_value=archive), \
                            self.assertRaisesRegex(ValueError, reason + ': ' + symbol):
                        prepare.validate_bundle(bundle)

    def update_source(self, *, previous_abi=False):
        source = self.root / 'new-official.zip'
        with ZipFile(prepare.PROJECT / prepare.BUNDLED_SOURCE) as original, \
                ZipFile(source, 'w') as target:
            for entry in original.infolist():
                if entry.filename.startswith(production.DOWNLOADS + '/'):
                    continue
                content = original.read(entry)
                if entry.filename == production.CORE + '/src/platform/apple_peer_tls.mm':
                    content = content.replace(
                        b'__attribute__((objc_precise_lifetime)) dispatch_data_t const mapped =',
                        b'__attribute__((objc_precise_lifetime)) const auto mapped =')
                if previous_abi and entry.filename == production.CORE + '/include/globalsend/gs.h':
                    content = content.replace(b'0x0001008b', b'0x0001008a')
                target.writestr(entry, content)
        return source

    def test_update_bundle_adds_only_fixed_downloads_and_preserves_official_source(self):
        previous = prepare.PROJECT / prepare.BUNDLED_SOURCE
        source = self.update_source()
        destination = self.root / prepare.BUNDLED_SOURCE
        destination.parent.mkdir(parents=True)
        shutil.copyfile(previous, destination)
        with patch.object(prepare, 'PROJECT', self.root):
            prepare.update_bundle(source)
            prepare.update_bundle(source)  # Repeating the import adds no duplicate members.
        prepare.validate_bundle(destination)
        with ZipFile(source) as official, ZipFile(destination) as updated, ZipFile(previous) as old:
            expected = {name for name in production.REQUIRED_FILES
                        if Path(name).parent.as_posix() == production.DOWNLOADS}
            self.assertEqual(set(updated.namelist()) - set(official.namelist()), expected)
            self.assertEqual(len(updated.namelist()), len(set(updated.namelist())))
            for entry in official.infolist():
                content = official.read(entry)
                if entry.filename == production.CORE + '/src/platform/apple_peer_tls.mm':
                    content = content.replace(
                        b'__attribute__((objc_precise_lifetime)) const auto mapped =',
                        b'__attribute__((objc_precise_lifetime)) dispatch_data_t const mapped =')
                self.assertEqual(updated.read(entry.filename), content)
                actual = updated.getinfo(entry.filename)
                self.assertEqual(actual.external_attr, entry.external_attr)
                self.assertEqual(actual.date_time, entry.date_time)
                self.assertEqual(actual.compress_type, entry.compress_type)
            for name in expected:
                self.assertEqual(updated.read(name), old.read(name))

    def test_update_bundle_failed_validation_keeps_original(self):
        source = self.update_source(previous_abi=True)
        destination = self.root / prepare.BUNDLED_SOURCE
        destination.parent.mkdir(parents=True)
        shutil.copyfile(prepare.PROJECT / prepare.BUNDLED_SOURCE, destination)
        original = destination.read_bytes()
        with patch.object(prepare, 'PROJECT', self.root), \
                self.assertRaisesRegex(ValueError, 'Expected Apple SDK ABI 1.139'):
            prepare.update_bundle(source)
        self.assertEqual(destination.read_bytes(), original)

    def test_update_bundle_missing_download_source_keeps_original(self):
        source = self.update_source()
        destination = self.root / prepare.BUNDLED_SOURCE
        destination.parent.mkdir(parents=True)
        shutil.copyfile(source, destination)
        original = destination.read_bytes()
        with patch.object(prepare, 'PROJECT', self.root), self.assertRaises(KeyError):
            prepare.update_bundle(source)
        self.assertEqual(destination.read_bytes(), original)

    def test_dispatch_changes_export_has_a_public_declaration_and_linked_implementation(self):
        symbol = 'gs_batch_sync_dispatch_changes'
        self.assertIn(symbol, prepare.REQUIRED_EXPORTS)
        with ZipFile(prepare.PROJECT / prepare.BUNDLED_SOURCE) as archive:
            header = archive.read(production.CORE + '/include/globalsend/gs_dispatch.h').decode()
            implementation = archive.read(production.CORE + '/src/batch_dispatch_runtime_abi.cpp').decode()
            cmake = archive.read(production.CORE + '/CMakeLists.txt').decode()
        self.assertIn('GS_API gs_status ' + symbol + '(', header)
        self.assertIn('extern "C" gs_status ' + symbol + '(', implementation)
        self.assertIn('target_sources(globalsend_sdk PRIVATE src/batch_dispatch_runtime_abi.cpp)', cmake)

    def test_hint_exports_have_public_declarations_and_linked_implementations(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        with ZipFile(bundle) as archive:
            cmake = archive.read(production.CORE + '/CMakeLists.txt').decode()
            for symbol, header, implementation in prepare.HINT_EXPORT_SOURCES:
                with self.subTest(symbol=symbol):
                    self.assertIn(symbol, prepare.REQUIRED_EXPORTS)
                    self.assertIn('GS_API gs_status ' + symbol + '(', archive.read(
                        production.CORE + '/include/globalsend/' + header).decode())
                    self.assertIn('gs_status ' + symbol + '(', archive.read(
                        production.CORE + '/src/' + implementation).decode())
                    self.assertRegex(cmake, r'(?:add_library|target_sources)\(globalsend_sdk\s+'
                                     r'[^)]*\bsrc/' + implementation.replace('.', r'\.') + r'\b')

    def test_missing_hint_declaration_or_implementation_fails_source_validation(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        for symbol, header, implementation in prepare.HINT_EXPORT_SOURCES:
            for member, reason in (
                (production.CORE + '/include/globalsend/' + header, 'public declaration'),
                (production.CORE + '/src/' + implementation, 'implementation'),
            ):
                with self.subTest(symbol=symbol, member=member), ZipFile(bundle) as archive:
                    original_read = archive.read

                    def read(name, *args, **kwargs):
                        content = original_read(name, *args, **kwargs)
                        if name == member:
                            return content.replace(symbol.encode(), b'removed_hint_export')
                        return content

                    with patch.object(archive, 'read', side_effect=read), \
                            patch.object(prepare, 'ZipFile', return_value=archive), \
                            self.assertRaisesRegex(ValueError, reason + ': ' + symbol):
                        prepare.validate_bundle(bundle)

    def test_bundle_does_not_require_sdk_acceptance_programs_or_scripts(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        stripped = self.root / 'production-source.zip'
        removed = []
        with ZipFile(bundle) as original, ZipFile(stripped, 'w') as target:
            for entry in original.infolist():
                name = entry.filename
                filename = Path(name).name.lower()
                if (name == prepare.SDK_SCRIPT or name.startswith(('test/', 'tests/'))
                        or '/test/' in name or '/tests/' in name
                        or 'probe' in filename or filename.startswith('test-')):
                    removed.append(name)
                    continue
                target.writestr(entry, original.read(entry))
        self.assertTrue(removed)
        prepare.validate_bundle(stripped)

    def test_bundle_abi_accepts_upper_and_lowercase_hex_and_rejects_previous_abi(self):
        bundle = prepare.PROJECT / prepare.BUNDLED_SOURCE
        header_name = 'packages/globalsend_core/include/globalsend/gs.h'
        for value, accepted in (('0X0001008B', True), ('0x0001008b', True),
                                ('0x0001008a', False)):
            with self.subTest(value=value), ZipFile(bundle) as archive:
                original_read = archive.read

                def read(name, *args, **kwargs):
                    if name == header_name:
                        return f'#define GS_SDK_ABI_VERSION UINT32_C({value})'.encode()
                    return original_read(name, *args, **kwargs)

                with patch.object(archive, 'read', side_effect=read), \
                        patch.object(prepare, 'ZipFile', return_value=archive):
                    if accepted:
                        prepare.validate_bundle(bundle)
                    else:
                        with self.assertRaisesRegex(ValueError, 'Expected Apple SDK ABI 1.139'):
                            prepare.validate_bundle(bundle)

    def test_source_staging_preserves_the_official_script_and_does_not_configure_runner(self):
        result = self.command('--source-archive', self.source())
        script = Path(result['officialBuildScript'])
        self.assertTrue(script.is_relative_to(self.root / 'build/apple-sync'))
        self.assertEqual(script.read_text(encoding='utf-8'), 'param()\n# upstream build entry\n')
        self.assertIsNone(result['runnerLinkConfiguration'])
        self.assertFalse(result['appleRuntimeEnabled'])
        self.assertFalse(result['macRuntimeVerified'])

    def test_source_requires_cmake_but_not_the_upstream_build_script(self):
        archive = self.source(include_script=False)
        with ZipFile(archive) as source:
            names = {entry.filename for entry in prepare.archive_members(source)}
        self.assertIn('packages/globalsend_core/CMakeLists.txt', names)
        self.assertNotIn(prepare.SDK_SCRIPT, names)
        output = self.root / 'staging-without-script'
        output.mkdir()
        source = prepare.extract_source(archive, output)
        self.assertTrue((source / 'packages/globalsend_core/CMakeLists.txt').is_file())

    def test_upstream_script_alone_is_not_a_buildable_source(self):
        archive = self.root / 'script-only.zip'
        with ZipFile(archive, 'w') as source:
            source.writestr(prepare.SDK_SCRIPT, 'param()')
        with ZipFile(archive) as source, self.assertRaises(ValueError):
            prepare.archive_members(source)

    def test_source_validation_precedes_writes(self):
        for path in ('../escape', '/absolute', 'packages/../../escape',
                     'packages/./escape', 'packages\\escape', 'C:/escape'):
            with self.subTest(path=path):
                output = self.root / 'staging'
                output.mkdir(exist_ok=True)
                with self.assertRaises(ValueError):
                    prepare.extract_source(self.source(path), output)
                self.assertEqual(list(output.iterdir()), [])

    def test_source_symlinks_are_rejected(self):
        entry = ZipInfo('packages/link')
        entry.create_system = 3
        entry.external_attr = (stat.S_IFLNK | 0o777) << 16
        with ZipFile(self.source(entry)) as z:
            with self.assertRaises(ValueError):
                prepare.archive_members(z)

    def test_incomplete_source_is_rejected(self):
        archive = self.root / 'incomplete.zip'
        with ZipFile(archive, 'w') as z:
            z.writestr('README.md', 'not a build source')
        with ZipFile(archive) as z:
            with self.assertRaises(ValueError):
                prepare.archive_members(z)

    def test_static_framework_config_preserves_inherited_flags_and_selects_sdk_slices(self):
        result = self.command('--framework', self.framework())
        text = Path(result['runnerLinkConfiguration']).read_text(encoding='utf-8')
        self.assertIn('NOTE_SYNC_SDK_ARCHIVE[sdk=iphoneos*]', text)
        self.assertIn('NOTE_SYNC_SDK_ARCHIVE[sdk=iphonesimulator*]', text)
        self.assertIn('-Xlinker -force_load -Xlinker "$(NOTE_SYNC_SDK_ARCHIVE)"', text)
        self.assertIn('OTHER_LDFLAGS = $(inherited)', text)
        self.assertIn('-Xlinker -export_dynamic', text)
        self.assertIn('SWIFT_INCLUDE_PATHS = $(inherited) "$(NOTE_SYNC_SDK_HEADERS)"', text)
        self.assertIn('-framework Network -framework Security -framework CoreFoundation -lc++ -lobjc', text)
        self.assertIn('STRIP_STYLE = non-global', text)
        self.assertNotIn('CODE_SIGN', text)
        self.assertNotIn('BUNDLE_IDENTIFIER', text)
        self.assertFalse(result['appleRuntimeEnabled'])

    def test_incomplete_architecture_set_does_not_overwrite_valid_config(self):
        output = self.root / 'build/apple-sync'
        output.mkdir(parents=True)
        previous = output / 'NoteSyncSDK.generated.xcconfig'
        previous.write_text('original', encoding='utf-8')
        with self.assertRaises(ValueError):
            self.command('--framework', self.framework(architectures=['arm64']))
        self.assertEqual(previous.read_text(encoding='utf-8'), 'original')

    def test_missing_archive_and_escaping_members_are_rejected(self):
        with self.assertRaises(ValueError):
            prepare.framework_slices(self.framework(archive_missing=True))
        for path in ('../escape', '/absolute', 'Headers/../../escape'):
            with self.subTest(path=path), self.assertRaises(ValueError):
                prepare.inside(self.root, path)

    def test_config_rejects_unrepresentable_paths(self):
        slices = {name: dict(archive='/sdk/$(injected)/core.a', headers='/sdk/Headers')
                  for name in ('device', 'simulator')}
        with self.assertRaises(ValueError):
            prepare.linker_config(slices)

    def test_clean_runner_build_uses_bundled_source_and_checks_final_executable(self):
        ios = prepare.PROJECT / 'ios'
        project = (ios / 'Runner.xcodeproj/project.pbxproj').read_text(encoding='utf-8')
        phases = project.split('/* Begin PBXNativeTarget section */')[1]
        runner = phases.split('/* Build GlobalSend SDK */,', 1)[1].split('buildRules =', 1)[0]
        self.assertLess(runner.index('/* Sources */'), runner.index('/* Verify GlobalSend SDK */'))
        self.assertIn('tool/prepare_apple_sync.py --xcode', project)
        self.assertIn('--verify-runner', project)
        self.assertIn(prepare.BUNDLED_SOURCE, project)
        for config in ('Debug', 'Release'):
            text = (ios / f'Flutter/{config}.xcconfig').read_text(encoding='utf-8')
            self.assertIn('#include "NoteSyncSDK.xcconfig"', text)
        link = (ios / 'Flutter/NoteSyncSDK.xcconfig').read_text(encoding='utf-8')
        self.assertIn('$(PLATFORM_NAME)/libGlobalSendCore.a', link)
        self.assertIn('-force_load -Xlinker "$(NOTE_SYNC_SDK_ARCHIVE)"', link)
        self.assertIn('-export_dynamic', link)
        self.assertIn('ENABLE_DEBUG_DYLIB = NO', link)

    def archive_builder(self, calls):
        def build(source, output, platforms, log):
            self.assertTrue((source / 'packages/globalsend_core/CMakeLists.txt').is_file())
            calls.append(platforms)
            products = {}
            for platform in platforms:
                product = output / platform / 'libGlobalSendCore.a'
                product.parent.mkdir(parents=True, exist_ok=True)
                product.write_bytes(b'!<arch>\nfixture-' + str(len(calls)).encode())
                products[platform] = product
            return products
        return build

    def test_xcode_defaults_to_device_and_recovers_a_missing_archive(self):
        output = self.root / 'build/apple-sync'
        output.mkdir(parents=True)
        calls = []
        environment = dict(os.environ)
        environment.pop('PLATFORM_NAME', None)
        environment['XCODE_PRODUCT_BUILD_VERSION'] = 'fixture-xcode-1'
        with patch.dict(os.environ, environment, clear=True), \
                patch.dict(sys.modules, fcntl=MagicMock()), \
                patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare, 'build_archives', side_effect=self.archive_builder(calls)):
            prepare.prepare_xcode(output)
            prepare.prepare_xcode(output)
            self.assertEqual(calls, [('iphoneos',)])
            product = output / 'iphoneos/libGlobalSendCore.a'
            self.assertEqual(product.read_bytes(), b'!<arch>\nfixture-1')
            self.assertTrue((output / 'iphoneos/prepared.json').is_file())
            self.assertFalse((output / 'iphonesimulator').exists())
            product.unlink()
            prepare.prepare_xcode(output)
            self.assertEqual(calls, [('iphoneos',), ('iphoneos',)])
            self.assertEqual(product.read_bytes(), b'!<arch>\nfixture-2')

    def test_xcode_platforms_have_independent_caches_and_products(self):
        output = self.root / 'build/apple-sync'
        output.mkdir(parents=True)
        calls = []
        with patch.dict(sys.modules, fcntl=MagicMock()), \
                patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare, 'build_archives', side_effect=self.archive_builder(calls)), \
                patch.dict(os.environ, XCODE_PRODUCT_BUILD_VERSION='fixture-xcode-1'):
            for platform in ('iphoneos', 'iphonesimulator', 'iphoneos', 'iphonesimulator'):
                with patch.dict(os.environ, PLATFORM_NAME=platform):
                    prepare.prepare_xcode(output)
            self.assertEqual(calls, [('iphoneos',), ('iphonesimulator',)])
            for platform, generation in (('iphoneos', 1), ('iphonesimulator', 2)):
                product = output / platform / 'libGlobalSendCore.a'
                self.assertEqual(product.read_bytes(), b'!<arch>\nfixture-' + str(generation).encode())
                self.assertTrue((output / platform / 'prepared.json').is_file())
            with patch.dict(os.environ, PLATFORM_NAME='iphonesimulator',
                            XCODE_PRODUCT_BUILD_VERSION='fixture-xcode-2'):
                prepare.prepare_xcode(output)
            self.assertEqual(calls, [('iphoneos',), ('iphonesimulator',), ('iphonesimulator',)])
            self.assertEqual((output / 'iphoneos/libGlobalSendCore.a').read_bytes(),
                             b'!<arch>\nfixture-1')
            self.assertEqual((output / 'iphonesimulator/libGlobalSendCore.a').read_bytes(),
                             b'!<arch>\nfixture-3')

    def test_build_requires_mac_and_does_not_invoke_a_subprocess_on_windows(self):
        with patch.object(prepare.sys, 'platform', 'win32'), \
                patch.object(prepare.subprocess, 'run') as run:
            with self.assertRaises(RuntimeError):
                prepare.build_sdk(self.root, self.root)
            run.assert_not_called()

    def test_manual_mac_build_packages_production_archives_as_an_xcframework(self):
        source = self.root / 'manual-source'
        headers = source / 'packages/globalsend_core/bindings/apple'
        headers.mkdir(parents=True)
        (source / 'packages/globalsend_core/CMakeLists.txt').write_text(
            'cmake_minimum_required(VERSION 3.20)', encoding='utf-8')
        (headers / 'GlobalSendCore.h').write_text('// public header', encoding='utf-8')
        (headers / 'module.modulemap').write_text('module GlobalSendCore {}', encoding='utf-8')
        public_headers = source / 'packages/globalsend_core/include/globalsend'
        public_headers.mkdir(parents=True)
        (public_headers / 'gs.h').write_text('// public C API', encoding='utf-8')
        output = self.root / 'manual-output'
        output.mkdir()
        framework = self.framework()
        calls = []

        def package(command, **options):
            self.assertEqual(command[:2], ['xcodebuild', '-create-xcframework'])
            self.assertTrue(options['check'])
            archives = [Path(command[index + 1]) for index, value in enumerate(command)
                        if value == '-library']
            self.assertEqual(len(archives), 2)
            for archive in archives:
                self.assertEqual(archive.read_bytes(), b'!<arch>\nfixture-1')
            header_directories = [Path(command[index + 1]) for index, value in enumerate(command)
                                  if value == '-headers']
            self.assertEqual(len(header_directories), 2)
            for directory in header_directories:
                self.assertEqual((directory / 'globalsend/gs.h').read_text(encoding='utf-8'),
                                 '// public C API')
                self.assertTrue((directory / 'GlobalSendCore.h').is_file())
                self.assertTrue((directory / 'module.modulemap').is_file())
            destination = Path(command[command.index('-output') + 1])
            shutil.copytree(framework, destination)
            return prepare.subprocess.CompletedProcess(command, 0)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare, 'build_archives', side_effect=self.archive_builder(calls)), \
                patch.object(prepare.subprocess, 'run', side_effect=package) as run:
            result = prepare.build_sdk(source, output)
        self.assertEqual(calls, [('iphoneos', 'iphonesimulator')])
        run.assert_called_once()
        self.assertEqual(set(prepare.framework_slices(result)), {'device', 'simulator'})

    def test_production_driver_builds_only_sdk_archives_without_running_probes(self):
        source = self.root / 'production-source'
        for name in production.REQUIRED_FILES:
            path = source / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b'production fixture')
        output = self.root / 'production-output'
        output.mkdir()
        commands = []

        def run(command, **options):
            commands.append(command)
            self.assertTrue(options['check'])
            self.assertEqual(options['cwd'], output.resolve())
            self.assertNotIn('SDKROOT', options['env'])
            self.assertNotIn('CMAKE_TOOLCHAIN_FILE', options['env'])
            if command[0] == '/usr/bin/tar':
                destination = Path(command[command.index('-C') + 1])
                if destination.name == 'mbedtls-release':
                    for relative in ('CMakeLists.txt', 'tf-psa-crypto/CMakeLists.txt',
                                     'framework/CMakeLists.txt',
                                     'tf-psa-crypto/framework/CMakeLists.txt'):
                        path = destination / relative
                        path.parent.mkdir(parents=True, exist_ok=True)
                        path.write_text('# official dependency fixture', encoding='utf-8')
            elif command[:2] == ['cmake', '--build'] and '--target' in command:
                self.assertEqual(command[command.index('--target') + 1],
                                 'globalsend_apple_archive_inputs')
                directory = Path(command[2])
                directory.mkdir(parents=True, exist_ok=True)
                archives = []
                for index in range(5):
                    archive = directory / f'input-{index}.a'
                    archive.write_bytes(b'!<arch>\nfixture')
                    archives.append(str(archive))
                (directory / 'apple-sdk-archives-MinSizeRel.txt').write_text(
                    '\n'.join(archives), encoding='utf-8')
            elif command[0] == 'xcrun':
                flag = '-o' if 'libtool' in command else '-output'
                product = Path(command[command.index(flag) + 1])
                product.write_bytes(b'!<arch>\nproduction')
            return production.subprocess.CompletedProcess(command, 0)

        with patch.dict(os.environ, SDKROOT='/unwanted-sdk',
                        CMAKE_TOOLCHAIN_FILE='/unwanted-toolchain'), \
                patch.object(production.subprocess, 'run', side_effect=run):
            products = production.build_archives(
                source, output, ('iphoneos', 'iphonesimulator'), io.StringIO())
        self.assertEqual(set(products), {'iphoneos', 'iphonesimulator'})
        for product in products.values():
            self.assertTrue(product.is_relative_to(output.resolve()))
            self.assertEqual(product.read_bytes(), b'!<arch>\nproduction')
        configurations = [command for command in commands
                          if command[0] == 'cmake' and '-S' in command
                          and command[command.index('-S') + 1] == str(source.resolve() / production.CORE)]
        self.assertEqual(len(configurations), 3)
        for command in configurations:
            self.assertIn('-DGLOBALSEND_BUILD_STATIC_SDK=ON', command)
            self.assertIn('-DGLOBALSEND_BUILD_TESTS=OFF', command)
        sdk_builds = [command for command in commands if '--target' in command]
        self.assertEqual(len(sdk_builds), 3)
        for command in commands:
            self.assertIn(command[0], ('/usr/bin/tar', 'cmake', 'xcrun'))
            self.assertFalse(any('probe' in argument.lower() for argument in command))
            if command[0] == 'xcrun':
                self.assertTrue('libtool' in command or 'lipo' in command)

    def test_runner_checks_exports_separately_for_each_architecture(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')
        calls = []

        def inspect(command, **options):
            calls.append(command)
            self.assertTrue(options['check'])
            self.assertEqual(options['timeout'], 90)
            if command[1] == 'lipo':
                return prepare.subprocess.CompletedProcess(command, 0, 'arm64 arm64e\n')
            text = '\n'.join('_' + s for s in prepare.REQUIRED_EXPORTS)
            return prepare.subprocess.CompletedProcess(command, 0, text)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.subprocess, 'run', side_effect=inspect):
            result = self.command('--verify-runner', binary)
        self.assertTrue(result['exportedSymbolsVerified'])
        self.assertFalse(result['macRuntimeVerified'])
        self.assertEqual([c[3] for c in calls[1:]], ['arm64', 'arm64e'])
        self.assertFalse((self.root / 'build/apple-sync/NoteSyncSDK.generated.xcconfig').exists())

    def test_a_missing_export_in_one_slice_fails_the_runner_check(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')

        def inspect(command, **options):
            if command[1] == 'lipo':
                text = 'arm64 x86_64'
            else:
                exports = [name for name in prepare.REQUIRED_EXPORTS
                           if command[3] == 'arm64' or name != 'gs_batch_content_holds_page']
                text = '\n'.join('_' + s for s in exports)
            return prepare.subprocess.CompletedProcess(command, 0, text)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.subprocess, 'run', side_effect=inspect), \
                self.assertRaisesRegex(ValueError, 'x86_64.*gs_batch_content_holds_page'):
            prepare.verify_runner(binary)

    def test_missing_image_edit_export_fails_the_runner_check(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')

        def inspect(command, **options):
            text = 'arm64' if command[1] == 'lipo' else '\n'.join(
                '_' + name for name in prepare.REQUIRED_EXPORTS
                if name != 'gs_image_edit_turn_bind')
            return prepare.subprocess.CompletedProcess(command, 0, text)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.subprocess, 'run', side_effect=inspect), \
                self.assertRaisesRegex(ValueError, 'arm64.*gs_image_edit_turn_bind'):
            prepare.verify_runner(binary)

    def test_missing_relay_details_export_fails_the_runner_check(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')

        def inspect(command, **options):
            if command[1] == 'lipo':
                text = 'arm64'
            else:
                text = '\n'.join('_' + name for name in prepare.REQUIRED_EXPORTS
                                 if name != 'gs_batch_sync_relay_details')
            return prepare.subprocess.CompletedProcess(command, 0, text)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.subprocess, 'run', side_effect=inspect), \
                self.assertRaisesRegex(ValueError, 'arm64.*gs_batch_sync_relay_details'):
            prepare.verify_runner(binary)

    def test_missing_file_dispatch_export_fails_the_runner_check(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')

        def inspect(command, **options):
            if command[1] == 'lipo':
                text = 'arm64'
            else:
                text = '\n'.join('_' + name for name in prepare.REQUIRED_EXPORTS
                                 if name != 'gs_batch_dispatch_pump_file_apple')
            return prepare.subprocess.CompletedProcess(command, 0, text)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.subprocess, 'run', side_effect=inspect), \
                self.assertRaisesRegex(ValueError, 'arm64.*gs_batch_dispatch_pump_file_apple'):
            prepare.verify_runner(binary)

    def test_missing_dispatch_changes_export_fails_the_runner_check(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')

        def inspect(command, **options):
            if command[1] == 'lipo':
                text = 'arm64'
            else:
                text = '\n'.join('_' + name for name in prepare.REQUIRED_EXPORTS
                                 if name != 'gs_batch_sync_dispatch_changes')
            return prepare.subprocess.CompletedProcess(command, 0, text)

        with patch.object(prepare.sys, 'platform', 'darwin'), \
                patch.object(prepare.subprocess, 'run', side_effect=inspect), \
                self.assertRaisesRegex(ValueError, 'arm64.*gs_batch_sync_dispatch_changes'):
            prepare.verify_runner(binary)


    def test_missing_hint_export_fails_the_arm64_runner_check(self):
        binary = self.root / 'Runner'
        binary.write_bytes(b'fixture')
        for missing, _, _ in prepare.HINT_EXPORT_SOURCES:
            with self.subTest(symbol=missing):
                def inspect(command, **options):
                    if command[1] == 'lipo':
                        text = 'arm64'
                    else:
                        text = '\n'.join('_' + name for name in prepare.REQUIRED_EXPORTS
                                         if name != missing)
                    return prepare.subprocess.CompletedProcess(command, 0, text)

                with patch.object(prepare.sys, 'platform', 'darwin'), \
                        patch.object(prepare.subprocess, 'run', side_effect=inspect), \
                        self.assertRaisesRegex(ValueError, 'arm64.*' + missing):
                    prepare.verify_runner(binary)


if __name__ == '__main__':
    unittest.main()
