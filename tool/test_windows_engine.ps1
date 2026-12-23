$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'project_environment.ps1')
$previous = $env:DONRANNOTE_DATA_DIR
$env:DONRANNOTE_DATA_DIR = Join-Path $root ('build/tool-temp/windows-native-engine/' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '/app-data')
New-Item -ItemType Directory -Force -Path $env:DONRANNOTE_DATA_DIR | Out-Null
Push-Location $root
try {
    Invoke-ProjectEnvironment -ProjectRoot $root -Action {
        flutter test -d windows integration_test/windows_native_smoke_test.dart
        if ($LASTEXITCODE -ne 0) { throw 'Windows engine integration test failed.' }
    }
} finally {
    Pop-Location
    $env:DONRANNOTE_DATA_DIR = $previous
}
