$ErrorActionPreference = 'Stop'
if ($args.Count -eq 0) { throw 'Specify a project tool to run.' }
# Leave all native flags, including -c/-p/-v, out of PowerShell's parameter binder.
$Command = [string]$args[0]
$Arguments = @($args | Select-Object -Skip 1)
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $PSScriptRoot 'project_environment.ps1')
$resolvedCommand = (Get-Command $Command -CommandType Application, ExternalScript -ErrorAction Stop |
    Select-Object -First 1).Source
$script:projectToolExitCode = 0
Push-Location $root
try {
    Invoke-ProjectEnvironment -ProjectRoot $root -Action {
        & $resolvedCommand @Arguments
        $script:projectToolExitCode = $LASTEXITCODE
    }
} finally {
    Pop-Location
}
exit $script:projectToolExitCode
