param([switch]$SystemOcrOnly)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'project_environment.ps1')
Invoke-ProjectEnvironment -ProjectRoot $root -Action {
    $locator = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    $studio = & $locator -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if (-not $studio) { throw 'Visual Studio C++ tools are required.' }
    $cmake = Join-Path $studio 'Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe'
    $output = Join-Path $root 'build/tool-temp/windows-native-contract'
    & $cmake -S (Join-Path $root 'test/windows_native') -B $output -A x64
    if ($LASTEXITCODE -ne 0) { throw 'Native test configuration failed.' }
    if ($SystemOcrOnly) {
        & $cmake --build $output --config Release --target notes_system_ocr_test
    } else {
        & $cmake --build $output --config Release
    }
    if ($LASTEXITCODE -ne 0) { throw 'Native test compilation failed.' }
    if ($SystemOcrOnly) {
        & (Join-Path $output 'Release/notes_system_ocr_test.exe') (Join-Path $root 'test/windows_native/system_ocr_fixture.png')
        if ($LASTEXITCODE -ne 0) { throw 'System OCR contract failed.' }
        return
    }
    & (Join-Path $output 'Release/notes_transfer_test.exe') (Join-Path $output 'fixtures')
    if ($LASTEXITCODE -ne 0) { throw 'Native transfer contract failed.' }
    & (Join-Path $output 'Release/notes_window_placement_test.exe') (Join-Path $output 'window-fixtures')
    if ($LASTEXITCODE -ne 0) { throw 'Native window placement contract failed.' }
}
