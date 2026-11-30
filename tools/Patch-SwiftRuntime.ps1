[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
$ErrorActionPreference='Stop'
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
if(-not (Test-Path -LiteralPath (Join-Path $runtime '.theosmake-runtime.json'))) {throw 'Select a prepared TheosMake runtime'}
$utf8=[Text.UTF8Encoding]::new($false)
function Read-Source([string]$Relative) { [IO.File]::ReadAllText((Join-Path $runtime $Relative)).Replace("`r`n","`n") }
function Save-Source([string]$Relative,[string]$Content) { [IO.File]::WriteAllText((Join-Path $runtime $Relative),$Content,$utf8) }
$target='theos\makefiles\targets\Windows\iphone.mk'
$body=Read-Source $target
if(-not $body.Contains('# TheosMake native Swift toolchain.')) {
    $addition=@'

# TheosMake native Swift toolchain.
TARGET_SWIFTC := $(THEOSMAKE_HOME)/bin/swiftc.exe
TARGET_SWIFT_SUPPORT_BIN := $(THEOSMAKE_HOME)/bin
_THEOS_TARGET_SWIFT_LDPATHS := $(SYSROOT)/usr/lib/swift
_THEOS_TARGET_SWIFT_LDFLAGS := -Wl,-rpath,/usr/lib/swift
_THEOS_TARGET_SWIFTFLAGS := -sdk "$(ISYSROOT)" -runtime-compatibility-version none -Xfrontend -disable-autolinking-runtime-compatibility -Xfrontend -disable-autolinking-runtime-compatibility-dynamic-replacements
'@
    $anchor='include $(THEOS_MAKE_PATH)/targets/_common/darwin_tail.mk'
    if(-not $body.Contains($anchor)) {throw 'Swift target anchor missing'}
    Save-Source $target $body.Replace($anchor,$anchor+"`n"+$addition+"`n")
}
$rules='theos\makefiles\instance\rules.mk'
$body=Read-Source $rules
if(-not $body.Contains('# TheosMake Swift support tools are native executables.')) {
    $anchor="`t"+'$(ECHO_NOTHING)$(THEOS_BIN_PATH)/swift-bootstrapper.pl $(_THEOS_PLATFORM_SWIFT) $(THEOS_VENDOR_SWIFT_SUPPORT_PATH) '+"'"+'$(PRINT_FORMAT_BLUE) "Building Swift support tools"'+"'"+' >&2$(ECHO_END)'
    if(-not $body.Contains($anchor)){throw 'Swift bootstrap anchor missing'}
    $replacement="# TheosMake Swift support tools are native executables.`n"+"`t"+'$(ECHO_NOTHING)$(THEOSMAKE_HOME)/bin/theosmake.exe swift-support-check$(ECHO_END)'
    $body=$body.Replace($anchor,$replacement)
    # Output-file-map objects and their stamp must change with compiler flags.
    $body=$body.Replace('_SWIFT_STAMP = $(THEOS_OBJ_DIR)/.swift-stamp','_SWIFT_STAMP = $(THEOS_OBJ_DIR)/.swift-stamp.$(_THEOS_OBJ_FILE_TAG)')
    # Keep the compiler failure when its output is piped through the formatter.
    $body=$body.Replace('$(ECHO_NOTHING)$(TARGET_SWIFTC) -c','$(ECHO_NOTHING)set -o pipefail; $(TARGET_SWIFTC) -c')
    Save-Source $rules $body
}
Write-Host 'Applied native Swift rules.'
$body=Read-Source $rules
if(-not $body.Contains('# TheosMake recover missing Swift outputs.')) {
    $anchor='# https://www.gnu.org/software/automake/manual/html_node/Multiple-Outputs.html'
    $recovery=@'
# TheosMake recover missing Swift outputs.
_THEOSMAKE_SWIFT_OUTPUTS = $(addprefix $(THEOS_OBJ_DIR)/,$(filter %.swift.$(_THEOS_OBJ_FILE_TAG).o,$(OBJ_FILES))) $(THEOS_OBJ_DIR)/$(THEOS_CURRENT_INSTANCE).swiftmodule $(if $(_THEOS_GENERATE_SWIFTMODULE_HEADER),$(_SWIFTMODULE_HEADER))
ifneq ($(_SWIFT_FILE_COUNT),0)
ifneq ($(words $(wildcard $(_THEOSMAKE_SWIFT_OUTPUTS))),$(words $(_THEOSMAKE_SWIFT_OUTPUTS)))
.PHONY: theosmake-swift-outputs-missing
$(_SWIFT_STAMP): theosmake-swift-outputs-missing
endif
endif

'@
    if(-not $body.Contains($anchor)) {throw 'Missing Swift output recovery anchor'}
    $body=$body.Replace($anchor,$recovery+"`n"+$anchor)
    # Adding/removing a Swift source also selects a new module build stamp.
    $body=$body.Replace('$(ALL_SWIFTFLAGS) $(ALL_ORIONFLAGS)"','$(ALL_SWIFTFLAGS) $(ALL_ORIONFLAGS) $(SWIFT_FILES)"')
    Save-Source $rules $body
}
$notes=Join-Path $PSScriptRoot '..\native\swift-support\apinotes\Dispatch.apinotes'
if((Get-FileHash -LiteralPath $notes -Algorithm SHA256).Hash -ne 'B354C48B4DA0C515870E9E1C5280B0CB62E7CDB1302B91957048C17FF657481A'){throw 'Dispatch API notes hash mismatch'}
foreach($sdk in Get-ChildItem -LiteralPath (Join-Path $runtime 'theos\sdks') -Directory -Filter 'iPhoneOS*.sdk') {
    $dispatch=Join-Path $sdk.FullName 'usr\include\dispatch'
    if(Test-Path -LiteralPath $dispatch -PathType Container) {
        $destination=Join-Path $dispatch 'Dispatch.apinotes'
        if(-not (Test-Path -LiteralPath $destination)) {Copy-Item -LiteralPath $notes -Destination $destination}
    }
}
