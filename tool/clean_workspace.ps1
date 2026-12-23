#Requires -Version 7.0
param([switch]$Execute)

$ErrorActionPreference = 'Stop'
$ProjectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')).TrimEnd('\')
$ExpectedArchiveLength = 16109624L
$ExpectedArchiveTime = [DateTimeOffset]::Parse('2026-11-12T14:30:48.6908597Z').UtcDateTime
$Targets = @(
    @{ Path = '.dart_tool\flutter_build'; Directory = $true; Reason = 'Flutter 编译中间产物' }
    @{ Path = '.dart_tool\hooks_runner'; Directory = $true; Reason = '原生依赖 hook 编译缓存' }
    @{ Path = 'DongRanNote.zip'; Directory = $false; Reason = '已核对无独有文件的旧源码归档' }
)

# Validate the workspace and every target before deleting anything.
$ancestor = Get-Item -LiteralPath $ProjectRoot -Force
while ($null -ne $ancestor) {
    if ($ancestor.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "拒绝清理重解析点路径：$($ancestor.FullName)"
    }
    $ancestor = $ancestor.Parent
}

$Plan = foreach ($target in $Targets) {
    $fullPath = [IO.Path]::GetFullPath((Join-Path $ProjectRoot $target.Path))
    if (-not $fullPath.StartsWith($ProjectRoot + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "清理路径超出项目：$fullPath"
    }
    # Check intermediate components even when the final target does not exist.
    $parent = [IO.DirectoryInfo]::new([IO.Path]::GetDirectoryName($fullPath))
    while ($null -ne $parent -and $parent.FullName.Length -gt $ProjectRoot.Length) {
        if ($parent.Exists -and ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "拒绝清理重解析点路径：$($parent.FullName)"
        }
        $parent = $parent.Parent
    }
    if (-not (Test-Path -LiteralPath $fullPath)) {
        [pscustomobject]@{ Path = $fullPath; Files = 0; Bytes = 0L; Reason = $target.Reason; Status = 'Absent' }
        continue
    }
    $item = Get-Item -LiteralPath $fullPath -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "拒绝清理重解析点：$fullPath"
    }
    if ($item.PSIsContainer -ne $target.Directory) {
        throw "清理目标类型已改变：$fullPath"
    }
    if (-not $target.Directory -and ($item.Length -ne $ExpectedArchiveLength -or $item.LastWriteTimeUtc -ne $ExpectedArchiveTime)) {
        throw "旧源码归档已变更，请重新核对后再清理：$fullPath"
    }
    $files = @($item)
    if ($target.Directory) {
        $children = @(Get-ChildItem -LiteralPath $fullPath -Force -Recurse)
        if ($children | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }) {
            throw "清理目录含重解析点：$fullPath"
        }
        $files = @($children | Where-Object { -not $_.PSIsContainer })
    }
    [pscustomobject]@{
        Path = $fullPath
        Files = $files.Count
        Bytes = [long](($files | Measure-Object Length -Sum).Sum)
        Reason = $target.Reason
        Status = 'Planned'
    }
}

$Plan | Select-Object Path, Files, @{ Name = 'MiB'; Expression = { [math]::Round($_.Bytes / 1MB, 2) } }, Reason, Status | Format-Table -AutoSize
$TotalMiB = [math]::Round(($Plan | Measure-Object Bytes -Sum).Sum / 1MB, 2)
if (-not $Execute) {
    Write-Host "仅预览，未删除文件。预计释放 $TotalMiB MiB；确认后使用 -Execute。"
    return
}

$busy = @(Get-CimInstance Win32_Process | Where-Object {
    $_.Name -match '^dart(\.exe)?$' -and $_.CommandLine -match 'flutter_tools.snapshot|DongRanNote'
})
if ($busy.Count) {
    throw 'Flutter/Dart 任务正在运行；请先结束相关构建或调试，再执行清理。'
}

foreach ($entry in $Plan | Where-Object Status -eq 'Planned') {
    $item = Get-Item -LiteralPath $entry.Path -Force
    if ($item.PSIsContainer) {
        Remove-Item -LiteralPath $entry.Path -Recurse -Force
    } else {
        Remove-Item -LiteralPath $entry.Path -Force
    }
    if (Test-Path -LiteralPath $entry.Path) {
        throw "清理未完成：$($entry.Path)"
    }
    Write-Host "已删除：$($entry.Path)"
}
Write-Host "清理完成，释放约 $TotalMiB MiB。build/web、笔记数据、凭据和 Git 历史均不在删除清单内。"
