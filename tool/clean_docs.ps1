#Requires -Version 7.0
param([switch]$Execute)

$ErrorActionPreference = 'Stop'
$ProjectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..')).TrimEnd('\')
$DocsRoot = Join-Path $ProjectRoot 'docs'
$RequiredGuides = @(
    'README.md', 'USAGE.md', 'BUILDING.md', 'PLATFORMS.md', 'ARCHITECTURE.md',
    'API.md', 'requirements.zh-CN.md', 'storage-format.md', 'ML_AND_INPUT_VALIDATION.md'
)
# Exact obsolete Markdown paths only: original materials and evidence stay intact.
$ObsoletePaths = @'
CHANGELOG.md
docs/ANDROID_RELEASE.md
docs/CHUNK_STORE_PROTOCOL_REVIEW.md
docs/DEVELOPMENT_STATE.md
docs/HOLD_TO_SHAPE.md
docs/IOS_MANUAL_SIGNING.md
docs/IOS_RELEASE_CHECKLIST.md
docs/NATIVE_STORE_SNAPSHOT_PROTECTION.md
docs/PAGE_RECORD_COMPRESSION_ROLLOUT.md
docs/RELEASE_0.2.md
docs/RELEASE_0.3.1.md
docs/RELEASE_0.3.md
docs/requirements-audit.md
docs/SCRIBBLE_ERASE_PERFORMANCE.md
docs/VALIDATION_REPORT.md
docs/WINDOWS_RELEASE.md
docs/evidence/android-rules-probe.md
docs/experiments/CHUNK_ADAPTER_OPT_IN.md
docs/experiments/CHUNK_STORE_PROTOTYPE.md
docs/experiments/CHUNKED_REPOSITORY_FIXTURE.md
docs/experiments/DISPLAY_RESOLUTION_CANDIDATE.md
docs/experiments/ERASE_COLLECTOR_PERFORMANCE_CANDIDATE.md
docs/experiments/ERASER_SEGMENT_INDEX_CANDIDATE.md
docs/experiments/FEATURE_DEFAULTS_AUDIT.md
docs/experiments/INCREMENTAL_OBJECT_STORE_EXPERIMENT.md
docs/experiments/ISOLATED_STORAGE_TEST_GATE.md
docs/experiments/ITERATION_TOOL_ROWS_BRUSH_POPOVER.md
docs/experiments/OPT_IN_INDEXEDDB_SNAPSHOT.md
docs/experiments/STROKE_SAVE_BUDGET_BOUNDARY.md
docs/experiments/STROKE_SAVE_SESSION_EXPERIMENT.md
docs/history/DEVELOPMENT_LOG_20261113.md
docs/history/DEVELOPMENT_LOG_20261114.md
docs/history/DEVELOPMENT_STATE_20261112.md
docs/history/ITERATION_0.2_AUDIT.md
docs/history/ITERATION_DONGLAN_APP_ICON.md
docs/history/ITERATION_DONGLAN_AUDIT_ANALYSIS.md
docs/history/ITERATION_DONGLAN_BROWSER_PAINT.md
docs/history/ITERATION_DONGLAN_COLOR_WHEEL.md
docs/history/ITERATION_DONGLAN_COPY.md
docs/history/ITERATION_DONGLAN_CROSS_PAGE_PREVIEW.md
docs/history/ITERATION_DONGLAN_ERASE_TABLE.md
docs/history/ITERATION_DONGLAN_ERASER.md
docs/history/ITERATION_DONGLAN_EXPORT_INPUT.md
docs/history/ITERATION_DONGLAN_FULL_WIDTH.md
docs/history/ITERATION_DONGLAN_FULLSCREEN.md
docs/history/ITERATION_DONGLAN_GESTURE_AUDIT.md
docs/history/ITERATION_DONGLAN_INPUT_RESPONSIVENESS.md
docs/history/ITERATION_DONGLAN_LARGE_ERASE.md
docs/history/ITERATION_DONGLAN_LATEST_SOURCE.md
docs/history/ITERATION_DONGLAN_LONG_PRESS.md
docs/history/ITERATION_DONGLAN_LUCIDE.md
docs/history/ITERATION_DONGLAN_MENUS.md
docs/history/ITERATION_DONGLAN_NATIVE_DIALOGS.md
docs/history/ITERATION_DONGLAN_OUTSIDE_LASSO.md
docs/history/ITERATION_DONGLAN_PENCIL_GRAIN.md
docs/history/ITERATION_DONGLAN_SCAN_CACHE.md
docs/history/ITERATION_DONGLAN_SDK351_VALIDATION.md
docs/history/ITERATION_DONGLAN_SHARED_TILT_GEOMETRY.md
docs/history/ITERATION_DONGLAN_THEME_SHAPES.md
docs/history/ITERATION_DONGLAN_TILT_SHADING.md
docs/history/ITERATION_DONGLAN_TOOL_INPUT.md
docs/history/ITERATION_DONGLAN_TRACKPAD.md
docs/history/ITERATION_DONGLAN_UI.md
docs/history/ITERATION_DONGLAN_WEB_STARTUP_RECOVERY.md
docs/history/ITERATION_DONGLAN_WEB_UPDATES.md
'@ -split '\r?\n'

