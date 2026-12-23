"""Build and verify Runner's bundled GlobalSend SDK. Xcode invokes --xcode
before linking and --verify-runner afterwards. Manual staging is also available.
"""

import argparse
import json
import re
import os
from pathlib import Path, PurePosixPath
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
from zipfile import ZipFile


PROJECT = Path(__file__).resolve().parents[1]
BUNDLED_SOURCE = 'third_party/globalsend_sdk/apple/GlobalSend-AppleSDK-source.zip'
SDK_SCRIPT = 'packages/globalsend_core/cmake/Build-AppleSdk.ps1'
# The Note Apple integration's critical owner, identity, transport and business
# boundaries. This checks exports, not runtime features or platform behavior.
REQUIRED_EXPORTS = (
    'gs_sdk_abi_version', 'gs_sdk_features',
    'gs_engine_owner_create', 'gs_engine_owner_close',
    'gs_engine_owner_open_apple_center', 'gs_engine_owner_open_batch',
    'gs_center_fetch_trust_apple', 'gs_center_enroll_signed',
    'gs_center_app_authorization', 'gs_center_declare_capabilities',
    'gs_center_rename_device', 'gs_center_sign_out',
    'gs_center_account_authorizations', 'gs_center_revoke_app_authorization',
    'gs_center_account_authorizations_with_activity',
    'gs_center_join_signed', 'gs_center_refresh_signed',
    'gs_keystore_create', 'gs_keystore_open', 'gs_keystore_copy',
    'gs_keystore_sign', 'gs_keystore_close',
    'gs_center_open_batch_listener_apple',
    'gs_center_open_batch_attachment_listener_apple',
    'gs_batch_listener_serve_apple_once',
    'gs_batch_listener_serve_attachment_apple_once',
    'gs_batch_listener_close_apple', 'gs_batch_dispatch_pump_apple',
    'gs_batch_dispatch_pump_apple_restricted_relay', 'gs_batch_sync_relay',
    'gs_batch_sync_relay_details',
    'gs_batch_dispatch_set_authorization_revalidation',
    'gs_center_revoke_batch_write_grant',
    'gs_center_poll_relay_files_signed', 'gs_batch_stop_relay_file_polls',
    'gs_batch_download_run', 'gs_batch_open', 'gs_batch_submit_dispatched',
    'gs_batch_inbound_source', 'gs_batch_metadata_sequence',
    'gs_batch_content_hold_replace', 'gs_batch_content_hold_get',
    'gs_batch_content_holds_page',
)


def archive_members(archive):
    """Validate the complete official source inventory before writing it."""
    members = []
    names = set()
    for entry in archive.infolist():
        # ZipInfo normalizes platform separators on Windows. Validate the raw
        # stored name too, before normalization can hide an ambiguous member.
        name = entry.orig_filename
        path = PurePosixPath(name)
        if (not name or '\x00' in name or '\\' in name or ':' in name or path.is_absolute()
                or any(part in ('', '.', '..') for part in name.rstrip('/').split('/'))
                or stat.S_ISLNK(entry.external_attr >> 16)):
            raise ValueError(f'Unsafe SDK source entry: {name}')
        if name in names:
            raise ValueError(f'Duplicate SDK source entry: {name}')
        names.add(name)
        members.append(entry)
    if SDK_SCRIPT not in names:
        raise ValueError(f'Official source archive is missing {SDK_SCRIPT}')
    return members


def validate_bundle(bundle):
    core = 'packages/globalsend_core/'
    with ZipFile(bundle) as archive:
        names = {entry.filename for entry in archive_members(archive)}
        required = {
            core + name for name in (
                'CMakeLists.txt', 'cmake/Build-HttpDependencies.ps1',
                'cmake/Test-AppleTransferExecution.ps1', 'include/globalsend/gs.h',
                'bindings/apple/GlobalSendCore.h', 'bindings/apple/module.modulemap',
                'bindings/apple/LinkProbe.cpp', 'bindings/apple/ImportProbe.swift',
                'third_party/sqlite/sqlite3.c', 'src/platform/apple_peer_tls.mm',
                'src/apple_listener_abi.cpp', 'src/engine_owner_abi.cpp',
                'src/platform/apple_key.cpp', 'src/identity/relay_sign_input.h',
            )
        }
        required.update((
            'test/sdk/apple/transfer_execution_probe.swift',
            'artifacts/downloads/cpp-sdk/https-deps/curl-8.23.0.tar.xz',
            'artifacts/downloads/cpp-sdk/https-deps/mbedtls-4.1.2.tar.bz2',
        ))
        missing = required - names
        if missing:
            raise ValueError(f'Incomplete Apple SDK: {sorted(missing)}')
        header = archive.read(core + 'include/globalsend/gs.h')
        if not re.search(rb'GS_SDK_ABI_VERSION\s+UINT32_C\(0x0001007e\)',
                         header, re.IGNORECASE):
            raise ValueError('Expected Apple SDK ABI 1.126')
        if archive.testzip() is not None:
            raise ValueError('Corrupt Apple SDK source')


