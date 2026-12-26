"""Exercise verification script orchestration with isolated CLI fixtures, not builds."""
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
BASH = 'C:/Program Files/Git/bin/bash.exe' if os.name == 'nt' else shutil.which('bash')


@unittest.skipUnless(BASH and Path(BASH).is_file(), 'Bash is required')
class VerificationContractTests(unittest.TestCase):
    def setUp(self):
        parent = ROOT / 'build/tool-temp/verify-contract'
        parent.mkdir(parents=True, exist_ok=True)
        self.temp = tempfile.TemporaryDirectory(dir=parent)
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        (self.root / 'tool').mkdir()
        for name in ('verify.sh', 'build_web.sh', 'verify_ios_native.sh'):
            shutil.copyfile(ROOT / 'tool' / name, self.root / 'tool' / name)
        self.bin = self.root / 'fixture tools'
        self.bin.mkdir()
        # The stubs record argv boundaries, including executable paths with spaces.
        # Only the CLI orchestration is tested; no Flutter/Python/Node build runs.
        stub = '''#!/usr/bin/env bash
set -euo pipefail
name="${0##*/}"
{ printf '%s' "$name"; printf '\\t%s' "$@"; printf '\\n'; } >> "$CALLS"
stage="$name:$*"
if [[ -n "${FAIL_STAGE:-}" && "$stage" == *"$FAIL_STAGE"* ]]; then
  printf 'fixture failure: %s\\n' "$stage" >&2
  exit 7
fi
case "$name" in
  uname) printf '%s\\n' "${FIXTURE_OS:-Darwin}" ;;
  python3)
    if [[ "${1:-}" == - ]]; then
      cat >/dev/null
      printf 'BBBBBBBB-1111-2222-3333-BBBBBBBBBBBB\\n'
    fi
    ;;
  xcrun) if [[ "${2:-}" == list ]]; then printf '{"devices":{}}\\n'; fi ;;
esac
'''
        for name in ('flutter fixture', 'python3', 'node', 'uname', 'xcodebuild', 'xcrun'):
            path = self.bin / name
            path.write_text(stub, encoding='utf-8', newline='\n')
            path.chmod(0o755)
        self.launcher = self.root / 'launch.sh'
        self.launcher.write_text('''#!/usr/bin/env bash
set -euo pipefail
export PATH="$PWD/fixture tools:$PATH"
export FLUTTER_BIN="$PWD/fixture tools/flutter fixture"
export PYTHON_BIN="$PWD/fixture tools/python3"
export CALLS="$PWD/calls.tsv"
exec bash "$@"
''', encoding='utf-8', newline='\n')

    def run_script(self, script='verify.sh', *args, **variables):
        env = dict(os.environ, **variables)
        for name in ('FAIL_STAGE', 'FIXTURE_OS', 'TEST_CONCURRENCY', 'IOS_SIMULATOR_ID'):
            if name not in variables:
                env.pop(name, None)
        result = subprocess.run([BASH, 'launch.sh', f'tool/{script}', *args],
                                cwd=self.root, env=env, capture_output=True,
                                text=True, encoding='utf-8', timeout=30)
        calls_path = self.root / 'calls.tsv'
        calls = [line.split('\t') for line in calls_path.read_text(encoding='utf-8').splitlines()] if calls_path.exists() else []
        return result, calls

    def test_web_reuses_resolution_and_preserves_all_gates(self):
        result, calls = self.run_script(TEST_CONCURRENCY='3')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls, [
            ['flutter fixture', '--version'],
            ['flutter fixture', 'pub', 'get'],
            ['flutter fixture', 'analyze', '--no-pub'],
            ['flutter fixture', 'test', '--no-pub', '--concurrency=3', '--coverage', '--reporter=expanded'],
            ['python3', 'ml_workspace/evaluation/smoke.py', '--output', 'artifacts/reports/verification/ml-synthetic'],
            ['python3', 'tool/web_provenance.py', '--snapshot', 'artifacts/reports/legacy-build-root/web-source-before.json'],
            ['flutter fixture', 'build', 'web', '--release', '--no-web-resources-cdn', '--no-pub'],
            ['python3', 'tool/web_provenance.py', 'build/web', '--check-before', 'artifacts/reports/legacy-build-root/web-source-before.json'],
            ['python3', 'tool/offline_cache.py', 'build/web'],
            ['node', 'tool/test_offline_cache.mjs', 'build/web'],
        ])
        self.assertTrue((self.root / 'artifacts/reports/verification/offline-cache.log').is_file())

    def test_checks_do_not_build(self):
        result, calls = self.run_script('verify.sh', '--checks')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(calls), 5)
        self.assertFalse(any('build' in call for call in calls))

    def test_ios_release_keeps_mode_specific_plugin_resolution(self):
        result, calls = self.run_script('verify.sh', '--ios')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(calls[-1], ['flutter fixture', 'build', 'ios', '--release', '--no-codesign'])
        self.assertIn(['flutter fixture', 'analyze', '--no-pub'], calls)

    def test_failures_stop_pipeline_and_keep_exit_code(self):
        stages = ['pub get', 'analyze', 'test --no-pub', 'smoke.py',
                  '--snapshot', 'build web', '--check-before',
                  'tool/offline_cache.py', 'test_offline_cache.mjs']
        for stage in stages:
            with self.subTest(stage=stage):
                (self.root / 'calls.tsv').unlink(missing_ok=True)
                result, calls = self.run_script(FAIL_STAGE=stage)
                self.assertEqual(result.returncode, 7, result.stdout + result.stderr)
                self.assertIn(stage, ' '.join(calls[-1]))
                self.assertNotIn('Verification completed', result.stdout)
                self.assertIn('fixture failure', result.stdout)

    def test_standalone_web_retains_default_pub_and_argument_boundaries(self):
        result, calls = self.run_script('build_web.sh', '--dart-define=LABEL=two words')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls[1], ['flutter fixture', 'build', 'web', '--release',
                                    '--no-web-resources-cdn', '--dart-define=LABEL=two words'])

    def test_native_debug_reuses_pub_get_then_runs_xctest(self):
        result, calls = self.run_script('verify_ios_native.sh')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        pub = calls.index(['flutter fixture', 'pub', 'get'])
        self.assertEqual(calls[pub + 1], ['flutter fixture', 'build', 'ios',
            '--simulator', '--debug', '--no-codesign', '--no-pub'])
        self.assertEqual(calls[-1][0], 'xcodebuild')
        self.assertIn('test', calls[-1])
        self.assertIn('CODE_SIGN_IDENTITY=-', calls[-1])
        self.assertNotIn('-allowProvisioningUpdates', calls[-1])

    def test_native_debug_failures_stop_before_later_gates(self):
        for stage in ('pub get', 'build ios', 'xcodebuild:-workspace'):
            with self.subTest(stage=stage):
                (self.root / 'calls.tsv').unlink(missing_ok=True)
                result, calls = self.run_script('verify_ios_native.sh', FAIL_STAGE=stage)
                self.assertEqual(result.returncode, 7, result.stdout + result.stderr)
                self.assertIn(stage, calls[-1][0] + ':' + ' '.join(calls[-1][1:]))
                self.assertNotIn('Native tests completed', result.stdout)

    def test_invalid_mode_or_concurrency_does_not_run_build_tools(self):
        for args, variables in [(('--bad',), {}), (('--web', '--checks'), {}),
                                (('--checks',), {'TEST_CONCURRENCY': '0'})]:
            with self.subTest(args=args, variables=variables):
                result, calls = self.run_script('verify.sh', *args, **variables)
                self.assertEqual(result.returncode, 2)
                self.assertEqual(calls, [])

    def test_help_does_not_run_tools(self):
        for script in ('verify.sh', 'verify_ios_native.sh'):
            with self.subTest(script=script):
                result, calls = self.run_script(script, '--help')
                self.assertEqual(result.returncode, 0)
                self.assertEqual(calls, [])

    def test_non_mac_ios_rejected_before_build(self):
        for script, args in [('verify.sh', ('--ios',)), ('verify_ios_native.sh', ())]:
            with self.subTest(script=script):
                (self.root / 'calls.tsv').unlink(missing_ok=True)
                result, calls = self.run_script(script, *args, FIXTURE_OS='Linux')
                self.assertEqual(result.returncode, 2)
                self.assertEqual(calls, [['uname', '-s']])


if __name__ == '__main__':
    unittest.main(verbosity=2)
