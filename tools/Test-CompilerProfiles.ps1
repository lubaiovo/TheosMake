[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
 [Parameter(Mandatory=$true)][string]$OutputDirectory
)
$ErrorActionPreference='Stop'
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$testRoot=[IO.Path]::GetFullPath($OutputDirectory)
if(Test-Path -LiteralPath $testRoot){throw 'Profile test output directory already exists'}
New-Item -ItemType Directory -Path (Join-Path $testRoot 'theos/makefiles') | Out-Null
$utf8=[Text.UTF8Encoding]::new($false)
$common=@'
THEOS_OBJ_DIR_NAME ?= obj
ifeq ($(THEOS_CURRENT_ARCH),)
THEOS_OBJ_DIR = $(_THEOS_LOCAL_DATA_DIR)/$(THEOS_OBJ_DIR_NAME)
else
THEOS_OBJ_DIR = $(_THEOS_LOCAL_DATA_DIR)/$(THEOS_OBJ_DIR_NAME)/$(THEOS_CURRENT_ARCH)
endif
'@
$commonPath=Join-Path $testRoot 'theos/makefiles/common.mk'
[IO.File]::WriteAllText($commonPath,$common.Replace("`r`n","`n"),$utf8)
& (Join-Path $PSScriptRoot 'Patch-ObfuscationRuntime.ps1') -RuntimeDirectory $testRoot
$patched=[IO.File]::ReadAllText($commonPath)
& (Join-Path $PSScriptRoot 'Patch-ObfuscationRuntime.ps1') -RuntimeDirectory $testRoot
if([IO.File]::ReadAllText($commonPath) -cne $patched){throw 'Profile patch is not idempotent'}
$fixture=@'
ifneq ($(PROJECT_PROFILE),)
THEOSMAKE_COMPILER = $(PROJECT_PROFILE)
endif
_THEOS_LOCAL_DATA_DIR := .theos
include theos/makefiles/common.mk
.PHONY: all recurse
all:
	@printf '%s|%s|%s\n' '$(THEOSMAKE_COMPILER)' '$(THEOS_OBJ_DIR)' "$$THEOSMAKE_COMPILER"
recurse:
	@$(MAKE) --no-print-directory all
'@
[IO.File]::WriteAllText((Join-Path $testRoot 'Makefile'),$fixture.Replace("`r`n","`n"),$utf8)
$savedProfile=[Environment]::GetEnvironmentVariable('THEOSMAKE_COMPILER','Process')
$savedMakeflags=$env:MAKEFLAGS
$results=@()
try {
 $env:MAKEFLAGS=$null
 Push-Location $testRoot
 try {
  $make=Join-Path $runtime 'libexec/gnumake.exe'
  $shell=(Join-Path $runtime 'bin/sh.exe').Replace('\','/')
  $cases=@(
   @{name='default';env=$null;args=@();want='standard|.theos/obj/theosmake-standard|standard'},
   @{name='environment';env='ollvm';args=@();want='ollvm|.theos/obj/theosmake-ollvm|ollvm'},
   @{name='project-over-environment';env='ollvm';args=@('PROJECT_PROFILE=hikari');want='hikari|.theos/obj/theosmake-hikari|hikari'},
   @{name='command-over-project';env='ollvm';args=@('PROJECT_PROFILE=hikari','THEOSMAKE_COMPILER=standard');want='standard|.theos/obj/theosmake-standard|standard'},
   @{name='environment-override-e';env='ollvm';args=@('-e','PROJECT_PROFILE=hikari');want='ollvm|.theos/obj/theosmake-ollvm|ollvm'},
   @{name='recursive-custom-object-dir';env='hikari';args=@('THEOS_OBJ_DIR_NAME=custom/cache','THEOS_CURRENT_ARCH=arm64e','recurse');want='hikari|.theos/custom/cache/theosmake-hikari/arm64e|hikari'},
   @{name='invalid';env='invalid';args=@();want=$null}
  )
  foreach($case in $cases){
   [Environment]::SetEnvironmentVariable('THEOSMAKE_COMPILER',$case.env,'Process')
   $arguments=@('--no-print-directory',('SHELL='+$shell))+@($case.args)
   # Windows PowerShell 5.1 raises redirected native stderr as a terminating
   # error under 'Stop'; the invalid case expects make's error text and exit code.
   $ErrorActionPreference='Continue'
   $output=@(& $make @arguments 2>&1 | ForEach-Object {"$_"})
   $code=$LASTEXITCODE
   $ErrorActionPreference='Stop'
   if($null -eq $case.want){
    if($code -eq 0 -or ($output -join "`n") -notmatch 'THEOSMAKE_COMPILER must be'){throw "Invalid profile unexpectedly accepted: $output"}
   }elseif($code -ne 0 -or ($output -join "`n").Trim() -cne $case.want){throw "Profile case $($case.name) failed (exit $code): $output"}
   $results+=[ordered]@{case=$case.name;exit=$code;output=$output;passed=$true}
  }
 } finally {Pop-Location}
} finally {
 [Environment]::SetEnvironmentVariable('THEOSMAKE_COMPILER',$savedProfile,'Process')
 $env:MAKEFLAGS=$savedMakeflags
}
$report=[ordered]@{schema=1;runtime=$runtime;cases=$results;passed=$true}
[IO.File]::WriteAllText((Join-Path $testRoot 'results.json'),($report|ConvertTo-Json -Depth 6),$utf8)
$report|ConvertTo-Json -Depth 6