def extract_source(source_archive, output):
    with ZipFile(source_archive) as archive:
        members = archive_members(archive)
        source = Path(tempfile.mkdtemp(prefix='source-', dir=output))
        for entry in members:
            destination = source.joinpath(*PurePosixPath(entry.filename).parts)
            if entry.is_dir():
                destination.mkdir(parents=True, exist_ok=True)
                continue
            destination.parent.mkdir(parents=True, exist_ok=True)
            with archive.open(entry) as incoming, destination.open('xb') as target:
                shutil.copyfileobj(incoming, target)
            mode = (entry.external_attr >> 16) & 0o777
            if mode:
                destination.chmod(mode)
    return source


def inside(root, relative):
    if (not isinstance(relative, str) or not relative or '\\' in relative
            or any(p in ('', '.', '..') for p in relative.split('/'))):
        raise ValueError('Invalid XCFramework member path')
    member = (root / relative).resolve()
    if not member.is_relative_to(root.resolve()):
        raise ValueError('XCFramework member escapes its directory')
    return member


def framework_slices(framework):
    framework = framework.resolve(strict=True)
    with (framework / 'Info.plist').open('rb') as source:
        metadata = plistlib.load(source)
    slices = {}
    for row in metadata.get('AvailableLibraries', []):
        if row.get('SupportedPlatform') != 'ios':
            continue
        variant = row.get('SupportedPlatformVariant', 'device')
        expected = {'device': {'arm64'}, 'simulator': {'arm64', 'x86_64'}}
        if (variant not in expected or variant in slices
                or set(row.get('SupportedArchitectures', [])) != expected[variant]):
            raise ValueError('Expected one iOS arm64 and one universal simulator slice')
        directory = inside(framework, row['LibraryIdentifier'])
        archive = inside(directory, row['LibraryPath'])
        headers = inside(directory, row['HeadersPath'])
        if archive.suffix != '.a' or not archive.is_file() or archive.stat().st_size == 0:
            raise ValueError('Expected a nonempty static Apple SDK archive')
        if not (headers / 'GlobalSendCore.h').is_file():
            raise ValueError('Apple SDK public umbrella header is missing')
        slices[variant] = dict(archive=str(archive), headers=str(headers))
    if set(slices) != {'device', 'simulator'}:
        raise ValueError('Apple SDK device/simulator slices are incomplete')
    return slices


def linker_config(slices):
    lines = ['// Generated by tool/prepare_apple_sync.py; kept under build/.']
    for variant, sdk in (('device', 'iphoneos*'), ('simulator', 'iphonesimulator*')):
        for name, field in (('ARCHIVE', 'archive'), ('HEADERS', 'headers')):
            value = slices[variant][field]
            if any(c in value for c in ('\r', '\n', '$', '#', '"')) or '//' in value:
                raise ValueError('SDK path cannot be represented safely in xcconfig')
            lines.append(f'NOTE_SYNC_SDK_{name}[sdk={sdk}] = {value}')
    lines.extend([
        'HEADER_SEARCH_PATHS = $(inherited) "$(NOTE_SYNC_SDK_HEADERS)"',
        'SWIFT_INCLUDE_PATHS = $(inherited) "$(NOTE_SYNC_SDK_HEADERS)"',
        'OTHER_LDFLAGS = $(inherited) -Xlinker -force_load -Xlinker "$(NOTE_SYNC_SDK_ARCHIVE)" -framework Network -framework Security -framework CoreFoundation -lc++ -lobjc',
        'DEAD_CODE_STRIPPING = NO',
        'STRIP_STYLE = non-global',
        '',
    ])
    return '\n'.join(lines)


