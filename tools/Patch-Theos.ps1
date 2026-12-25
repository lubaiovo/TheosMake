[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
$ErrorActionPreference='Stop'
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$theos=Join-Path $root 'theos'
$utf8=[Text.UTF8Encoding]::new($false)
function Write-LF([string]$Path,[string]$Content) { [IO.File]::WriteAllText($Path,($Content -replace "`r`n","`n"),$utf8) }
function Replace-Required([string]$Path,[string]$Before,[string]$After) {
    $body=[IO.File]::ReadAllText($Path) -replace "`r`n","`n"
    if (-not $body.Contains($Before)) { throw "Expected upstream text not found in $Path" }
    Write-LF $Path $body.Replace($Before,$After)
}
$common=Join-Path $theos 'makefiles\common.mk'
Replace-Required $common 'export _THEOS_PLATFORM = $(uname_s)' 'export _THEOS_PLATFORM := Windows'
Replace-Required $common 'export _THEOS_OS = $(if $(uname_o),$(uname_o),$(uname_s))' 'export _THEOS_OS := Windows'
Replace-Required $common 'export PATH := $(THEOS_BIN_PATH):$(PATH)' 'export PATH := $(PATH)'
Replace-Required $common 'FAKEROOT := $(THEOS_BIN_PATH)/fakeroot.sh -p "$(_THEOS_LOCAL_DATA_DIR)/fakeroot"' 'FAKEROOT := "$(THEOSMAKE_HOME)/bin/fakeroot.exe" -p "$(_THEOS_LOCAL_DATA_DIR)/fakeroot"'
$master=Join-Path $theos 'makefiles\master\rules.mk'
Replace-Required $master '$(THEOS_VENDOR_INCLUDE_PATH)/.git' '$(THEOS_VENDOR_INCLUDE_PATH)/substrate.h'
Replace-Required $master '$(THEOS_VENDOR_LIBRARY_PATH)/.git' '$(THEOS_VENDOR_LIBRARY_PATH)/CydiaSubstrate.framework/CydiaSubstrate.tbd'
$defaultJobs=@'
	MAKEFLAGS += -j$(shell $(_THEOS_PLATFORM_GET_LOGICAL_CORES)) -Otarget
'@
$respectJobs=@'
ifeq ($(findstring -j,$(MAKEFLAGS)),)
	MAKEFLAGS += -j$(shell $(_THEOS_PLATFORM_GET_LOGICAL_CORES))
endif
ifeq ($(findstring -O,$(MAKEFLAGS)),)
	MAKEFLAGS += -Otarget
endif
'@
Replace-Required $master $defaultJobs $respectJobs

$target=Join-Path $theos 'makefiles\target.mk'
$body=[IO.File]::ReadAllText($target)
$replacement=@'
define ___get_target_args
$(subst ;,$(___newline),$(shell "$(THEOSMAKE_HOME)/bin/theosmake.exe" target-args "$(1)"))
endef
'@
$pattern='(?s)define ___get_target_args\r?\n.*?endef'
if ([regex]::Matches($body,$pattern).Count -ne 1) { throw 'Unexpected target argument function.' }
$body=[regex]::Replace($body,$pattern,[Text.RegularExpressions.MatchEvaluator]{param($match) $replacement})
Write-LF $target $body

$platform=Join-Path $theos 'makefiles\platform\Windows.mk'
$native=@'

# TheosMake: native Windows host tools, no MSYS/Cygwin dependency.
SDKBINPATH := $(THEOSMAKE_HOME)/toolchain/windows/iphone/bin
_THEOS_PLATFORM_DPKG_DEB := $(THEOSMAKE_HOME)/bin/dpkg-deb.exe
_THEOS_PLATFORM_DPKG_DEB_COMPRESSION := gzip
TARGET_CODESIGN := $(THEOSMAKE_HOME)/bin/ldid.exe
TARGET_STRIP := $(SDKBINPATH)/llvm-strip.exe
TARGET_CC := $(THEOSMAKE_HOME)/bin/clang.exe
TARGET_CXX := $(THEOSMAKE_HOME)/bin/clang++.exe
TARGET_LD := $(THEOSMAKE_HOME)/bin/clang.exe
KEEP_LOGOS_INTERMEDIATES ?= 1
# make show: no cygpath here; the helper resolves the package path and opens Explorer.
_THEOS_PLATFORM_SHOW_IN_FILE_MANAGER := "$(THEOSMAKE_HOME)/bin/theosmake.exe" show-in-explorer
_THEOS_PLATFORM_SHOW_IN_FILE_MANAGER_PATH_TRANSLATOR :=
'@
Write-LF $platform ([IO.File]::ReadAllText($platform)+$native+"`n")
$tail=Join-Path $theos 'makefiles\targets\_common\darwin_tail.mk'
Write-LF $tail ([IO.File]::ReadAllText($tail)+"`n"+'_THEOS_TARGET_LDFLAGS += -fuse-ld=$(THEOSMAKE_HOME)/bin/ld.exe'+"`n")

$package=Join-Path $theos 'makefiles\package.mk'
Replace-Required $package '"$(THEOS_BIN_PATH)/package_version.sh"' '"$(THEOSMAKE_HOME)/bin/theosmake.exe" package-version'
Replace-Required $package '$(THEOS_BIN_PATH)/convert_xml_plist.sh -D' '"$(THEOSMAKE_HOME)/bin/theosmake.exe" optimize-plists -D'
$deb=Join-Path $theos 'makefiles\package\deb.mk'
Replace-Required $deb '$(shell du $(_THEOS_PLATFORM_DU_EXCLUDE) DEBIAN -ks "$(THEOS_STAGING_DIR)" | cut -f 1)' '$(shell "$(THEOSMAKE_HOME)/bin/theosmake.exe" staging-size "$(THEOS_STAGING_DIR)")'

# Rewrite the finite Bash tests in build rules to POSIX ash syntax. Project
# Makefiles remain unchanged; arbitrary user Bash scripts are not reinterpreted.
foreach ($file in Get-ChildItem -LiteralPath (Join-Path $theos 'makefiles') -Filter '*.mk' -Recurse) {
    $text=[IO.File]::ReadAllText($file.FullName)
    $text=$text.Replace('if [[ -f "$$f" || -d "$$f" ]]; then','if [ -f "$$f" ] || [ -d "$$f" ]; then')
    $text=$text.Replace('[[','[').Replace(']]',']').Replace(' == ',' = ')
    $text=$text.Replace('&> /dev/null','> /dev/null 2>&1')
    Write-LF $file.FullName $text
}

# CPU candidate rule fixes are asserted separately and must not touch the
# dynamic linker recipe or replace native libtool/lipo.
& (Join-Path $PSScriptRoot 'Patch-CpuRuntime.ps1') -RuntimeDirectory $root
& (Join-Path $PSScriptRoot 'Patch-ParallelSettings.ps1') -RuntimeDirectory $root
& (Join-Path $PSScriptRoot 'Patch-NicWindows.ps1') -RuntimeDirectory $root
& (Join-Path $PSScriptRoot 'Patch-SshRuntime.ps1') -RuntimeDirectory $root
& (Join-Path $PSScriptRoot 'Patch-ObfuscationRuntime.ps1') -RuntimeDirectory $root
& (Join-Path $PSScriptRoot 'Patch-MakeSpeed.ps1') -RuntimeDirectory $root
