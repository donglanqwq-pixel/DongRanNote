param(
    [string]$InstallDirectory = 'E:/Programs/DongRanNote',
    [string]$PackageRecord = 'artifacts/releases/windows-native/package.json'
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'project_environment.ps1')
Push-Location $root
try {
    Invoke-ProjectEnvironment -ProjectRoot $root -Action {
        $process = [Diagnostics.Process]::GetCurrentProcess()
        if ($process.PriorityClass -notin @('Idle', 'BelowNormal')) {
            $process.PriorityClass = 'BelowNormal'
        }
        $buildRoot = [IO.Path]::GetFullPath((Join-Path $root 'build')) + [IO.Path]::DirectorySeparatorChar
        $releaseRoot = [IO.Path]::GetFullPath((Join-Path $root 'artifacts/releases')) + [IO.Path]::DirectorySeparatorChar
        function Test-ProjectPackagePath([string]$Path) {
            $Path.StartsWith($buildRoot, [StringComparison]::OrdinalIgnoreCase) -or
                $Path.StartsWith($releaseRoot, [StringComparison]::OrdinalIgnoreCase)
        }
        $recordPath = [IO.Path]::GetFullPath($PackageRecord)
        if (-not (Test-ProjectPackagePath $recordPath)) {
            throw 'Package record must be inside the project build or release directory.'
        }
        $package = Get-Content -LiteralPath $recordPath -Raw | ConvertFrom-Json
        $archive = [IO.Path]::GetFullPath($package.archive)
        if (-not (Test-ProjectPackagePath $archive)) {
            throw 'Package must be a project build output.'
        }
        $install = [IO.Path]::GetFullPath($InstallDirectory).TrimEnd([char[]]'\/')
        $executable = Join-Path $install 'DongRanNote.exe'
        if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
            throw "Existing Windows installation not found: $executable"
        }
        function Get-InstalledProcess {
            @(Get-Process -Name DongRanNote -ErrorAction SilentlyContinue | Where-Object {
                $_.Path -and [string]::Equals($_.Path, $executable, [StringComparison]::OrdinalIgnoreCase)
            })
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [IO.Compression.ZipFile]::OpenRead($archive)
        try {
            foreach ($required in @('DongRanNote.exe', 'data/app.so', 'globalsend_sdk.dll')) {
                if (-not $zip.GetEntry($required)) { throw "Incomplete bundle: $required" }
            }
            # Read the complete managed inventory before requesting application exit.
            $plan = @(foreach ($entry in $zip.Entries) {
                if (-not $entry.Name) { continue }
                if ($entry.FullName -match '(^[/\\]|(^|[/\\])\.\.([/\\]|$)|:)') {
                    throw 'Unsafe bundle member.'
                }
                $relative = $entry.FullName.Replace('/', [IO.Path]::DirectorySeparatorChar)
                $target = [IO.Path]::GetFullPath((Join-Path $install $relative))
                if (-not $target.StartsWith($install + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
                    throw 'Bundle target escapes the installation.'
                }
                $stream = $entry.Open()
                $memory = [IO.MemoryStream]::new()
                try { $stream.CopyTo($memory); $bytes = $memory.ToArray() }
                finally { $stream.Dispose(); $memory.Dispose() }
                [pscustomobject]@{relative = $relative; target = $target; bytes = $bytes}
            })
            $closed = @()
            foreach ($running in @(Get-InstalledProcess)) {
                $closed += $running.Id
                if (-not $running.CloseMainWindow()) {
                    throw "Cannot request normal application exit (PID $($running.Id))."
                }
                if (-not $running.WaitForExit(20000)) {
                    throw 'Application has not completed its save/exit guard; installation was not changed.'
                }
            }
            # Assets first, Dart entry point next, provenance last.
            $plan = @($plan | Sort-Object @{Expression = {
                if ($_.relative -eq 'build-provenance.json') { 2 }
                elseif ($_.relative -eq 'data\app.so') { 1 }
                else { 0 }
            }})
            $changed = @()
            foreach ($file in $plan) {
                if (@(Get-InstalledProcess).Count) { throw 'Application reopened during deployment; update stopped.' }
                if ((Test-Path -LiteralPath $file.target -PathType Leaf) -and
                    [Linq.Enumerable]::SequenceEqual([byte[]][IO.File]::ReadAllBytes($file.target), [byte[]]$file.bytes)) { continue }
                [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($file.target)) | Out-Null
                $temporary = $file.target + '.update-' + [Guid]::NewGuid().ToString('N')
                try {
                    [IO.File]::WriteAllBytes($temporary, $file.bytes)
                    if (@(Get-InstalledProcess).Count) { throw 'Application reopened before replacement; update stopped.' }
                    [IO.File]::Move($temporary, $file.target, $true)
                } finally {
                    if (Test-Path -LiteralPath $temporary -PathType Leaf) { Remove-Item -LiteralPath $temporary }
                }
                $changed += $file.relative
            }
            foreach ($file in $plan) {
                if (-not [Linq.Enumerable]::SequenceEqual([byte[]][IO.File]::ReadAllBytes($file.target), [byte[]]$file.bytes)) {
                    throw "Installed file differs from bundle: $($file.relative)"
                }
            }
            # The shell may cache a blank document for the default (,0) icon
            # after replacing an executable. Select IDI_APP_ICON in Runner.rc
            # for existing stock links, leaving user-chosen icons untouched.
            $updatedShortcuts = @()
            $programs = [Environment]::GetFolderPath('Programs')
            $shell = New-Object -ComObject WScript.Shell
            foreach ($name in @('Dong Ran Note.lnk', 'DongRanNote.lnk', '冬冉Note.lnk')) {
                $path = Join-Path $programs $name
                if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { continue }
                $link = $shell.CreateShortcut($path)
                if ($link.TargetPath -ne $executable -or
                    $link.IconLocation -notin @('', ',0', "$executable,0")) { continue }
                $link.IconLocation = "$executable,-101"
                $link.Save()
                $updatedShortcuts += $name
            }
            $reportPath = Join-Path $root 'artifacts/reports/verification/windows-programs-deployment.json'
            [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($reportPath)) | Out-Null
            [ordered]@{
                status = 'installed'; deployedAt = (Get-Date).ToString('o')
                executable = $executable; deployedTo = $install; sourceArchive = $archive
                version = $package.version; fileEntries = $plan.Count; changedFiles = $changed
                updatedShortcutIcons = $updatedShortcuts
                normalCloseRequestedPids = $closed; forcedClose = $false; launched = $false
                managedFilesVerified = $true; existingDataDirectoryChanged = $false; computerUseUsed = $false
            } | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $reportPath -Encoding utf8
            Get-Content -LiteralPath $reportPath -Raw
        } finally { $zip.Dispose() }
    }
} finally { Pop-Location }