def build_sdk(source, output):
    if sys.platform != 'darwin':
        raise RuntimeError('Apple SDK compilation requires macOS and full Xcode')
    for program in ('pwsh', 'xcodebuild', 'xcrun', 'cmake', 'ninja', 'python3'):
        if shutil.which(program) is None:
            raise RuntimeError(f'Missing Apple build tool: {program}')
    log = output / 'sdk-build.log'
    # Xcode sets the target SDK even for host tools. The upstream build runs
    # a macOS Swift probe first, then explicitly selects each iOS SDK.
    env = {k: os.environ[k] for k in (
        'HOME', 'USER', 'LOGNAME', 'PATH', 'LANG', 'LC_ALL', 'DEVELOPER_DIR',
        'TMPDIR', 'TMP', 'TEMP',
    ) if k in os.environ}
    # Xcode puts the raw toolchain swiftc ahead of /usr/bin on PATH. The
    # coordinator probe runs on this Mac and needs the macOS standard library.
    # Scope the SDK to bare swiftc only: the device and simulator builds use
    # xcrun --sdk explicitly, and CMake must not inherit a macOS SDKROOT.
    with tempfile.TemporaryDirectory(dir=output, prefix='host-tools-') as tools:
        swiftc = Path(tools) / 'swiftc'
        with swiftc.open('w', encoding='utf-8', newline='\n') as script:
            script.write(
                '#!/bin/sh\nset -eu\n'
                'sdk=$(/usr/bin/xcrun --sdk macosx --show-sdk-path)\n'
                'exec /usr/bin/xcrun --sdk macosx swiftc -sdk "$sdk" "$@"\n'
            )
        swiftc.chmod(0o755)
        env['PATH'] = os.pathsep.join((tools, env['PATH']))
        # Build-HttpDependencies uses vtool and Get-Item on the flat probe
        # executable. CMake otherwise nests it inside a .app on iOS. Only
        # change that project, not Runner or the other dependency builds.
        toolchain = Path(tools) / 'probe.cmake'
        toolchain.write_text(
            'if(CMAKE_PROJECT_NAME STREQUAL "gs_https_dependency_probe")\n'
            '  set(CMAKE_MACOSX_BUNDLE OFF)\n'
            'endif()\n', encoding='utf-8')
        env['CMAKE_TOOLCHAIN_FILE'] = str(toolchain)
        with log.open('w', encoding='utf-8') as stream:
            subprocess.run(['pwsh', '-NoProfile', '-NonInteractive', '-File',
                            str(source / SDK_SCRIPT)], cwd=source, env=env, stdout=stream,
                           stderr=subprocess.STDOUT, check=True)
    candidates = list((source / 'artifacts/releases/sdk-candidates').glob(
        'GlobalSend-Apple-*/candidate.json'))
    if len(candidates) != 1:
        raise RuntimeError('Fresh official SDK build did not produce one candidate')
    candidate = json.loads(candidates[0].read_text(encoding='utf-8-sig'))
    framework = Path(candidate['framework']).resolve(strict=True)
    if not framework.is_relative_to(source.resolve()):
        raise ValueError('SDK candidate points outside its isolated build')
    return framework


def install_slices(framework, output):
    slices = framework_slices(framework)
    for variant, platform in (('device', 'iphoneos'), ('simulator', 'iphonesimulator')):
        directory = output / platform
        directory.mkdir(exist_ok=True)
        archive = directory / 'libGlobalSendCore.a'
        temporary = archive.with_suffix('.tmp')
        shutil.copyfile(slices[variant]['archive'], temporary)
        os.replace(temporary, archive)


