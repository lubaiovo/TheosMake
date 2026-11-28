[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$BaseRuntimeDirectory,
 [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
 [string]$NativeToolsDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) '.work/w64devkit/w64devkit/bin')
)
$ErrorActionPreference='Stop'
$project=Split-Path $PSScriptRoot -Parent
$base=(Resolve-Path -LiteralPath $BaseRuntimeDirectory).Path.TrimEnd('\')
$destination=[IO.Path]::GetFullPath($RuntimeDirectory).TrimEnd('\')
if(Test-Path -LiteralPath $destination){throw 'Choose a new CPU runtime directory; overlay refused'}
if($destination -match '\s' -or $destination -eq [IO.Path]::GetPathRoot($destination).TrimEnd('\') -or $destination.StartsWith($base+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Choose a separate non-root runtime path without whitespace'}
$helper=Join-Path $project 'build/theosmake.exe'
if(-not (Test-Path -LiteralPath $helper)){throw 'Build the candidate helpers first'}
$settingsHelper=Join-Path $project 'build/theosmake-settings.exe'
if(-not (Test-Path -LiteralPath $settingsHelper)){throw 'Build the native settings program first'}
& (Join-Path $base 'shims/theosmake.exe') verify-runtime
if($LASTEXITCODE){throw 'Base runtime checksum verification failed'}
New-Item -ItemType Directory -Path $destination | Out-Null
$copyArguments=@($base,$destination,'/E','/R:0','/W:0','/NFL','/NDL','/NJH','/NJS','/NP',
 '/XD',(Join-Path $base 'home'),(Join-Path $base 'tmp'),(Join-Path $base 'theos/.theos'),
 '/XF','runtime-manifest.json','.theosmake-install.json')
& robocopy.exe @copyArguments | Out-Null
if($LASTEXITCODE -ge 8){throw 'CPU runtime copy failed; partial owned directory retained'}
foreach($name in @('home','tmp')){New-Item -ItemType Directory -Path (Join-Path $destination $name) -Force | Out-Null}
Copy-Item -LiteralPath (Join-Path $project 'Uninstall.ps1') -Destination (Join-Path $destination 'Uninstall.ps1') -Force
foreach($name in @('theosmake','make','nic','rsync','dpkg-deb','fakeroot','ld','clang','clang++','install.exec','install.copyFile')){Copy-Item -LiteralPath $helper -Destination (Join-Path $destination ('bin/'+$name+'.exe')) -Force}
foreach($name in @('theosmake','make','nic')){Copy-Item -LiteralPath $helper -Destination (Join-Path $destination ('shims/'+$name+'.exe')) -Force}
foreach($activation in @('Activate.cmd','Activate.ps1')){Copy-Item -LiteralPath (Join-Path $project ('assets/'+$activation)) -Destination (Join-Path $destination $activation) -Force}
foreach($directory in @('bin','shims')){Copy-Item -LiteralPath $settingsHelper -Destination (Join-Path $destination ($directory+'/theosmake-settings.exe')) -Force}
$markerPath=Join-Path $destination '.theosmake-runtime.json'
$marker=Get-Content -LiteralPath $markerPath -Raw | ConvertFrom-Json
$marker.version='0.1.4-dev'
$marker | Add-Member -NotePropertyName cpuCompilerProfile -NotePropertyValue 'pending-production-compiler' -Force
$marker | Add-Member -NotePropertyName maintenanceProfile -NotePropertyValue 'native-nic-substrate-zip' -Force
$marker | Add-Member -NotePropertyName nicScheduling -NotePropertyValue 'single-allowed-processor-before-resume-v1' -Force
[IO.File]::WriteAllText($markerPath,($marker|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
$ownership=[ordered]@{schema=1;kind='cpu-stable-candidate';runtime=$destination;sourceRuntime=$base;sourceManifestSHA256=(Get-FileHash -LiteralPath (Join-Path $base 'runtime-manifest.json')).Hash;helperSHA256=(Get-FileHash -LiteralPath $helper).Hash;createdUtc=[DateTime]::UtcNow.ToString('o');compilerStatus='original-compiler-for-compatibility-until-production-install'}
[IO.File]::WriteAllText((Join-Path $destination '.theosmake-cpu-candidate.json'),($ownership|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
& (Join-Path $PSScriptRoot 'Patch-CpuRuntime.ps1') -RuntimeDirectory $destination
& (Join-Path $PSScriptRoot 'Patch-ParallelSettings.ps1') -RuntimeDirectory $destination
& (Join-Path $PSScriptRoot 'Patch-NicWindows.ps1') -RuntimeDirectory $destination
& (Join-Path $PSScriptRoot 'Repair-SubstrateSdk.ps1') -RuntimeDirectory $destination
& (Join-Path $PSScriptRoot 'Install-NativeZip.ps1') -RuntimeDirectory $destination -NativeToolsDirectory $NativeToolsDirectory
& (Join-Path $PSScriptRoot 'Patch-SshRuntime.ps1') -RuntimeDirectory $destination
& (Join-Path $PSScriptRoot 'New-RuntimeManifest.ps1') -RuntimeDirectory $destination
& (Join-Path $destination 'shims/theosmake.exe') verify-runtime
if($LASTEXITCODE){throw 'Copied CPU candidate failed manifest verification'}
Write-Output ('CPU candidate prepared (production compiler pending): '+$destination)
