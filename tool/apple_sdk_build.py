"""Compile the bundled Apple SDK's production archives without its probes.

The dependency profile matches Build-HttpDependencies.ps1's Apple PeerServer
profile; the SDK target and archive manifest come from the bundled CMake project.
All generated files stay in the caller's disposable output directory.
"""

import os
from pathlib import Path
import shlex
import shutil
import subprocess
from typing import TextIO


CORE = 'packages/globalsend_core'
DOWNLOADS = 'artifacts/downloads/cpp-sdk/https-deps'
REQUIRED_FILES: tuple[str, ...] = (
    f'{CORE}/CMakeLists.txt',
    f'{CORE}/include/globalsend/gs.h',
    f'{CORE}/src/crypto/threading_alt.h',
    f'{CORE}/src/crypto/runtime.cpp',
    f'{CORE}/src/platform/apple_key.cpp',
    f'{CORE}/src/platform/apple_peer_tls.mm',
    # ABI 1.136 adds these production inputs to gs_sync / gs_peer_batch.
    # They use the existing SQLite dependency and generated archive manifest.
    f'{CORE}/src/folder/observed_change.cpp',
    f'{CORE}/src/folder/file_pair.cpp',
    f'{CORE}/src/folder/file_inventory.cpp',
    f'{CORE}/src/folder/file_manifest.cpp',
    f'{CORE}/src/folder/text_timeline.cpp',
    f'{CORE}/src/folder/timeline_cleanup.cpp',
    f'{CORE}/src/folder/pair_stream.cpp',
    f'{CORE}/src/folder/pair_store.cpp',
    f'{CORE}/src/folder/pair_round.cpp',
    f'{CORE}/src/folder/pair_moves.cpp',
    f'{CORE}/src/folder/pair_publish.cpp',
    f'{CORE}/src/folder/pair_retire.cpp',
    f'{CORE}/src/transfer/pair_stream_channel.cpp',
    f'{CORE}/src/transfer/folder_manifest_channel.cpp',
    f'{CORE}/src/transfer/object_exchange_wire.h',
    f'{CORE}/src/storage/manifest_slots.h',
    f'{CORE}/third_party/sqlite/sqlite3.c',
    f'{CORE}/third_party/yyjson/yyjson.c',
    f'{DOWNLOADS}/curl-8.23.0.tar.xz',
    f'{DOWNLOADS}/mbedtls-4.1.2.tar.bz2',
)

# Keep TLS 1.2/1.3, certificate parsing/validation and the peer TLS server.
# These are configuration transformations supported by the original release.
TLS_UNSET = (
    'MBEDTLS_SSL_CACHE_C', 'MBEDTLS_SSL_TICKET_C', 'MBEDTLS_SSL_COOKIE_C',
    'MBEDTLS_SSL_PROTO_DTLS', 'MBEDTLS_SSL_DTLS_ANTI_REPLAY',
    'MBEDTLS_SSL_DTLS_CLIENT_PORT_REUSE', 'MBEDTLS_SSL_DTLS_CONNECTION_ID',
    'MBEDTLS_SSL_DTLS_HELLO_VERIFY', 'MBEDTLS_DEBUG_C', 'MBEDTLS_NET_C',
    'MBEDTLS_X509_CRT_WRITE_C', 'MBEDTLS_X509_CSR_WRITE_C',
    'MBEDTLS_X509_CREATE_C', 'MBEDTLS_X509_CSR_PARSE_C',
)
TLS_SET = (
    'MBEDTLS_THREADING_C', 'MBEDTLS_THREADING_ALT',
    'MBEDTLS_X509_TRUSTED_CERTIFICATE_CALLBACK', 'MBEDTLS_SSL_SRV_C',
)
CURL_OPTIONS = (
    '-DBUILD_CURL_EXE=OFF', '-DBUILD_SHARED_LIBS=OFF',
    '-DBUILD_STATIC_LIBS=ON', '-DBUILD_TESTING=OFF',
    '-DBUILD_EXAMPLES=OFF', '-DCURL_BUILD_EVERYTHING=OFF',
    '-DBUILD_LIBCURL_DOCS=OFF', '-DBUILD_MISC_DOCS=OFF',
    '-DENABLE_CURL_MANUAL=OFF', '-DCURL_USE_MBEDTLS=ON',
    '-DCURL_USE_OPENSSL=OFF', '-DCURL_USE_SCHANNEL=OFF',
    '-DCURL_USE_LIBPSL=OFF', '-DCURL_USE_LIBSSH2=OFF',
    '-DCURL_USE_LIBSSH=OFF', '-DUSE_LIBIDN2=OFF', '-DUSE_NGHTTP2=OFF',
    '-DUSE_NGTCP2=OFF', '-DUSE_QUICHE=OFF', '-DCURL_ZLIB=OFF',
    '-DCURL_BROTLI=OFF', '-DCURL_ZSTD=OFF', '-DCURL_USE_PKGCONFIG=OFF',
    '-DCURL_USE_CMAKECONFIG=ON', '-DCURL_DISABLE_HTTP_AUTH=ON',
    '-DCURL_DISABLE_PROXY=OFF', '-DCURL_DISABLE_BINDLOCAL=OFF',
    '-DCURL_DISABLE_SOCKETPAIR=OFF', '-DCURL_CA_NATIVE=OFF',
    '-DCURL_CA_BUNDLE=none', '-DCURL_CA_PATH=none',
    '-DCURL_USE_GSSAPI=OFF', '-DCURL_USE_GSASL=OFF', '-DCURL_ENABLE_NTLM=OFF',
    '-DUSE_APPLE_SECTRUST=OFF', '-DUSE_APPLE_IDN=OFF',
    '-DCURL_ENABLE_APPLE_FAST_UDP=OFF',
) + tuple(f'-DCURL_DISABLE_{feature}=ON' for feature in (
    'DICT', 'DOH', 'FILE', 'FTP', 'GOPHER', 'IMAP', 'LDAP', 'LDAPS',
    'MQTT', 'POP3', 'RTSP', 'SMTP', 'TELNET', 'TFTP', 'WEBSOCKETS',
    'IPFS', 'ALTSVC', 'HSTS', 'COOKIES', 'NETRC', 'MIME', 'FORM_API',
))