def prepare_xcode(output):
    if sys.platform != 'darwin':
        raise RuntimeError('Runner SDK build requires macOS/Xcode')
    import fcntl
    bundle = PROJECT / BUNDLED_SOURCE
    with (output / 'prepare.lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        stamp = output / 'prepared.json'
        signature = json.dumps({
            'inputs': [(p.stat().st_size, p.stat().st_mtime_ns)
                       for p in (bundle, Path(__file__))],
            'xcode': os.environ.get('XCODE_PRODUCT_BUILD_VERSION'),
        })
        libraries = [output / sdk / 'libGlobalSendCore.a'
                     for sdk in ('iphoneos', 'iphonesimulator')]
        if (stamp.is_file() and stamp.read_text(encoding='utf-8') == signature
                and all(p.is_file() and p.stat().st_size for p in libraries)):
            return
        validate_bundle(bundle)
        stamp.unlink(missing_ok=True)
        with tempfile.TemporaryDirectory(dir=output, prefix='work-') as tmp:
            source = extract_source(bundle, tmp)
            try:
                framework = build_sdk(source, output)
            except subprocess.CalledProcessError:
                print((output / 'sdk-build.log').read_text(encoding='utf-8',
                      errors='replace')[-4000:], file=sys.stderr)
                raise
            install_slices(framework, output)
        stamp.write_text(signature, encoding='utf-8')


def verify_runner(binary):
    if sys.platform != 'darwin':
        raise RuntimeError('Runner Mach-O export verification requires macOS/Xcode')
    binary = binary.resolve(strict=True)
    if not binary.is_file():
        raise ValueError('Specify the final Runner executable')
    architectures = subprocess.run(
        ['xcrun', 'lipo', '-archs', str(binary)], capture_output=True, text=True,
        check=True, timeout=90).stdout.split()
    if not architectures or any(a not in ('arm64', 'x86_64') for a in architectures):
        raise ValueError('Unexpected Runner architecture inventory')
    for arch in architectures:
        result = subprocess.run(
            ['xcrun', 'nm', '-arch', arch, '-gjU', str(binary)],
            capture_output=True, text=True, check=True, timeout=90)
        exported = {line.strip().removeprefix('_') for line in result.stdout.splitlines()}
        missing = sorted(set(REQUIRED_EXPORTS) - exported)
        if missing:
            raise ValueError(f'Runner {arch} is missing SDK exports: {", ".join(missing)}')
    return dict(runner=str(binary), architectures=architectures,
                criticalExports=list(REQUIRED_EXPORTS),
                exportedSymbolsVerified=True, macRuntimeVerified=False)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    inputs = parser.add_mutually_exclusive_group(required=True)
    inputs.add_argument('--xcode', action='store_true')
    inputs.add_argument('--check-bundle', action='store_true')
    inputs.add_argument('--source-archive', type=Path)
    inputs.add_argument('--framework', type=Path)
    inputs.add_argument('--verify-runner', type=Path,
                        help='Check critical public C exports in every final Runner slice on Mac')
    parser.add_argument('--build-sdk', action='store_true',
                        help='Build the unchanged source SDK on macOS, then configure Runner')
    args = parser.parse_args()
    if args.build_sdk and (args.source_archive is None or sys.platform != 'darwin'):
        parser.error('--build-sdk requires --source-archive and macOS/full Xcode')
    output = PROJECT / 'build/apple-sync'
    if args.check_bundle:
        validate_bundle(PROJECT / BUNDLED_SOURCE)
        print('Bundled Apple SDK ABI 1.126 source and HTTPS dependencies verified')
        return
    if args.xcode:
        output.mkdir(parents=True, exist_ok=True)
        prepare_xcode(output)
        return
    if args.verify_runner is not None:
        report = verify_runner(args.verify_runner)
        output.mkdir(parents=True, exist_ok=True)
        (output / 'runner-symbols.json').write_text(
            json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
        print(json.dumps(report, ensure_ascii=False, indent=2))
        return
    output.mkdir(parents=True, exist_ok=True)
    report = dict(appleRuntimeEnabled=False, macRuntimeVerified=False)
    framework = args.framework
    if args.source_archive is not None:
        source = extract_source(args.source_archive.resolve(strict=True), output)
        report.update(sourceArchive=str(args.source_archive.resolve()),
                      sourceDirectory=str(source), officialBuildScript=str(source / SDK_SCRIPT))
        if args.build_sdk:
            framework = build_sdk(source, output)
    if framework is not None:
        slices = framework_slices(framework)
        configuration = linker_config(slices)
        destination = output / 'NoteSyncSDK.generated.xcconfig'
        temporary = output / 'NoteSyncSDK.generated.xcconfig.tmp'
        temporary.write_text(configuration, encoding='utf-8')
        os.replace(temporary, destination)
        report.update(framework=str(framework.resolve()), slices=slices,
                      runnerLinkConfiguration=str(destination))
    else:
        report['runnerLinkConfiguration'] = None
    (output / 'preparation.json').write_text(
        json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print(json.dumps(report, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
