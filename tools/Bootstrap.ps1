[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$SdkPath,
    [string]$RuntimeDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'),
    [switch]$Offline
)
$ErrorActionPreference='Stop'
& (Join-Path $PSScriptRoot 'Test-Prerequisites.ps1')
$projectRoot=Split-Path $PSScriptRoot -Parent
$lock=Get-Content -LiteralPath (Join-Path $projectRoot 'dependencies.lock.json') -Raw | ConvertFrom-Json
$cache=Join-Path $projectRoot '.cache'
$work=Join-Path $projectRoot '.work'
New-Item -ItemType Directory -Path $cache,$work -Force | Out-Null
if ([Environment]::Is64BitProcess -ne $true) { throw 'Run 64-bit Windows PowerShell or PowerShell on x64 Windows.' }
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'Git is needed to fetch pinned source at build time. The installed runtime does not need Git Bash.' }
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
foreach ($item in $lock.downloads) {
    $path=Join-Path $cache $item.file
    $valid=(Test-Path -LiteralPath $path) -and ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -eq $item.sha256)
    if (-not $valid) {
        if ($Offline) { throw "Missing or invalid cached archive: $($item.file)" }
        $partial=$path+'.partial'
        Write-Host "Downloading pinned $($item.name)..."
        & "$env:SystemRoot\System32\curl.exe" --fail --location --retry 3 --retry-all-errors --output $partial $item.url
        if ($LASTEXITCODE -ne 0) { throw "Download failed: $($item.url)" }
        if ((Get-FileHash -LiteralPath $partial -Algorithm SHA256).Hash -ne $item.sha256) { throw "SHA-256 mismatch: $partial" }
        Move-Item -LiteralPath $partial -Destination $path -Force
    }
    Write-Host "Verified $($item.file)"
}
$go=Join-Path $work 'tooling\go\bin\go.exe'
if (-not (Test-Path -LiteralPath $go)) {
    New-Item -ItemType Directory -Path (Join-Path $work 'tooling') -Force | Out-Null
    Expand-Archive -LiteralPath (Join-Path $cache 'go1.27.4.windows-amd64.zip') -DestinationPath (Join-Path $work 'tooling')
}
$native=Join-Path $work 'w64devkit\w64devkit\bin'
if (-not (Test-Path -LiteralPath (Join-Path $native 'busybox.exe'))) {
    $output=Join-Path $work 'w64devkit'
    New-Item -ItemType Directory -Path $output -Force | Out-Null
    $extractor=Join-Path $cache 'w64devkit-x64-2.11.0.7z.exe'
    $process=Start-Process -FilePath $extractor -ArgumentList @('-y',('-o"'+$output+'"')) -WindowStyle Hidden -PassThru -Wait
    if ($process.ExitCode -ne 0) { throw 'Native tools extraction failed.' }
}
$source=Join-Path $work 'source\theos'
if (-not (Test-Path -LiteralPath (Join-Path $source '.git'))) {
    if ($Offline) { throw 'Pinned Theos checkout is not available in offline mode.' }
    & git -c core.autocrlf=false clone --no-checkout $lock.theos.url $source
    if ($LASTEXITCODE -ne 0) { throw 'Theos clone failed.' }
}
$actual=& git -C $source rev-parse HEAD 2>$null
if ($actual -ne $lock.theos.commit) {
    if ($Offline) { throw 'Theos checkout does not match the lock.' }
    & git -C $source fetch origin $lock.theos.commit
    if ($LASTEXITCODE -ne 0) { throw 'Fetching pinned Theos failed.' }
    & git -c core.autocrlf=false -C $source checkout --detach $lock.theos.commit
    if ($LASTEXITCODE -ne 0) { throw 'Theos checkout failed.' }
}
if (-not (Test-Path -LiteralPath (Join-Path $source 'makefiles\common.mk'))) {
    & git -c core.autocrlf=false -C $source checkout --detach $lock.theos.commit
    if ($LASTEXITCODE -ne 0) { throw 'Checking out pinned source files failed.' }
}
if (-not $Offline) {
    & git -c core.autocrlf=false -C $source submodule update --init --recursive
    if ($LASTEXITCODE -ne 0) { throw 'Pinned Theos submodule checkout failed.' }
}
$submodules=& git -C $source submodule status --recursive
if ($LASTEXITCODE -ne 0 -or @($submodules | Where-Object { $_ -match '^[-+U]' }).Count -ne 0) { throw 'Theos submodules are missing or do not match the pinned revision.' }
Push-Location $projectRoot
try {
    $oldProxy=$env:GOPROXY
    if ($Offline) { $env:GOPROXY='off' }
    & $go mod download -modcacherw
    $downloadExit=$LASTEXITCODE
} finally { $env:GOPROXY=$oldProxy; Pop-Location }
if ($downloadExit -ne 0) { throw 'Go dependencies are unavailable; use a populated module cache for offline setup.' }
& (Join-Path $PSScriptRoot 'Prepare-DevelopmentRuntime.ps1') -SdkPath $SdkPath -RuntimeDirectory $RuntimeDirectory -TheosSource $source -NativeToolsDirectory $native
if (-not $?) { throw 'Runtime preparation failed.' }
& (Join-Path $RuntimeDirectory 'shims\theosmake.exe') doctor
if ($LASTEXITCODE -ne 0) { throw 'Prepared runtime did not pass doctor.' }
& (Join-Path $PSScriptRoot 'New-RuntimeManifest.ps1') -RuntimeDirectory $RuntimeDirectory
