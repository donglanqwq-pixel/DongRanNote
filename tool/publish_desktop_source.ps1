# Publish first. An unsuccessful build must leave the previous delivery in place.
$ErrorActionPreference = 'Stop'
$desktop = (Get-Item -LiteralPath ([Environment]::GetFolderPath('Desktop'))).FullName
$previous = @(Get-ChildItem -LiteralPath $desktop -File -Filter 'DongRanNote-*-source.zip')
$name = 'DongRanNote-{0}-source.zip' -f (Get-Date -Format 'yyyyMMdd-HHmmssfff')
$new = Join-Path $desktop $name
& python (Join-Path $PSScriptRoot 'package_source_zip.py') $new
if ($LASTEXITCODE -ne 0) { throw '源码包未发布；保留原交付。' }
foreach ($file in $previous) {
    Remove-Item -LiteralPath $file.FullName
}
