param([string]$FlutterBin = 'flutter', [string]$PythonBin = 'python')
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'project_environment.ps1')
Push-Location $root
try {
    Invoke-ProjectEnvironment -ProjectRoot $root -Action {
        $output = Join-Path $root 'artifacts/releases/windows-native'
        New-Item -ItemType Directory -Force -Path $output | Out-Null
        $before = Join-Path $output 'source-before.json'
        & $PythonBin tool/web_provenance.py --platform windows --snapshot $before
        if ($LASTEXITCODE -ne 0) { throw 'Cannot record native source inputs.' }
        & $FlutterBin --no-version-check build windows --release
        if ($LASTEXITCODE -ne 0) { throw 'Flutter Windows native build failed.' }
        $release = Join-Path $root 'build/windows/x64/runner/Release'
        & $PythonBin tool/web_provenance.py --platform windows --check-before $before --snapshot (Join-Path $release 'build-provenance.json')
        if ($LASTEXITCODE -ne 0) { throw 'Source changed during native build; bundle was not packaged.' }
        foreach ($name in @('DongRanNote.exe', 'flutter_windows.dll', 'globalsend_sdk.dll', 'data/icudtl.dat', 'data/flutter_assets/AssetManifest.bin')) {
            if (-not (Test-Path -LiteralPath (Join-Path $release $name) -PathType Leaf)) {
                throw "Native Windows bundle is incomplete: $name"
            }
        }
        $forbidden = @(Get-ChildItem -LiteralPath $release -File | Where-Object { $_.Name -match '^(electron|chrome|node)(\.|_)|\.asar$' })
        if ($forbidden.Count) { throw 'Unexpected browser runtime in native bundle.' }
        $version = ((Get-Content -LiteralPath 'pubspec.yaml' | Select-String '^version:').Line -split ':',2)[1].Trim()
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $archive = Join-Path $output "DongRanNote-$version-windows-x64-$stamp.zip"
        if (Test-Path -LiteralPath $archive) { throw "Existing deliverable will not be overwritten: $archive" }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [IO.Compression.ZipFile]::CreateFromDirectory($release, $archive, [IO.Compression.CompressionLevel]::Optimal, $false)
        $zip = [IO.Compression.ZipFile]::OpenRead($archive)
        try {
            foreach ($entry in $zip.Entries) {
                if ($entry.Name) {
                    $stream = $entry.Open()
                    try { $stream.CopyTo([IO.Stream]::Null) } finally { $stream.Dispose() }
                }
            }
        } finally { $zip.Dispose() }
        [ordered]@{platform='windows-native'; version=$version; archive=$archive; bytes=(Get-Item -LiteralPath $archive).Length} |
            ConvertTo-Json | Set-Content -LiteralPath (Join-Path $output 'package.json') -Encoding utf8
        Write-Output $archive
    }
} finally { Pop-Location }
