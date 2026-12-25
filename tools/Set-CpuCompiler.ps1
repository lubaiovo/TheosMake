[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
 [Parameter(Mandatory=$true)][string]$Compiler,
 [Parameter(Mandatory=$true)][ValidatePattern('^[A-Fa-f0-9]{64}$')][string]$ExpectedSHA256
)
$ErrorActionPreference='Stop'
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
$ownership=Get-Content -Raw -LiteralPath (Join-Path $runtime '.theosmake-cpu-candidate.json') | ConvertFrom-Json
$markerPath=Join-Path $runtime '.theosmake-runtime.json'
$marker=Get-Content -Raw -LiteralPath $markerPath | ConvertFrom-Json
if($ownership.kind -cne 'cpu-stable-candidate' -or $ownership.runtime -ine $runtime -or $marker.version -cne '0.1.4-dev'){throw 'Only the independently created CPU candidate may receive this compiler'}
$compiler=(Resolve-Path -LiteralPath $Compiler).Path
if((Get-FileHash -LiteralPath $compiler).Hash -ine $ExpectedSHA256){throw 'Production compiler identity differs'}
$resource=Join-Path $runtime 'toolchain/windows/iphone/lib/clang/19/include/stddef.h'
if(-not(Test-Path -LiteralPath $resource)){throw 'Expected original Clang19 resource layout is absent'}
# The bin/clang++.exe helper starts this one file with --driver-mode=g++.
$destination=Join-Path $runtime 'toolchain/windows/iphone/bin/clang.exe'
Copy-Item -LiteralPath $compiler -Destination $destination -Force
if((Get-FileHash -LiteralPath $destination).Hash -ine $ExpectedSHA256){throw 'Installed candidate compiler copy differs'}
$duplicate=Join-Path $runtime 'toolchain/windows/iphone/bin/clang++.exe'
if(Test-Path -LiteralPath $duplicate -PathType Leaf){Remove-Item -LiteralPath $duplicate}
$marker.cpuCompilerProfile='cpu-local-flat-eqcache-v1-arm64e-vptr'
$marker | Add-Member -NotePropertyName arm64eConstantVptrPatch -NotePropertyValue '95B9F88D7580E5A0B08A47A5ACFA4D30AE1D50936E72779B80AEFEAB6B1563FC' -Force
$marker | Add-Member -NotePropertyName cpuCompilerSHA256 -NotePropertyValue $ExpectedSHA256.ToUpperInvariant() -Force
[IO.File]::WriteAllText($markerPath,($marker|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
& (Join-Path $PSScriptRoot 'New-RuntimeManifest.ps1') -RuntimeDirectory $runtime
& (Join-Path $runtime 'shims/theosmake.exe') verify-runtime
if($LASTEXITCODE){throw 'Production CPU runtime manifest check failed'}
Write-Output ('Production CPU compiler installed only in candidate: '+$runtime)
