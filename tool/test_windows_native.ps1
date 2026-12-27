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
    $ephemeral = Join-Path $root 'windows/flutter/ephemeral'
    $runDragTarget = $false
    if (-not $SystemOcrOnly) {
        $requiredEngineFiles = @(
            'flutter_windows.dll', 'flutter_windows.dll.lib',
            'cpp_client_wrapper/standard_codec.cc',
            'cpp_client_wrapper/core_implementations.cc',
            'cpp_client_wrapper/include/flutter/method_channel.h'
        )
        $runDragTarget = @($requiredEngineFiles | Where-Object {
            -not (Test-Path -LiteralPath (Join-Path $ephemeral $_) -PathType Leaf)
        }).Count -eq 0
    }
    # Explicitly clear a previous CMake cache entry when the engine is missing
    # or this invocation only requests OCR.
    $enginePath = if ($runDragTarget) { $ephemeral.Replace('\', '/') } else { '' }
    & $cmake -S (Join-Path $root 'test/windows_native') -B $output -A x64 "-DNOTES_FLUTTER_EPHEMERAL=$enginePath"
    if ($LASTEXITCODE -ne 0) { throw 'Native test configuration failed.' }
    if ($SystemOcrOnly) {
        & $cmake --build $output --config Release --target notes_system_ocr_test
    } else {
        $targets = @('notes_transfer_test', 'notes_window_placement_test')
        if ($runDragTarget) { $targets += 'notes_drag_target_current_test' }
        & $cmake --build $output --config Release --target @targets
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
    if ($runDragTarget) {
        $previousPath = $env:PATH
        try {
            $env:PATH = "$ephemeral;$previousPath"
            & (Join-Path $output 'Release/notes_drag_target_current_test.exe') (Join-Path $output 'drag-target-fixtures')
            if ($LASTEXITCODE -ne 0) { throw 'Native drag target contract failed.' }
        } finally {
            $env:PATH = $previousPath
        }
    } else {
        Write-Warning '未运行当前版本 OLE Target 用例：缺少 Flutter Windows 引擎产物；生成 Windows Runner 后再运行。'
    }
}
