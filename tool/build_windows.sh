#!/usr/bin/env bash
set -euo pipefail

# Historical Electron build only. Current native Windows releases use
# PowerShell 7: ./tool/build_windows.ps1 (see docs/BUILDING.md).
# Build the local Electron wrapper around an already-completed Flutter Web
# release. Does not invoke Flutter, publish artifacts, or require Wine.
printf '%s\n' '历史 Electron 构建入口；当前原生 Windows 版请使用 PowerShell 7 运行 ./tool/build_windows.ps1，详见 docs/BUILDING.md。' >&2
project_root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
web_input="${WEB_BUILD_DIR:-$project_root/build/web}"
cd "$project_root/desktop"
export NPM_CONFIG_CACHE="${NPM_CONFIG_CACHE:-$PWD/.cache/npm}"
export ELECTRON_CACHE="${ELECTRON_CACHE:-$PWD/.cache/electron}"
export electron_config_cache="$ELECTRON_CACHE"
export ELECTRON_BUILDER_CACHE="${ELECTRON_BUILDER_CACHE:-$PWD/.cache/builder}"
export TMPDIR="${TMPDIR:-$PWD/.cache/tmp}"
export CSC_IDENTITY_AUTO_DISCOVERY=false
mkdir -p "$TMPDIR" evidence
if [[ -n "${HTTP_PROXY:-}" || -n "${HTTPS_PROXY:-}" ]]; then
  export ELECTRON_GET_USE_PROXY=1
  export GLOBAL_AGENT_HTTP_PROXY="${HTTP_PROXY:-${HTTPS_PROXY:-}}"
  export GLOBAL_AGENT_HTTPS_PROXY="${HTTPS_PROXY:-${HTTP_PROXY:-}}"
fi
node -e 'const [major,minor]=process.versions.node.split(".").map(Number);if(major<22||(major===22&&minor<12))throw new Error("Node 22.12+ is required");'
npm ci --no-audit --no-fund
node scripts/prepare-web.mjs "$web_input" | tee evidence/final-web-staging.json
npm test | tee evidence/node-tests.log
npm run dist:windows
node scripts/check-artifacts.mjs
