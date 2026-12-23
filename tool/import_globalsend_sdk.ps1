param(
    [Parameter(Mandatory)][string]$WindowsArchive,
    [Parameter(Mandatory)][string]$AndroidArchive,
    [string]$DartPackageDirectory,
    [string]$DartArchive,
    [switch]$Execute
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$project = Split-Path -Parent $PSScriptRoot
$destination = Join-Path $project 'third_party/globalsend_sdk'
$windowsPath = (Resolve-Path -LiteralPath $WindowsArchive).Path
$androidPath = (Resolve-Path -LiteralPath $AndroidArchive).Path
$dartDirectory = $null
if ($PSBoundParameters.ContainsKey('DartPackageDirectory') -and
    $PSBoundParameters.ContainsKey('DartArchive')) {
    throw 'Choose DartPackageDirectory or DartArchive, not both.'
}
if ($PSBoundParameters.ContainsKey('DartPackageDirectory')) {
    if ([string]::IsNullOrWhiteSpace($DartPackageDirectory) -or
        -not (Test-Path -LiteralPath $DartPackageDirectory -PathType Container)) {
        throw 'DartPackageDirectory must be an existing package directory.'
    }
    $dartDirectory = (Resolve-Path -LiteralPath $DartPackageDirectory).Path
    foreach ($name in @('pubspec.yaml', 'lib/globalsend_native.dart')) {
        if (-not (Test-Path -LiteralPath (Join-Path $dartDirectory $name) -PathType Leaf)) {
            throw "Dart package is missing $name"
        }
    }
}
$windows = [IO.Compression.ZipFile]::OpenRead($windowsPath)
$android = $null
$dartZip = $null
try {
    $android = [IO.Compression.ZipFile]::OpenRead($androidPath)
    if ($PSBoundParameters.ContainsKey('DartArchive')) {
        $dartPath = (Resolve-Path -LiteralPath $DartArchive).Path
        $dartZip = [IO.Compression.ZipFile]::OpenRead($dartPath)
    }
    $package = @($windows.Entries | Where-Object FullName -like '*/dart/globalsend_native/pubspec.yaml')
    if ($package.Count -ne 1) { throw 'Windows SDK must contain one Dart binding package.' }
    $suffix = 'dart/globalsend_native/pubspec.yaml'
    $prefix = $package[0].FullName.Substring(0, $package[0].FullName.Length - $suffix.Length)
    $copies = [Collections.Generic.List[object]]::new()
    foreach ($entry in $windows.Entries) {
        if ($entry.Name.Length -eq 0 -or -not $entry.FullName.StartsWith($prefix)) { continue }
        $relative = $entry.FullName.Substring($prefix.Length)
        $target = $null
        if ($relative -eq 'dart/globalsend_native/pubspec.yaml' -or
            $relative.StartsWith('dart/globalsend_native/lib/')) {
            if ($null -ne $dartDirectory -or $null -ne $dartZip) { continue }
            $target = 'dart/' + $relative.Substring('dart/globalsend_native/'.Length)
        } elseif ($relative -eq 'bin/globalsend_sdk.dll') {
            $target = 'windows/globalsend_sdk.dll'
        } elseif ($relative.StartsWith('third-party/')) {
            $target = 'licenses/' + $relative.Substring('third-party/'.Length)
        } elseif ($relative -eq 'candidate.json') {
            $target = 'windows/candidate.json'
        }
        if ($null -ne $target) {
            $copies.Add([pscustomobject]@{
                Entry = $entry; FilePath = $null; Target = $target
                Source = "$windowsPath!/$($entry.FullName)"; Bytes = $entry.Length
            })
        }
    }
    $dartSource = "$windowsPath!/${prefix}dart/globalsend_native"
    if ($null -ne $dartZip) {
        $dartPackages = @($dartZip.Entries | Where-Object FullName -like '*/bindings/dart/pubspec.yaml')
        if ($dartPackages.Count -ne 1) {
            throw 'DartArchive must contain one bindings/dart/pubspec.yaml.'
        }
        $dartPrefix = $dartPackages[0].FullName.Substring(0,
            $dartPackages[0].FullName.Length - 'pubspec.yaml'.Length)
        if ($null -eq $dartZip.GetEntry("${dartPrefix}lib/globalsend_native.dart")) {
            throw 'DartArchive is missing the native binding entry point.'
        }
        foreach ($entry in $dartZip.Entries) {
            if (-not $entry.Name -or -not $entry.FullName.StartsWith($dartPrefix)) { continue }
            $relative = $entry.FullName.Substring($dartPrefix.Length)
            if ($relative -ne 'pubspec.yaml' -and -not $relative.StartsWith('lib/')) { continue }
            $copies.Add([pscustomobject]@{
                Entry = $entry; FilePath = $null; Target = "dart/$relative"
                Source = "$dartPath!/$($entry.FullName)"; Bytes = $entry.Length
            })
        }
        $dartSource = "$dartPath!/$dartPrefix"
    }
    if ($null -ne $dartDirectory) {
        $dartSource = $dartDirectory
        $dartFiles = @((Get-Item -LiteralPath (Join-Path $dartDirectory 'pubspec.yaml')))
        $dartFiles += @(Get-ChildItem -LiteralPath (Join-Path $dartDirectory 'lib') -Recurse -File | Sort-Object FullName)
        foreach ($file in $dartFiles) {
            $relative = [IO.Path]::GetRelativePath($dartDirectory, $file.FullName)
            $copies.Add([pscustomobject]@{
                Entry = $null; FilePath = $file.FullName; Target = "dart/$relative"
                Source = $file.FullName; Bytes = $file.Length
            })
        }
    }
    foreach ($name in @('libglobalsend_sdk.so', 'libglobalsend_jni.so', 'libc++_shared.so')) {
        $entry = $android.GetEntry("jni/arm64-v8a/$name")
        if ($null -eq $entry) { throw "Android SDK is missing $name" }
        $copies.Add([pscustomobject]@{
            Entry = $entry; FilePath = $null; Target = "android/arm64-v8a/$name"
            Source = "$androidPath!/$($entry.FullName)"; Bytes = $entry.Length
        })
    }
    # Keep the official Java/JNI bridge and consumer rules together in the AAR.
    $copies.Add([pscustomobject]@{
        Entry = $null; FilePath = $androidPath; Target = 'android/globalsend_connected_provider.aar'
        Source = $androidPath; Bytes = (Get-Item -LiteralPath $androidPath).Length
    })
    foreach ($name in @('AndroidManifest.xml', 'classes.jar', 'proguard.txt')) {
        if ($null -eq $android.GetEntry($name)) { throw "Android SDK is missing $name" }
    }
    if (-not ($copies.Target -contains 'windows/globalsend_sdk.dll')) { throw 'Windows SDK core is missing.' }
    $root = [IO.Path]::GetFullPath($destination).TrimEnd([char[]]'\/') + [IO.Path]::DirectorySeparatorChar
    foreach ($copy in $copies) {
        $path = [IO.Path]::GetFullPath((Join-Path $destination $copy.Target))
        if (-not $path.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe SDK entry path.' }
        $copy | Add-Member -NotePropertyName Destination -NotePropertyValue $path
    }
    # Validate the complete copy plan before any managed file is replaced.
    foreach ($copy in $copies) {
        [pscustomobject]@{
            Source = $copy.Source; Destination = $copy.Destination
            Bytes = $copy.Bytes; Execute = $Execute.IsPresent
        }
        if ($Execute) {
            $null = [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy.Destination))
            if ($null -ne $copy.Entry) {
                [IO.Compression.ZipFileExtensions]::ExtractToFile($copy.Entry, $copy.Destination, $true)
            } else {
                Copy-Item -LiteralPath $copy.FilePath -Destination $copy.Destination
            }
        }
    }
    if ($Execute) {
        [ordered]@{
            windowsArchive = [IO.Path]::GetFileName($WindowsArchive)
            androidArchive = [IO.Path]::GetFileName($AndroidArchive)
            dartSource = $dartSource
            importedAt = [DateTimeOffset]::Now.ToString('o')
        } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $destination 'origin.json') -Encoding utf8
    }
} finally {
    if ($null -ne $dartZip) { $dartZip.Dispose() }
    if ($null -ne $android) { $android.Dispose() }
    $windows.Dispose()
}
