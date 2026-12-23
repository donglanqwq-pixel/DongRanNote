$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'project_environment.ps1')
Invoke-ProjectEnvironment -ProjectRoot $root -Action {
    $ephemeral=Join-Path $root 'windows/flutter/ephemeral'
    if(-not(Test-Path -LiteralPath (Join-Path $ephemeral 'flutter_windows.dll.lib'))) {
        throw 'Build the Windows Runner before running the window host fixture.'
    }
    $locator=Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
    $studio=& $locator -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
    if(-not $studio){throw 'Visual Studio C++ tools are required.'}
    $cmake=Join-Path $studio 'Common7/IDE/CommonExtensions/Microsoft/CMake/CMake/bin/cmake.exe'
    $output=Join-Path $root 'build/tool-temp/windows-window-host'
    & $cmake -S (Join-Path $root 'test/windows_native') -B $output -A x64 "-DNOTES_FLUTTER_EPHEMERAL=$ephemeral"
    if($LASTEXITCODE){throw 'Window host fixture configuration failed.'}
    & $cmake --build $output --config Release --target notes_window_host_test
    if($LASTEXITCODE){throw 'Window host fixture compilation failed.'}
    $previousPath=$env:PATH
    try {
        $env:PATH="$ephemeral;$env:PATH"
        & (Join-Path $output 'Release/notes_window_host_test.exe') (Join-Path $output 'fixtures')
        if($LASTEXITCODE){throw 'Window host fixture failed.'}
    } finally { $env:PATH=$previousPath }
}