$ancestor = Get-Item -LiteralPath $ProjectRoot -Force
while ($null -ne $ancestor) {
    if ($ancestor.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        throw "拒绝清理重解析点路径：$($ancestor.FullName)"
    }
    $ancestor = $ancestor.Parent
}
foreach ($guide in $RequiredGuides) {
    if (-not (Test-Path -LiteralPath (Join-Path $DocsRoot $guide) -PathType Leaf)) {
        throw "当前参考文档缺失，停止清理：$guide"
    }
}

$Plan = foreach ($relative in $ObsoletePaths) {
    $fullPath = [IO.Path]::GetFullPath((Join-Path $ProjectRoot $relative))
    if ($relative -ne 'CHANGELOG.md' -and -not $fullPath.StartsWith($DocsRoot + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "路径超出文档清理范围：$fullPath"
    }
    $parent = [IO.DirectoryInfo]::new([IO.Path]::GetDirectoryName($fullPath))
    while ($null -ne $parent -and $parent.FullName.Length -gt $ProjectRoot.Length) {
        if ($parent.Exists -and ($parent.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "拒绝清理重解析点路径：$($parent.FullName)"
        }
        $parent = $parent.Parent
    }
    if (-not (Test-Path -LiteralPath $fullPath)) {
        [pscustomobject]@{ Path = $fullPath; Bytes = 0L; Status = 'Absent' }
        continue
    }
    $item = Get-Item -LiteralPath $fullPath -Force
    if ($item.PSIsContainer -or $item.Extension -ine '.md' -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "清理目标必须为普通 Markdown 文件：$fullPath"
    }
    [pscustomobject]@{ Path = $fullPath; Bytes = $item.Length; Status = 'Planned' }
}

$Plan | Format-Table Path, Status -AutoSize
$Pending = @($Plan | Where-Object Status -eq 'Planned')
if (-not $Execute) {
    Write-Host "仅预览，未删除文件。待移除 $($Pending.Count) 份旧文档；确认后使用 -Execute。"
    return
}
foreach ($entry in $Pending) {
    Remove-Item -LiteralPath $entry.Path -Force
    if (Test-Path -LiteralPath $entry.Path) {
        throw "文件未删除：$($entry.Path)"
    }
}
# Remove these directories only when empty; newly added files are never included.
foreach ($relative in 'docs/history', 'docs/experiments') {
    $directory = Join-Path $ProjectRoot $relative
    if (Test-Path -LiteralPath $directory -PathType Container) {
        $item = Get-Item -LiteralPath $directory -Force
        if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "拒绝移除重解析点目录：$directory"
        }
        if (@(Get-ChildItem -LiteralPath $directory -Force).Count -eq 0) {
            Remove-Item -LiteralPath $directory
        }
    }
}
Write-Host "已移除 $($Pending.Count) 份旧文档；当前参考文档、原始资料、草图和原始证据均保留。"
