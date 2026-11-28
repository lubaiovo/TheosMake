[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
 [Parameter(Mandatory=$true)][string]$Linker,
 [Parameter(Mandatory=$true)][ValidatePattern('^[A-Fa-f0-9]{64}$')][string]$ExpectedSHA256
)
$ErrorActionPreference='Stop'
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
$markerPath=Join-Path $runtime '.theosmake-runtime.json'
$marker=Get-Content -Raw -LiteralPath $markerPath | ConvertFrom-Json
$ownership=Get-Content -Raw -LiteralPath (Join-Path $runtime '.theosmake-cpu-candidate.json') | ConvertFrom-Json
if($ownership.kind -cne 'cpu-stable-candidate' -or $ownership.runtime -ine $runtime -or $marker.version -cne '0.1.4-dev' -or (Test-Path -LiteralPath (Join-Path $runtime '.theosmake-install.json'))){throw 'Only the independent, non-installed 0.1.4 candidate may receive this linker.'}
$linker=(Resolve-Path -LiteralPath $Linker).Path
if((Get-FileHash -LiteralPath $linker).Hash -ine $ExpectedSHA256){throw 'Linker checksum differs.'}
$rules=Join-Path $runtime 'theos/makefiles/instance/rules.mk'
$before=[IO.File]::ReadAllText($rules)
$old=@'
ifneq ($(THEOS_PLATFORM_NAME),macosx)
# On non macOS, always use old ABI as only macOS can compile with new ABI
IS_NEW_ABI = 0
endif
'@
$new=@'
# TheosMake's native Clang19 + arm64e LLD use the modern iOS14+ ABI.
# Keep the compiler >=12 gate above, and preserve upstream behavior elsewhere.
ifeq ($(filter macosx windows,$(THEOS_PLATFORM_NAME)),)
IS_NEW_ABI = 0
endif
'@
$old=$old.Replace("`r`n","`n")
$new=$new.Replace("`r`n","`n")
if($before.Contains($old)){
 if([regex]::Matches($before,[regex]::Escape($old)).Count -ne 1){throw 'Ambiguous libroot ABI rule.'}
 $after=$before.Replace($old,$new)
}elseif($before.Contains($new)){$after=$before}else{throw 'Unrecognized libroot ABI rule.'}
$destination=Join-Path $runtime 'toolchain/windows/iphone/bin/ld64.lld.real.exe'
Copy-Item -LiteralPath $linker -Destination $destination -Force
if((Get-FileHash -LiteralPath $destination).Hash -ine $ExpectedSHA256){throw 'Copied linker checksum differs.'}
[IO.File]::WriteAllText($rules,$after,[Text.UTF8Encoding]::new($false))
$marker | Add-Member -NotePropertyName arm64eLinkerProfile -NotePropertyValue 'llvm-main-964c17a1-ios14-abi0' -Force
$marker | Add-Member -NotePropertyName arm64eLinkerSHA256 -NotePropertyValue $ExpectedSHA256.ToUpperInvariant() -Force
$marker | Add-Member -NotePropertyName arm64eMinimumOS -NotePropertyValue '14.0' -Force
[IO.File]::WriteAllText($markerPath,($marker|ConvertTo-Json),[Text.UTF8Encoding]::new($false))
Copy-Item -LiteralPath (Join-Path $PSScriptRoot '../native/arm64e-linker/source.lock.json') -Destination (Join-Path $runtime 'licenses/arm64e-linker-source.lock.json') -Force
& (Join-Path $PSScriptRoot 'New-RuntimeManifest.ps1') -RuntimeDirectory $runtime
& (Join-Path $runtime 'shims/theosmake.exe') verify-runtime
if($LASTEXITCODE){throw 'arm64e candidate manifest verification failed.'}
