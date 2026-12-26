#!/usr/bin/env bash
# Reproduce the local checks. This script does not sign, publish or upload an app.
set -euo pipefail

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd -- "$project_dir"

flutter_bin="${FLUTTER_BIN:-flutter}"
python_bin="${PYTHON_BIN:-python3}"
test_concurrency="${TEST_CONCURRENCY:-2}"
mode="${1:---web}"

case "$mode" in
  --web|--ios|--checks) ;;
  --help|-h)
    cat <<'HELP'
Usage: tool/verify.sh [--web | --ios | --checks]

--web     Analyze, run Flutter tests and synthetic ML regression, then build the
          self-contained release web bundle (default).
--ios     Run the same checks, then build an unsigned iOS release on macOS.
--checks  Run checks without an application build.

Environment: FLUTTER_BIN (default flutter), PYTHON_BIN (default python3),
             TEST_CONCURRENCY (default 2).
Use Flutter 3.50.0. Install clang for native PDF tests
on Linux, or use Xcode's command-line tools on macOS.
Logs are written under artifacts/reports/verification. Synthetic checks are not evidence of
human handwriting accuracy or Apple Pencil hardware behavior.
HELP
    exit 0
    ;;
  *) printf 'Unknown option: %s\n' "$mode" >&2; exit 2 ;;
esac
if [[ "$#" -gt 1 ]]; then
  printf 'Only one mode may be specified. Run tool/verify.sh --help.\n' >&2
  exit 2
fi
if [[ "$mode" == --ios && "$(uname -s)" != Darwin ]]; then
  printf 'The iOS build requires macOS and Xcode. Use --web or --checks here.\n' >&2
  exit 2
fi
if ! command -v "$flutter_bin" >/dev/null 2>&1; then
  printf 'Flutter was not found: %s (set FLUTTER_BIN to its executable path).\n' "$flutter_bin" >&2
  exit 2
fi
if ! command -v "$python_bin" >/dev/null 2>&1; then
  printf 'Python was not found: %s (set PYTHON_BIN to its executable path).\n' "$python_bin" >&2
  exit 2
fi
if [[ ! "$test_concurrency" =~ ^[1-9][0-9]*$ ]]; then
  printf 'TEST_CONCURRENCY must be a positive integer.\n' >&2
  exit 2
fi

export CI=true
export FLUTTER_SUPPRESS_ANALYTICS=true
mkdir -p artifacts/reports/verification

run_check() {
  local name="$1"
  shift
  printf '\nRunning %s\n' "$name"
  "$@" 2>&1 | tee "artifacts/reports/verification/$name.log"
}

run_check flutter-version "$flutter_bin" --version
run_check pub-get "$flutter_bin" pub get
run_check analyze "$flutter_bin" analyze --no-pub
run_check tests "$flutter_bin" test --no-pub --concurrency="$test_concurrency" --coverage --reporter=expanded
run_check ml-synthetic "$python_bin" ml_workspace/evaluation/smoke.py --output artifacts/reports/verification/ml-synthetic

case "$mode" in
  --web)
    run_check build-web env FLUTTER_BIN="$flutter_bin" PYTHON_BIN="$python_bin" bash tool/build_web.sh --no-pub
    run_check offline-cache node tool/test_offline_cache.mjs build/web
    ;;
  --ios)
    # Release builds must regenerate plugin registration for release mode.
    run_check build-ios "$flutter_bin" build ios --release --no-codesign
    ;;
esac
printf '\nVerification completed: %s. Logs: artifacts/reports/verification\n' "$mode"
