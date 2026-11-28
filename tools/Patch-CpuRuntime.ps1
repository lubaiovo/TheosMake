[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$marker=Join-Path $runtime '.theosmake-runtime.json'
# Prepare-DevelopmentRuntime applies the patch before creating its marker.
# Refuse older preserved/installed runtimes when a marker is already present.
if(Test-Path -LiteralPath $marker){
 $identity=[IO.File]::ReadAllText($marker)|ConvertFrom-Json
 if($identity.version -cne '0.1.4-dev' -or $identity.backend -cne 'win32'){
  throw 'CPU rule patch only accepts a new unmarked runtime or the 0.1.4-dev Win32 candidate.'
 }
}
$rules=Join-Path $runtime 'theos/makefiles/instance/rules.mk'
$utf8=[Text.UTF8Encoding]::new($false,$true)
$beforeBytes=[IO.File]::ReadAllBytes($rules)
if($beforeBytes.Length -ge 3 -and $beforeBytes[0] -eq 0xEF -and $beforeBytes[1] -eq 0xBB -and $beforeBytes[2] -eq 0xBF){throw 'Expected UTF-8 rules.mk without a BOM.'}
$before=$utf8.GetString($beforeBytes)
if($before.Contains("`r")){throw 'Expected LF rules.mk from Patch-Theos.ps1.'}
$macroPattern='(?ms)^define _THEOS_TEMPLATE_ARCHIVE_LINKING_RULE\n.*?^endef(?:\n|$)'
$macros=[regex]::Matches($before,$macroPattern)
if($macros.Count -ne 1){throw 'Expected exactly one upstream archive linking macro.'}
$macro=$macros[0]
$original="`t"+'$(ECHO_MERGING)$(ECHO_UNBUFFERED)$(TARGET_LIPO) $(foreach ARCH,$(TARGET_ARCHS),-arch $(ARCH) $(THEOS_OBJ_DIR)/$(ARCH)/$(1)) -create -output "$$@"$(ECHO_END)'
# FORCE must still run recursive dependency checks. Only the outer archive
# merge is conditional: missing inputs deliberately reach lipo and fail there.
# ECHO_NOTHING owns the leading make @; strip it from the nested stage wrapper.
# Preserve $$@ through the upstream eval/call expansion and architecture order.
$guarded="`t"+'$(ECHO_NOTHING)if [ ! -f "$$@" ]$(foreach ARCH,$(TARGET_ARCHS), || [ ! -f "$(THEOS_OBJ_DIR)/$(ARCH)/$(1)" ] || [ "$(THEOS_OBJ_DIR)/$(ARCH)/$(1)" -nt "$$@" ]); then $(patsubst @%,%,$(ECHO_MERGING))$(ECHO_UNBUFFERED)$(TARGET_LIPO) $(foreach ARCH,$(TARGET_ARCHS),-arch $(ARCH) $(THEOS_OBJ_DIR)/$(ARCH)/$(1)) -create -output "$$@"$(ECHO_END); fi$(ECHO_END)'
$originalCount=[regex]::Matches($macro.Value,[regex]::Escape($original)+"(?=`n)").Count
$guardedCount=[regex]::Matches($macro.Value,[regex]::Escape($guarded)+"(?=`n)").Count
if($originalCount -eq 0 -and $guardedCount -eq 1){
 Write-Host 'CPU archive merge rule already patched.'
 return
}
if($originalCount -ne 1 -or $guardedCount -ne 0){throw 'Archive merge recipe differs from the asserted upstream or patched form.'}
$patchedMacro=$macro.Value.Replace($original+"`n",$guarded+"`n")
$after=$before.Substring(0,$macro.Index)+$patchedMacro+$before.Substring($macro.Index+$macro.Length)
if([regex]::Matches($patchedMacro,[regex]::Escape($guarded)+"(?=`n)").Count -ne 1 -or $after -ceq $before){throw 'Archive merge patch postcondition failed.'}
$temporary=$rules+'.cpu-archive-'+[Guid]::NewGuid().ToString('N')+'.tmp'
try{
 $stream=[IO.File]::Open($temporary,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
 try{$bytes=$utf8.GetBytes($after);$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
 if([Convert]::ToBase64String([IO.File]::ReadAllBytes($rules)) -cne [Convert]::ToBase64String($beforeBytes)){throw 'rules.mk changed concurrently; refusing to replace it.'}
 [IO.File]::Replace($temporary,$rules,[System.Management.Automation.Language.NullString]::Value)
}finally{
 if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary}
}
Write-Host 'CPU archive merge rule patched; recursive dependency checks and native archive tools retained.'
