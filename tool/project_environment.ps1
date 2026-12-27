$ErrorActionPreference = 'Stop'

function Invoke-ProjectEnvironment {
    param(
        [Parameter(Mandatory)] [string]$ProjectRoot,
        [Parameter(Mandatory)] [scriptblock]$Action
    )
    # The action inherits this scope. Keep helper locals distinct from caller variables.
    $projectEnvironmentRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path
    $projectEnvironmentTemporary = Join-Path $projectEnvironmentRoot 'build/tool-temp'
    New-Item -ItemType Directory -Force -Path $projectEnvironmentTemporary | Out-Null
    $projectEnvironmentPrevious = @{}
    foreach ($projectEnvironmentName in @('TEMP', 'TMP', 'TMPDIR')) {
        $projectEnvironmentPrevious[$projectEnvironmentName] = [Environment]::GetEnvironmentVariable($projectEnvironmentName, 'Process')
    }
    $projectEnvironmentProcess = $null
    $projectEnvironmentPriority = $null
    try {
        if ($IsWindows) {
            $projectEnvironmentProcess = [Diagnostics.Process]::GetCurrentProcess()
            $projectEnvironmentPriority = $projectEnvironmentProcess.PriorityClass
            if ($projectEnvironmentPriority -notin @(
                [Diagnostics.ProcessPriorityClass]::Idle,
                [Diagnostics.ProcessPriorityClass]::BelowNormal
            )) {
                $projectEnvironmentProcess.PriorityClass = [Diagnostics.ProcessPriorityClass]::BelowNormal
            }
        }
        foreach ($projectEnvironmentName in $projectEnvironmentPrevious.Keys) {
            [Environment]::SetEnvironmentVariable($projectEnvironmentName, $projectEnvironmentTemporary, 'Process')
        }
        & $Action
    } finally {
        try {
            foreach ($projectEnvironmentName in $projectEnvironmentPrevious.Keys) {
                [Environment]::SetEnvironmentVariable($projectEnvironmentName, $projectEnvironmentPrevious[$projectEnvironmentName], 'Process')
            }
        } finally {
            if ($null -ne $projectEnvironmentProcess) {
                try {
                    if ($null -ne $projectEnvironmentPriority) {
                        $projectEnvironmentProcess.PriorityClass = $projectEnvironmentPriority
                    }
                } finally {
                    $projectEnvironmentProcess.Dispose()
                }
            }
        }
    }
}