def build_archives(source: Path, output: Path, platforms: tuple[str, ...],
                   log: TextIO) -> dict[str, Path]:
    """Build requested iOS slices in a fresh empty directory.

    ``source`` is the extracted official bundle root. The caller owns the log
    and keeps ``output`` alive until it has consumed the returned archives.
    Simulator output contains both arm64 and x86_64; device output is arm64.
    """
    if (not platforms or len(set(platforms)) != len(platforms)
            or any(p not in ('iphoneos', 'iphonesimulator') for p in platforms)):
        raise ValueError('Request iphoneos and/or iphonesimulator once each')
    source = source.resolve(strict=True)
    output = output.resolve(strict=True)
    if not output.is_dir() or any(output.iterdir()):
        raise ValueError('Apple SDK output must be a fresh empty directory')
    missing = [name for name in REQUIRED_FILES if not (source / name).is_file()]
    if missing:
        raise ValueError(f'Incomplete Apple SDK production source: {missing}')

    # Do not inherit Xcode's target SDKROOT, compiler flags or toolchain files.
    env = {key: os.environ[key] for key in (
        'HOME', 'USER', 'LOGNAME', 'PATH', 'LANG', 'LC_ALL', 'DEVELOPER_DIR',
        'TMPDIR', 'TMP', 'TEMP',
    ) if key in os.environ}
    temporary = output / 'temp'
    temporary.mkdir()
    env.update(TMPDIR=str(temporary), TMP=str(temporary), TEMP=str(temporary),
               PYTHONDONTWRITEBYTECODE='1')

    def run(*arguments):
        command = [str(argument) for argument in arguments]
        log.write(f'$ {shlex.join(command)}\n')
        log.flush()
        subprocess.run(command, cwd=output, env=env, stdout=log,
                       stderr=subprocess.STDOUT, check=True)

    # Official release archives contain TF-PSA-Crypto and both frameworks;
    # no downloads, source rewrites or synthetic CMake projects are needed.
    dependency_sources = output / 'src'
    dependency_sources.mkdir()
    for name, archive in (
        ('curl-8.23.0', 'curl-8.23.0.tar.xz'),
        ('mbedtls-release', 'mbedtls-4.1.2.tar.bz2'),
    ):
        destination = dependency_sources / name
        destination.mkdir()
        run('/usr/bin/tar', '-xf', source / DOWNLOADS / archive,
            '-C', destination, '--strip-components=1')
    mbed_source = dependency_sources / 'mbedtls-release'
    for relative in ('CMakeLists.txt', 'tf-psa-crypto/CMakeLists.txt',
                     'framework/CMakeLists.txt',
                     'tf-psa-crypto/framework/CMakeLists.txt'):
        if not (mbed_source / relative).is_file():
            raise ValueError(f'Official Mbed TLS release is missing {relative}')

    core = source / CORE
    result = {}
    for sdk in platforms:
        archives = []
        architectures = ('arm64',) if sdk == 'iphoneos' else ('arm64', 'x86_64')
        for arch in architectures:
            slice_root = output / f'{sdk}-{arch}'
            prefix = slice_root / 'install'
            include = prefix / 'include'
            include.mkdir(parents=True)
            shutil.copyfile(core / 'src/crypto/threading_alt.h',
                            include / 'threading_alt.h')
            toolchain = (
                '-DCMAKE_SYSTEM_NAME=iOS', f'-DCMAKE_OSX_SYSROOT={sdk}',
                f'-DCMAKE_OSX_ARCHITECTURES={arch}',
                '-DCMAKE_OSX_DEPLOYMENT_TARGET=15.0',
            )
            base = (
                '-G', 'Ninja', '-DCMAKE_BUILD_TYPE=Release',
                '-DCMAKE_POLICY_VERSION_MINIMUM=3.10',
                '-DCMAKE_POSITION_INDEPENDENT_CODE=ON',
                f'-DCMAKE_INSTALL_PREFIX={prefix}',
                f'-DCMAKE_FIND_ROOT_PATH={prefix}',
            ) + toolchain
            mbed_build = slice_root / 'mbedtls-build'
            run('cmake', *base, '-S', mbed_source, '-B', mbed_build,
                '-DENABLE_PROGRAMS=OFF', '-DENABLE_TESTING=OFF',
                '-DTF_PSA_CRYPTO_TEST_DRIVER=OFF',
                '-DUSE_SHARED_MBEDTLS_LIBRARY=OFF', '-DGEN_FILES=OFF',
                '-DMBEDTLS_FATAL_WARNINGS=OFF',
                f'-DMBEDTLS_CONFIG_UNSET={";".join(TLS_UNSET)}',
                f'-DMBEDTLS_CONFIG_SET={";".join(TLS_SET)}',
                f'-DCMAKE_C_FLAGS=-I"{core / "src/crypto"}"')
            run('cmake', '--build', mbed_build, '--parallel', '2')
            run('cmake', '--install', mbed_build)
            curl_build = slice_root / 'curl-build'
            run('cmake', *base, *CURL_OPTIONS, '-S',
                dependency_sources / 'curl-8.23.0', '-B', curl_build,
                f'-DCMAKE_PREFIX_PATH={prefix}')
            run('cmake', '--build', curl_build, '--parallel', '2')
            run('cmake', '--install', curl_build)

            sdk_build = slice_root / 'sdk-build'
            run('cmake', '-S', core, '-B', sdk_build, '-G', 'Ninja',
                '-DCMAKE_BUILD_TYPE=MinSizeRel', *toolchain,
                f'-DCMAKE_PREFIX_PATH={prefix}',
                f'-DCMAKE_FIND_ROOT_PATH={prefix}',
                '-DGLOBALSEND_BUILD_STATIC_SDK=ON',
                '-DGLOBALSEND_BUILD_TESTS=OFF',
                '-DGLOBALSEND_BUILD_JNI=OFF',
                '-DGLOBALSEND_ENABLE_SYNC=ON', '-DGLOBALSEND_ENABLE_POLICIES=ON',
                '-DGLOBALSEND_ENABLE_TEXT=ON', '-DGLOBALSEND_ENABLE_STORAGE=ON',
                '-DGLOBALSEND_ENABLE_IDENTITY=ON', '-DGLOBALSEND_ENABLE_CENTER=ON',
                '-DGLOBALSEND_ENABLE_LINK_ACTIONS=ON', '-DGLOBALSEND_ENABLE_TRANSFER=ON')
            run('cmake', '--build', sdk_build, '--target',
                'globalsend_apple_archive_inputs', '--parallel', '3')
            manifest = sdk_build / 'apple-sdk-archives-MinSizeRel.txt'
            inputs = [Path(line.strip()) for line in
                      manifest.read_text(encoding='utf-8').splitlines() if line.strip()]
            if len(inputs) < 5 or any(not path.is_file() or not path.stat().st_size
                                      for path in inputs):
                raise RuntimeError(f'Incomplete static SDK archive manifest for {sdk}/{arch}')
            archive = slice_root / 'libGlobalSendCore.a'
            run('xcrun', '--sdk', sdk, 'libtool', '-static', '-o', archive, *inputs)
            archives.append(archive)
        if sdk == 'iphonesimulator':
            merged = output / sdk / 'libGlobalSendCore.a'
            merged.parent.mkdir()
            run('xcrun', 'lipo', '-create', *archives, '-output', merged)
            result[sdk] = merged
        else:
            result[sdk] = archives[0]
    return result
