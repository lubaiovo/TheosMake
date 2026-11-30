[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
$ErrorActionPreference='Stop'
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$common=Join-Path $runtime 'theos/makefiles/common.mk'
$body=[IO.File]::ReadAllText($common).Replace("`r`n","`n")
$marker='# TheosMake optional compiler profiles.'
if($body.Contains($marker)){return}
$anchor='ifeq ($(THEOS_CURRENT_ARCH),)'+"`n"+'THEOS_OBJ_DIR = $(_THEOS_LOCAL_DATA_DIR)/$(THEOS_OBJ_DIR_NAME)'
if(-not $body.Contains($anchor)){throw 'Expected Theos object-directory anchor not found'}
$profiles=@'
# TheosMake optional compiler profiles.
THEOSMAKE_COMPILER ?= standard
override THEOSMAKE_COMPILER := $(strip $(THEOSMAKE_COMPILER))
ifeq ($(THEOSMAKE_COMPILER),)
override THEOSMAKE_COMPILER := standard
endif
ifneq ($(words $(THEOSMAKE_COMPILER)),1)
$(error THEOSMAKE_COMPILER must be standard, hikari or ollvm)
endif
ifeq ($(filter $(THEOSMAKE_COMPILER),standard hikari ollvm),)
$(error THEOSMAKE_COMPILER must be standard, hikari or ollvm)
endif
export THEOSMAKE_COMPILER
# Keep custom object-directory prefixes and schema/target suffixes. A profile
# change gets fresh objects without deleting existing project output.
ifneq ($(notdir $(THEOS_OBJ_DIR_NAME)),theosmake-$(THEOSMAKE_COMPILER))
_THEOSMAKE_BASE_OBJ_DIR_NAME := $(THEOS_OBJ_DIR_NAME)
override THEOS_OBJ_DIR_NAME := $(_THEOSMAKE_BASE_OBJ_DIR_NAME)/theosmake-$(THEOSMAKE_COMPILER)
endif

'@
$body=$body.Replace($anchor,($profiles+"`n"+$anchor))
[IO.File]::WriteAllText($common,$body,[Text.UTF8Encoding]::new($false))
