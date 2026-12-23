param(
    [string]$OutputDirectory = 'build/web',
    [string]$FlutterBin = 'flutter',
    [string]$PythonBin = 'python',
    [switch]$SkipWasmDryRun
)
$ErrorActionPreference = 'Stop'
$root = (Split-Path -Parent $PSScriptRoot).TrimEnd([char[]]'\/')
. (Join-Path $PSScriptRoot 'project_environment.ps1')
$output = [IO.Path]::GetFullPath($(if ([IO.Path]::IsPathRooted($OutputDirectory)) {
    $OutputDirectory
} else { Join-Path $root $OutputDirectory })).TrimEnd([char[]]'\/')
if (-not $output.StartsWith($root + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Web output must stay inside this project.'
}
Push-Location $root
try {
    Invoke-ProjectEnvironment -ProjectRoot $root -Action {
        # Keep Flutter's asset/dependency paths project-relative on Windows, after
        # validating the resolved destination above.
        $relativeOutput = [IO.Path]::GetRelativePath($root, $output).Replace('\', '/')
        # Run flutter pub get before building. Freeze dependency resolution while
        # binding this release to the exact source and lockfile used to compile it.
        & $PythonBin tool/web_provenance.py --snapshot artifacts/reports/legacy-build-root/web-source-before.json
        if ($LASTEXITCODE -ne 0) { throw 'Cannot capture Web build inputs.' }
        $buildArguments = @('build', 'web', '--release', '--no-pub', '--no-web-resources-cdn', '--output', $relativeOutput)
        if ($SkipWasmDryRun) { $buildArguments += '--no-wasm-dry-run' }
        & $FlutterBin @buildArguments
        if ($LASTEXITCODE -ne 0) { throw 'Web compilation failed.' }
        foreach ($required in @('assets/AssetManifest.bin', 'assets/FontManifest.json',
            'assets/assets/fonts/NotoSansSC-Regular.ttf', 'assets/assets/fonts/NotoSerifSC-Regular.ttf',
            'assets/assets/fonts/NotoSansMono-Regular.ttf', 'assets/assets/fonts/OFL.txt',
            'assets/assets/fonts/OFL-NotoSerifSC.txt', 'assets/assets/fonts/OFL-NotoSansMono.txt', 'assets/assets/branding/app-icon.png',
            'assets/assets/models/scribble_intent_v2.json')) {
            if (-not (Test-Path -LiteralPath (Join-Path $output $required) -PathType Leaf)) {
                throw "Web output is incomplete: $required"
            }
        }
        & $PythonBin tool/web_provenance.py $output --check-before artifacts/reports/legacy-build-root/web-source-before.json
        if ($LASTEXITCODE -ne 0) { throw 'Web source inputs changed during compilation.' }
        & $PythonBin tool/offline_cache.py $output
        if ($LASTEXITCODE -ne 0) { throw 'Cannot generate the offline manifest.' }
    }
} finally {
    Pop-Location
}
