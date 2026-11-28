[CmdletBinding()]
param(
    [string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'),
    [string]$OutputDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'dist'),
    [switch]$IncludeSdk
)
$ErrorActionPreference='Stop'
$project=Split-Path $PSScriptRoot -Parent
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if ($output -eq [IO.Path]::GetPathRoot($output).TrimEnd('\') -or $output -eq $runtime -or $output.StartsWith($runtime+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'Choose a separate, non-root output directory.' }
& (Join-Path $runtime 'shims\theosmake.exe') doctor
if ($LASTEXITCODE -ne 0) { throw 'Source runtime failed doctor.' }
& (Join-Path $runtime 'shims\theosmake.exe') verify-runtime
if ($LASTEXITCODE -ne 0) { throw 'Source runtime failed manifest verification.' }
$runtimeInfo=Get-Content -LiteralPath (Join-Path $runtime '.theosmake-runtime.json') -Raw | ConvertFrom-Json
if($runtimeInfo.version -eq '0.1.4-dev' -and $runtimeInfo.cpuCompilerProfile -ne 'cpu-local-flat-eqcache-v1-arm64e-vptr') { throw '0.1.4 requires the CPU compiler with the constant arm64e vptr signing fix.' }
if($runtimeInfo.version -eq '0.1.4-dev' -and $runtimeInfo.arm64eLinkerProfile -ne 'llvm-main-964c17a1-ios14-abi0') { throw '0.1.4 requires the pinned arm64e linker and libroot ABI rules.' }
$name='TheosMake-'+$runtimeInfo.version+'-win-x64-local'
if ($IncludeSdk) { $name+='-with-sdk' }
$package=Join-Path $output $name
$zipPath=$package+'.zip'
if ((Test-Path -LiteralPath $package) -or (Test-Path -LiteralPath $zipPath)) { throw 'Release output already exists. Choose a new output directory.' }
New-Item -ItemType Directory -Path $package -Force | Out-Null
$packageRuntime=Join-Path $package 'runtime'
New-Item -ItemType Directory -Path $packageRuntime | Out-Null
$copyArgs=@($runtime,$packageRuntime,'/E','/NFL','/NDL','/NJH','/NJS','/NP','/XD',(Join-Path $runtime 'home'),(Join-Path $runtime 'tmp'),(Join-Path $runtime 'theos\.theos'))
if (-not $IncludeSdk) { $copyArgs+=(Join-Path $runtime 'theos\sdks') }
$copyArgs+=@('/XF','runtime-manifest.json','.theosmake-install.json','.theosmake-cpu-candidate.json')
& robocopy.exe @copyArgs | Out-Null
if ($LASTEXITCODE -ge 8) { throw 'Release runtime copy failed.' }
foreach($dir in @('home','tmp','theos\sdks')) { New-Item -ItemType Directory -Path (Join-Path $packageRuntime $dir) -Force | Out-Null }
Copy-Item -LiteralPath (Join-Path $project 'Uninstall.ps1') -Destination (Join-Path $packageRuntime 'Uninstall.ps1') -Force
foreach($activation in @('Activate.cmd','Activate.ps1')) { Copy-Item -LiteralPath (Join-Path $project ('assets/'+$activation)) -Destination (Join-Path $packageRuntime $activation) -Force }
$utf8=[Text.UTF8Encoding]::new($false)
$marker=Get-Content -LiteralPath (Join-Path $packageRuntime '.theosmake-runtime.json') -Raw | ConvertFrom-Json
if (-not $IncludeSdk) { $marker.sdk=$null }
$marker | Add-Member -NotePropertyName sdkRequired -NotePropertyValue (-not $IncludeSdk) -Force
[IO.File]::WriteAllText((Join-Path $packageRuntime '.theosmake-runtime.json'),($marker|ConvertTo-Json),$utf8)
foreach($file in @('Install.ps1','Uninstall.ps1','README.md','go.mod','go.sum','dependencies.lock.json')) {
    Copy-Item -LiteralPath (Join-Path $project $file) -Destination $package
}
foreach($dir in @('assets','cmd','native','docs','examples','third_party','tools')) {
    & robocopy.exe (Join-Path $project $dir) (Join-Path $package $dir) /E /XD .theos packages /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "Release source copy failed: $dir" }
}
& (Join-Path $PSScriptRoot 'New-RuntimeManifest.ps1') -RuntimeDirectory $packageRuntime
& (Join-Path $packageRuntime 'shims\theosmake.exe') verify-runtime
if ($LASTEXITCODE -ne 0) { throw 'Release runtime failed checksum verification.' }
$metadata=[ordered]@{version=$runtimeInfo.version;kind='local-experimental';sdkIncluded=[bool]$IncludeSdk;createdUtc=[DateTime]::UtcNow.ToString('o');sourceRuntime=$runtime;publicRedistributionReviewed=$false}
[IO.File]::WriteAllText((Join-Path $package 'release-info.json'),($metadata|ConvertTo-Json),$utf8)
Add-Type -AssemblyName System.IO.Compression.FileSystem
[IO.Compression.ZipFile]::CreateFromDirectory($package,$zipPath,[IO.Compression.CompressionLevel]::Fastest,$true)
$hash=(Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
[IO.File]::WriteAllText(($zipPath+'.sha256'),($hash+'  '+[IO.Path]::GetFileName($zipPath)+"`n"),$utf8)
Write-Host "Local release: $zipPath"
Write-Host "SHA-256: $hash"
