[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Clang,
    [string]$Bash,
    [ValidateRange(1, 256)][int]$Jobs = [Environment]::ProcessorCount,
    [ValidateRange(2, 512)][int]$Units = 24,
    [ValidateRange(1, 10)][int]$Repeats = 3,
    [string]$OutputDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) '.work\native-benchmark')
)
$ErrorActionPreference = 'Stop'
$compiler = (Resolve-Path -LiteralPath $Clang).Path
$bashPath = if ($Bash) { (Resolve-Path -LiteralPath $Bash).Path } else { '-' }
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { throw '.NET Framework 4.x C# compiler is required for this development benchmark.' }
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$outputRoot = (Resolve-Path -LiteralPath $OutputDirectory).Path
$probe = Join-Path $outputRoot 'NativeBuildProbe.exe'
& $csc /nologo /optimize+ /platform:x64 /target:exe /r:System.Core.dll /r:System.Web.Extensions.dll "/out:$probe" (Join-Path $PSScriptRoot 'NativeBuildProbe.cs')
if ($LASTEXITCODE -ne 0) { throw 'Failed to build the development benchmark.' }
& $probe $compiler $outputRoot $Jobs $Units $Repeats $bashPath
if ($LASTEXITCODE -ne 0) { throw 'Benchmark failed; see compiler diagnostics above.' }
$resultPath = Join-Path $outputRoot 'results.json'
$result = Get-Content -LiteralPath $resultPath -Raw | ConvertFrom-Json
$windows = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
$hostDetails = [ordered]@{
    processorName = (Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' -Name ProcessorNameString).ProcessorNameString
    logicalProcessors = [Environment]::ProcessorCount
    windowsBuild = $windows.CurrentBuildNumber
    displayVersion = $windows.DisplayVersion
    compilerSHA256 = (Get-FileHash -LiteralPath $compiler -Algorithm SHA256).Hash
}
$result | Add-Member -NotePropertyName hostDetails -NotePropertyValue $hostDetails -Force
[System.IO.File]::WriteAllText($resultPath, ($result | ConvertTo-Json -Depth 12), [System.Text.UTF8Encoding]::new($false))
Write-Host "Results: $(Join-Path $outputRoot 'results.json')"
