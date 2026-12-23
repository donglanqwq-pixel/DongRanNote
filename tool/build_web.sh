#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
flutter_command="${FLUTTER_BIN:-flutter}"
"${PYTHON_BIN:-python3}" tool/web_provenance.py --snapshot artifacts/reports/legacy-build-root/web-source-before.json
"$flutter_command" build web --release --no-web-resources-cdn "$@"
"${PYTHON_BIN:-python3}" tool/web_provenance.py build/web --check-before artifacts/reports/legacy-build-root/web-source-before.json
"${PYTHON_BIN:-python3}" tool/offline_cache.py build/web
