$ErrorActionPreference = 'Stop'

function Invoke-ProjectEnvironment {
    param(
        [Parameter(Mandatory)] [string]$ProjectRoot,
        [Parameter(Mandatory)] [scriptblock]$Action
    )
    $root = (Resolve-Path -LiteralPath $ProjectRoot).Path
    $temporary = Join-Path $root 'build/tool-temp'
    New-Item -ItemType Directory -Force -Path $temporary | Out-Null
    $previous = @{}
    foreach ($name in @('TEMP', 'TMP', 'TMPDIR')) {
        $previous[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    try {
        foreach ($name in $previous.Keys) {
            [Environment]::SetEnvironmentVariable($name, $temporary, 'Process')
        }
        & $Action
    } finally {
        foreach ($name in $previous.Keys) {
            [Environment]::SetEnvironmentVariable($name, $previous[$name], 'Process')
        }
    }
}
