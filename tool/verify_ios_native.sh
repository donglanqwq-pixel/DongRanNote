#!/usr/bin/env bash
# Simulator tests use local ad-hoc signatures, never an Apple account/certificate.
# The separate iPhoneOS release/IPA remains unsigned.
set -euo pipefail

if [[ "${1:-}" == --help || "${1:-}" == -h ]]; then
  cat <<'HELP'
Usage: bash tool/verify_ios_native.sh
Requires Xcode 26+, an iPad Simulator, Python 3.9+, CMake, Ninja and Flutter.
FLUTTER_BIN overrides Flutter. IOS_SIMULATOR_ID selects an available iPad UDID.
Simulator boot is bounded to 180 seconds. XCTest failure is never suppressed.
Tests use local ad-hoc signing, not a developer certificate or provisioning.
No device application is signed, archived, published, or uploaded by this script.
Evidence is stored under artifacts/reports/verification/ios-native-<UTC timestamp>.
HELP
  exit 0
fi
[[ "$#" -eq 0 ]] || { echo 'Unknown argument; use --help.' >&2; exit 2; }
[[ "$(uname -s)" == Darwin ]] || { echo 'Native iOS tests require macOS/Xcode; no tests ran.' >&2; exit 2; }
project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
cd -- "$project_dir"
tool_temp="$project_dir/build/tool-temp"
mkdir -p "$tool_temp"
export TEMP="$tool_temp" TMP="$tool_temp" TMPDIR="$tool_temp"
flutter_bin="${FLUTTER_BIN:-flutter}"
for required in "$flutter_bin" xcodebuild xcrun python3; do
  command -v "$required" >/dev/null 2>&1 || { printf 'Missing tool: %s\n' "$required" >&2; exit 2; }
done
export CI=true FLUTTER_SUPPRESS_ANALYTICS=true
run_id="ios-native-$(date -u +%Y%m%dT%H%M%SZ)-$$"
run_dir="artifacts/reports/verification/$run_id"
derived_data="$project_dir/build/$run_id/DerivedData"
mkdir -p "$run_dir" "$derived_data"
xcodebuild -version | tee "$run_dir/xcode-version.log"
"$flutter_bin" --version | tee "$run_dir/flutter-version.log"
xcrun simctl list devices available --json > "$run_dir/simulators.json"

simulator_id="$(python3 - "$run_dir/simulators.json" "${IOS_SIMULATOR_ID:-}" <<'PY'
import json, re, sys
from pathlib import Path
inventory = json.loads(Path(sys.argv[1]).read_text(encoding='utf-8'))
requested = sys.argv[2]
candidates = []
for runtime, devices in inventory.get('devices', {}).items():
    match = re.search(r'\.iOS-(\d+(?:-\d+)*)$', runtime)
    if not match:
        continue
    version = tuple(map(int, match[1].split('-')))
    for device in devices:
        if device.get('isAvailable') is not True or not device.get('name', '').startswith('iPad'):
            continue
        udid = device.get('udid', '')
        if not re.fullmatch(r'[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}', udid):
            continue
        candidates.append((device.get('state') == 'Booted', version, udid))
if requested:
    if not any(item[2] == requested for item in candidates):
        sys.exit('Requested iPad simulator is unavailable or invalid; no fallback used.')
    print(requested)
elif candidates:
    print(max(candidates)[2])
else:
    sys.exit('No available iPad simulator; install an iOS runtime in Xcode.')
PY
)"
printf 'Simulator: %s\n' "$simulator_id" | tee "$run_dir/destination.log"
# -b boots a shutdown device and waits for boot readiness. Bound it so a wedged
# CoreSimulator cannot occupy the whole runner; retain the error in the log.
python3 - "$simulator_id" <<'PY' 2>&1 | tee "$run_dir/boot.log"
import subprocess, sys
try:
    subprocess.run(['xcrun', 'simctl', 'bootstatus', sys.argv[1], '-b'], check=True, timeout=180)
except subprocess.TimeoutExpired:
    sys.exit('Simulator boot timed out after 180s; XCTest was not started.')
except subprocess.CalledProcessError as error:
    sys.exit(error.returncode)
PY
"$flutter_bin" pub get 2>&1 | tee "$run_dir/pub-get.log"
"$flutter_bin" build ios --simulator --debug --no-codesign --no-pub 2>&1 | tee "$run_dir/build.log"
# Only the Simulator test host is ad-hoc signed (identity '-'). No distribution
# or development identity, profile, account login, or automatic provisioning.
xcodebuild \
  -workspace ios/Runner.xcworkspace \
  -scheme Runner \
  -configuration Debug \
  -sdk iphonesimulator \
  -destination "platform=iOS Simulator,id=$simulator_id" \
  -destination-timeout 120 \
  -derivedDataPath "$derived_data" \
  -resultBundlePath "$run_dir/RunnerTests.xcresult" \
  -parallel-testing-enabled NO \
  -only-testing:RunnerTests \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= \
  test 2>&1 | tee "$run_dir/tests.log"
printf 'Native tests completed. Evidence: %s\n' "$run_dir"
