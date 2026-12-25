[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
# Theos re-reads common.mk in every recursive make, and each $(shell ...) there
# starts sh.exe and often tr/grep/cut as well. Replace the finite set of pure
# text operations with GNU Make functions. Every fast path keeps the original
# shell form as its fallback for inputs outside the common case.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$makefiles=Join-Path $root 'theos/makefiles'
$utf8=[Text.UTF8Encoding]::new($false,$true)
$files=[ordered]@{}
function Update-Rule([string]$Relative,[string]$Before,[string]$After,[int]$Count=1) {
    $Before=$Before.Replace("`r`n","`n");$After=$After.Replace("`r`n","`n")
    if(-not $files.Contains($Relative)){
        $body=$utf8.GetString([IO.File]::ReadAllBytes((Join-Path $makefiles $Relative)))
        if($body.Contains("`r")){throw "Expected LF rules from Patch-Theos.ps1: $Relative"}
        $files[$Relative]=[pscustomobject]@{original=$body;body=$body}
    }
    $rule=$files[$Relative]
    # Several replacements embed their original text as a fallback, so look for
    # the finished form first; this also makes the patch safe to run twice.
    if([regex]::Matches($rule.body,[regex]::Escape($After)).Count -eq $Count){return}
    if([regex]::Matches($rule.body,[regex]::Escape($Before)).Count -ne $Count){throw "Unexpected rule text in ${Relative}: $Before"}
    $rule.body=$rule.body.Replace($Before,$After)
}
$upper='$(1)';$lower='$(1)';$residue='$(1)'
foreach($code in 97..122){
    $small=[string][char]$code;$large=$small.ToUpperInvariant()
    $upper="`$(subst $small,$large,$upper)"
    $lower="`$(subst $large,$small,$lower)"
    $residue="`$(subst $large,,$residue)"
}
$targetResidue="`$(call __theosmake_not_upper,`$(call __theosmake_upper,`$(1)))"
foreach($character in '0123456789_.+-:'.ToCharArray()){$targetResidue="`$(subst $character,,$targetResidue)"}

$executable='__executable = $(if $(shell PATH="$(THEOS_BIN_PATH):$$PATH" type "$(1)" > /dev/null 2>&1 && echo 1),$(_THEOS_TRUE),$(_THEOS_FALSE))'
$functions=@'
# TheosMake: process-free equivalents of the small shell helpers used below.
__theosmake_upper = @UPPER@
__theosmake_lower = @LOWER@
__theosmake_not_upper = @RESIDUE@
# Characters which are not valid in a TARGET value; empty for a valid one.
__theosmake_target_residue = @TARGET@
__theosmake_same = $(and $(findstring |$(1)|,|$(2)|),$(findstring |$(2)|,|$(1)|))
__theosmake_type = $(shell PATH="$(THEOS_BIN_PATH):$$PATH" type "$(1)" > /dev/null 2>&1 && echo 1)
# Paths: an absent file is never executable; other existing files ask the shell.
__theosmake_path_executable = $(if $(wildcard $(1).exe $(1).com $(1).cmd $(1).bat $(filter %.exe,$(1))),1,$(if $(wildcard $(1)),$(call __theosmake_type,$(1))))
# Names: bundled tools first, then one shell lookup shared with sub-makes.
__theosmake_name_key = _THEOSMAKE_HAS_$(subst -,_,$(subst .,_,$(subst +,_,$(1))))
__theosmake_name_lookup = $(if $(filter undefined,$(origin $(call __theosmake_name_key,$(1)))),$(eval export $(call __theosmake_name_key,$(1)) := $(or $(call __theosmake_type,$(1)),0)))$(filter 1,$($(call __theosmake_name_key,$(1))))
__theosmake_name_executable = $(if $(wildcard $(foreach dir,$(THEOSMAKE_HOME)/bin $(THEOS_BIN_PATH) $(THEOSMAKE_HOME)/toolchain/windows/iphone/bin,$(dir)/$(1).exe)),1,$(call __theosmake_name_lookup,$(1)))
__executable = $(if $(if $(findstring /,$(1)),$(call __theosmake_path_executable,$(1)),$(call __theosmake_name_executable,$(1))),$(_THEOS_TRUE),$(_THEOS_FALSE))
'@
$functions=$functions.Replace('@UPPER@',$upper).Replace('@LOWER@',$lower).Replace('@RESIDUE@',$residue).Replace('@TARGET@',$targetResidue)
Update-Rule 'common.mk' $executable $functions
Update-Rule 'common.mk' 'THEOS_PROJECT_DIR := $(shell pwd)' 'THEOS_PROJECT_DIR := $(CURDIR)'
Update-Rule 'common.mk' '__clean_pwd = $(shell (unset CDPATH; cd "$(1)"; pwd))' '__clean_pwd = $(abspath $(1))'
Update-Rule 'common.mk' '_THEOS_SCHEMA := $(shell echo "$(strip $(schema) $(SCHEMA))" | tr ''a-z'' ''A-Z'')' '_THEOS_SCHEMA := $(call __theosmake_upper,$(strip $(schema) $(SCHEMA)))'
$cleaned='$(shell echo "$(filter-out DEFAULT,$(THEOS_SCHEMA))" | tr -Cd '' A-Z'' | tr '' A-Z'' ''_a-z'')'
Update-Rule 'common.mk' ('override _THEOS_CLEANED_SCHEMA_SET := '+$cleaned) ('override _THEOS_CLEANED_SCHEMA_SET := $(if $(strip $(call __theosmake_not_upper,$(filter-out DEFAULT,$(THEOS_SCHEMA)))),'+$cleaned+',$(subst $() $(),_,$(call __theosmake_lower,$(filter-out DEFAULT,$(THEOS_SCHEMA)))))')
Update-Rule 'common.mk' 'uname_s := $(shell uname -s)' 'uname_s := Windows_NT'
Update-Rule 'common.mk' 'uname_o := $(shell uname -o 2>/dev/null)' 'uname_o := MS/Windows'
Update-Rule 'common.mk' '_THEOS_TARGET_NAME_DEFINE := $(shell echo "$(THEOS_TARGET_NAME)" | tr ''a-z'' ''A-Z'')' '_THEOS_TARGET_NAME_DEFINE := $(call __theosmake_upper,$(THEOS_TARGET_NAME))'

# TARGET keeps empty fields, so each field carries a "_" prefix while Make
# splits it. Invalid or unusually long values still reach the helper, which
# reports the offending field.
$targetShell='$(subst ;,$(___newline),$(shell "$(THEOSMAKE_HOME)/bin/theosmake.exe" target-args "$(1)"))'
Update-Rule 'target.mk' ("define ___get_target_args`n"+$targetShell+"`nendef") (@'
__theosmake_target_fields = $(join 0: 1: 2: 3: 4: 5: 6: 7:,$(subst :, _,_$(1)))
define ___get_target_args
$(if $(1),$(if $(or $(call __theosmake_target_residue,$(1)),$(word 9,$(subst :, _,_$(1)))),@SHELL@,$(foreach field,$(call __theosmake_target_fields,$(1)),$(if $(word 2,$(subst :_, ,$(field))),export __THEOS_TARGET_ARG_$(subst :_, := ,$(field))$(___newline)))))
endef
'@.Replace('@SHELL@',$targetShell))

# The helper resolves the job setting once and exports it to GNU Make.
Update-Rule 'master/rules.mk' 'MAKEFLAGS += -j$(shell $(_THEOS_PLATFORM_GET_LOGICAL_CORES))' 'MAKEFLAGS += -j$(or $(THEOSMAKE_JOBS),$(shell $(_THEOS_PLATFORM_GET_LOGICAL_CORES)))'
Update-Rule 'targets/_common/darwin_tail.mk' '_THEOS_TARGET_SWIFT_RESOURCE_DIR := $(dir $(shell type -p $(TARGET_SWIFTC)))../lib/swift' '_THEOS_TARGET_SWIFT_RESOURCE_DIR := $(dir $(if $(findstring /,$(TARGET_SWIFTC)),$(wildcard $(TARGET_SWIFTC) $(TARGET_SWIFTC).exe),$(shell type -p $(TARGET_SWIFTC))))../lib/swift'
# One version query per compiler selection, inherited by sub-makes.
Update-Rule 'targets/_common/darwin_head.mk' '_THEOS_TARGET_CC_VERSION = $(shell $(TARGET_CC) -dumpversion)' (@'
_THEOSMAKE_CC_IDENTITY = $(TARGET_CC),$(THEOSMAKE_COMPILER)
_THEOS_TARGET_CC_VERSION = $(if $(and $(_THEOSMAKE_CC_VERSION),$(call __theosmake_same,$(_THEOSMAKE_CC_VERSION_FOR),$(_THEOSMAKE_CC_IDENTITY))),,$(eval export _THEOSMAKE_CC_VERSION := $(shell $(TARGET_CC) -dumpversion))$(eval export _THEOSMAKE_CC_VERSION_FOR := $(_THEOSMAKE_CC_IDENTITY)))$(_THEOSMAKE_CC_VERSION)
'@.TrimEnd())
Update-Rule 'instance/rules.mk' 'mkdir -p $(shell dirname "$(THEOS_OBJ_DIR)/$(1)")' 'mkdir -p $(patsubst %/,%,$(dir $(THEOS_OBJ_DIR)/$(1)))' 2
foreach($field in @(@('NAME','Package'),@('ARCH','Architecture'),@('BASE_VERSION','Version'))){
    Update-Rule 'package/deb.mk' ('THEOS_PACKAGE_'+$field[0]+' := $(shell grep -i "^'+$field[1]+':" "$(_THEOS_DEB_PACKAGE_CONTROL_PATH)" | cut -d'' '' -f2-)') ('THEOS_PACKAGE_'+$field[0]+' := $(shell "$(THEOSMAKE_HOME)/bin/theosmake.exe" control-field '+$field[1]+' "$(_THEOS_DEB_PACKAGE_CONTROL_PATH)")')
}
# All rules were checked above; only now write the changed files.
$changed=0
foreach($relative in $files.Keys){
    if($files[$relative].body -ceq $files[$relative].original){continue}
    $path=Join-Path $makefiles $relative
    $temporary=$path+'.speed-'+[Guid]::NewGuid().ToString('N')+'.tmp'
    try {
        [IO.File]::WriteAllText($temporary,$files[$relative].body,$utf8)
        [IO.File]::Replace($temporary,$path,[System.Management.Automation.Language.NullString]::Value)
        $changed++
    } finally {if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary}}
}
Write-Host "Make speed rules ready; $changed file(s) changed."
