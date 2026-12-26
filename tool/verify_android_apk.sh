#!/usr/bin/env bash
# Verify already-built APK files. This does not install an app or claim device testing.
set -euo pipefail
project_root="$(cd "$(dirname "$0")/.." && pwd)"
android_sdk="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [[ -z "$android_sdk" ]]; then
  echo 'Set ANDROID_HOME to the installed Android SDK.' >&2
  exit 2
fi
build_tools="${ANDROID_BUILD_TOOLS:-36.0.0}"
signer="$android_sdk/build-tools/$build_tools/apksigner"
aligner="$android_sdk/build-tools/$build_tools/zipalign"
aapt="$android_sdk/build-tools/$build_tools/aapt2"
for program in "$signer" "$aligner" "$aapt"; do
  [[ -x "$program" ]] || { echo "Missing Android tool: $program" >&2; exit 2; }
done
if [[ "$#" -eq 0 ]]; then
  shopt -s nullglob
  set -- "$project_root"/build/app/outputs/flutter-apk/*release.apk
fi
[[ "$#" -gt 0 ]] || { echo 'No release APKs found.' >&2; exit 2; }
for apk in "$@"; do
  echo "Verifying $(basename "$apk")"
  bytes=$(wc -c < "$apk")
  if (( bytes > 25000000 )); then
    echo "APK exceeds the 25 MB distribution limit: $bytes bytes" >&2
    exit 1
  fi
  "$signer" verify --verbose --print-certs "$apk"
  "$aligner" -c -P 16 4 "$apk"
  "$aapt" dump badging "$apk"
  "$aapt" dump permissions "$apk"
  sha256sum "$apk"
done
python3 "$project_root/tool/verify_android_elf.py" "$@"
