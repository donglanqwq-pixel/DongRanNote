param(
    [Parameter(Mandatory)]
    [string]$OutputDirectory,
    [string]$PythonBin = 'python',
    [switch]$Execute
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# Start a missing preview, or switch only a verified DongRanNote listener.
$port = 8100
$origin = "http://127.0.0.1:${port}/"
$provenanceUrl = $origin + 'build-provenance.json'
$project = Split-Path -Parent $PSScriptRoot
$buildPrefix = (Join-Path $project 'build').TrimEnd([char[]]'\/') +
    [IO.Path]::DirectorySeparatorChar

function Get-BuildDirectory([string]$Path) {
    $joined = if ([IO.Path]::IsPathRooted($Path)) { $Path } else { Join-Path $project $Path }
    $directory = Get-Item -LiteralPath $joined
    if (-not $directory.PSIsContainer -or
        -not $directory.FullName.StartsWith($buildPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        throw "预览目录必须位于项目 build 目录中：$joined"
    }
    foreach ($name in @('index.html', 'main.dart.js', 'build-provenance.json', 'offline-manifest.json')) {
        if (-not (Test-Path -LiteralPath (Join-Path $directory.FullName $name) -PathType Leaf)) {
            throw "缺少预览文件：$name（$joined）"
        }
    }
    return $directory.FullName
}

function Get-Source([string]$Directory) {
    $manifest = Get-Content -LiteralPath (Join-Path $Directory 'build-provenance.json') -Raw |
        ConvertFrom-Json
    if ($manifest.source_sha256 -notmatch '^[a-f0-9]{64}$') {
        throw "构建来源无效：$Directory"
    }
    return $manifest.source_sha256
}

function Get-Listener {
    Get-NetTCPConnection -State Listen | Where-Object LocalPort -eq $port
}

function Start-Preview([string]$Directory, [string]$Kind) {
    $startArgs = @{
        FilePath = $python
        ArgumentList = @('-m', 'http.server', "$port", '--bind', $address, '--directory', ('"' + $Directory + '"'))
        WindowStyle = 'Hidden'
        PassThru = $true
        RedirectStandardOutput = Join-Path $logDirectory "$Kind.stdout.log"
        RedirectStandardError = Join-Path $logDirectory "$Kind.stderr.log"
    }
    Start-Process @startArgs
}

function Assert-Preview($Process, [string]$ExpectedSource) {
    for ($attempt = 0; $attempt -lt 20; $attempt++) {
        if ($Process.HasExited) { throw "预览进程 $($Process.Id) 已退出。" }
        try {
            $observed = Invoke-RestMethod -Uri $provenanceUrl -TimeoutSec 2
        } catch {
            Start-Sleep -Milliseconds 250
            continue
        }
        $bound = @(Get-Listener)
        if ($observed.source_sha256 -eq $ExpectedSource -and
            $bound.Count -eq 1 -and $bound[0].OwningProcess -eq $Process.Id -and
            $bound[0].LocalAddress -eq $address) {
            return
        }
        throw '8100 已响应，但来源或监听进程不匹配。'
    }
    throw '8100 未在等待时间内提供正确的预览。'
}

$candidate = Get-BuildDirectory $OutputDirectory
$candidateSource = Get-Source $candidate
$listeners = @(Get-Listener)
if ($listeners.Count -eq 0) {
    # The previous terminal may have been closed with Ctrl+C. A fresh preview
    # has no old process or binding to preserve; use the requested LAN binding.
    $address = '0.0.0.0'
    $python = (Get-Command $PythonBin -CommandType Application -ErrorAction Stop |
        Select-Object -First 1).Source
    [pscustomobject]@{
        Origin = $origin
        BindAddress = $address
        CurrentPid = $null
        CurrentDirectory = $null
        CandidateDirectory = $candidate
        CandidateSource = $candidateSource
        Mode = 'start'
        Execute = $Execute.IsPresent
    }
    if (-not $Execute) { return }

    $logDirectory = Join-Path $project ("artifacts/reports/verification/web-preview-" + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
    New-Item -ItemType Directory -Path $logDirectory | Out-Null
    # Recheck immediately before launching. Never take over a new listener.
    if (@(Get-Listener).Count -ne 0) {
        throw '8100 已被其他进程占用；停止，不修改该进程。'
    }
    $new = $null
    try {
        $new = Start-Preview $candidate 'new'
        Assert-Preview $new $candidateSource
        Write-Output "预览已启动：PID=$($new.Id)。地址：$origin；绑定：$address。"
    } catch {
        $failure = $_.Exception.Message
        if ($null -ne $new -and -not $new.HasExited) {
            Stop-Process -InputObject $new
            if (-not $new.WaitForExit(5000)) {
                throw "新预览未退出；日志：$logDirectory。$failure"
            }
        }
        throw "预览启动未完成：$failure；日志：$logDirectory。未修改其他服务。"
    }
    return
}
if ($listeners.Count -ne 1 -or $listeners[0].LocalAddress -notin @('127.0.0.1', '0.0.0.0')) {
    throw '8100 未由单一的本机或局域网 IPv4 监听器提供服务；停止，不修改进程。'
}
$address = $listeners[0].LocalAddress
$oldPid = $listeners[0].OwningProcess
$owner = Get-CimInstance Win32_Process -Filter "ProcessId=$oldPid"
$knownCommand = '^(?:"(?<exe>[^"]+)"|(?<exe>\S+))\s+-m\s+http\.server\s+8100\s+--bind\s+(?<bind>127\.0\.0\.1|0\.0\.0\.0)\s+--directory\s+(?:"(?<root>[^"]+)"|(?<root>\S+))$'
if ($null -eq $owner -or [string]::IsNullOrWhiteSpace($owner.CommandLine)) {
    throw '8100 进程信息已变化或无法读取；停止，不修改进程。'
}
$match = [regex]::Match($owner.CommandLine, $knownCommand)
if (-not $match.Success -or $owner.Name -ine 'python.exe' -or
    $owner.ExecutablePath -ine $match.Groups['exe'].Value -or
    $match.Groups['bind'].Value -ne $address) {
    throw '8100 监听器与现有 DongRanNote Python 预览不匹配；停止，不修改进程。'
}
$python = $owner.ExecutablePath
$oldDirectory = Get-BuildDirectory ($match.Groups['root'].Value)
$oldSource = Get-Source $oldDirectory
if ((Invoke-RestMethod -Uri $provenanceUrl -TimeoutSec 4).source_sha256 -ne $oldSource) {
    throw '原入口的 HTTP 来源与进程目录不匹配；停止，不修改进程。'
}
$old = Get-Process -Id $oldPid
$null = $old.Handle
# CIM truncates creation time to microseconds; Process retains 100 ns ticks.
$creationDrift = [Math]::Abs(($old.StartTime.ToUniversalTime() - $owner.CreationDate.ToUniversalTime()).Ticks)
if ($old.HasExited -or $creationDrift -gt 9) {
    throw '预览进程已变化；停止，不修改进程。'
}

[pscustomobject]@{
    Origin = $origin
    BindAddress = $address
    CurrentPid = $oldPid
    CurrentDirectory = $oldDirectory
    CandidateDirectory = $candidate
    CandidateSource = $candidateSource
    Mode = 'switch'
    Execute = $Execute.IsPresent
}

if (-not $Execute -or $candidate -ieq $oldDirectory) { return }

$logDirectory = Join-Path $project ("artifacts/reports/verification/web-preview-" + (Get-Date -Format 'yyyyMMdd-HHmmss-fff'))
New-Item -ItemType Directory -Path $logDirectory | Out-Null

$current = @(Get-Listener)
if ($old.HasExited -or $current.Count -ne 1 -or
    $current[0].OwningProcess -ne $oldPid -or $current[0].LocalAddress -ne $address) {
    throw '预览进程已变化；停止，不修改进程。'
}
$new = $null
try {
    Stop-Process -InputObject $old
    if (-not $old.WaitForExit(5000)) { throw '旧预览进程未退出。' }
    $new = Start-Preview $candidate 'new'
    Assert-Preview $new $candidateSource
    Write-Output "预览已更新：PID=$($new.Id)。笔记库仍使用原浏览器地址。"
} catch {
    $failure = $_.Exception.Message
    if ($null -ne $new -and -not $new.HasExited) {
        Stop-Process -InputObject $new
        if (-not $new.WaitForExit(5000)) {
            throw "新服务未退出，不能自动恢复。$failure；日志：$logDirectory"
        }
    }
    if ($old.HasExited -and @(Get-Listener).Count -eq 0) {
        try {
            $fallback = Start-Preview $oldDirectory 'recovery'
            Assert-Preview $fallback $oldSource
        } catch {
            throw "新旧预览均未通过启动检查。新版本：$failure；旧版本：$($_.Exception.Message)；日志：$logDirectory"
        }
        throw "新预览启动失败，已恢复旧版本。$failure；日志：$logDirectory"
    }
    throw "切换未完成：$failure；日志：$logDirectory。未停止其他监听器。"
}
