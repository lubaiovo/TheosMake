[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$marker=Join-Path $root '.theosmake-runtime.json'
# Fresh Prepare-DevelopmentRuntime runs Patch-Theos before writing its marker.
if(Test-Path -LiteralPath $marker){
 $identity=[IO.File]::ReadAllText($marker)|ConvertFrom-Json
 if($identity.version -cne '0.1.4-dev' -or $identity.backend -cne 'win32'){
  throw 'Parallel settings patch only accepts a new unmarked runtime or the 0.1.4-dev Win32 candidate.'
 }
}
$utf8=[Text.UTF8Encoding]::new($false,$true)
function Read-ParallelRule([string]$Path){
 $bytes=[IO.File]::ReadAllBytes($Path)
 if($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF){throw ('Expected UTF-8 rule without BOM: '+$Path)}
 $body=$utf8.GetString($bytes)
 if($body.Contains("`r")){throw ('Expected LF rule from Patch-Theos.ps1: '+$Path)}
 [pscustomobject]@{path=$Path;original=$body;body=$body;bytes=$bytes}
}
function Replace-ParallelAnchor($Rule,[string]$Before,[string]$After,[string]$Label){
 $beforeCount=[regex]::Matches($Rule.body,'(?m)^'+[regex]::Escape($Before)+'$').Count
 $afterCount=[regex]::Matches($Rule.body,'(?m)^'+[regex]::Escape($After)+'$').Count
 if($beforeCount -eq 0 -and $afterCount -eq 1){return}
 if($beforeCount -ne 1 -or $afterCount -ne 0){throw ('Unexpected or conflicting '+$Label+' rule.')}
 $Rule.body=[regex]::Replace($Rule.body,'(?m)^'+[regex]::Escape($Before)+'$',[Text.RegularExpressions.MatchEvaluator]{param($match) $After})
}
$platform=Read-ParallelRule (Join-Path $root 'theos/makefiles/platform/Windows.mk')
$master=Read-ParallelRule (Join-Path $root 'theos/makefiles/master/rules.mk')
Replace-ParallelAnchor $platform '_THEOS_PLATFORM_GET_LOGICAL_CORES := nproc' '_THEOS_PLATFORM_GET_LOGICAL_CORES := "$(THEOSMAKE_HOME)/bin/theosmake.exe" jobs' 'Windows default CPU query'

# GNU Make normalizes actual switches into MFLAGS before appending command-line
# variable assignments to MAKEFLAGS. A variable such as OPTFLAG=-O3 or EXTRA=-j
# must not masquerade as an explicit output-sync/jobs option.
Replace-ParallelAnchor $master 'ifeq ($(findstring -j,$(MAKEFLAGS)),)' 'ifeq ($(findstring -j,$(MFLAGS)),)' 'master explicit jobs'
Replace-ParallelAnchor $master 'ifeq ($(findstring -O,$(MAKEFLAGS)),)' 'ifeq ($(findstring -O,$(MFLAGS)),)' 'master explicit output sync'
$expected=@'
ifeq ($(MAKELEVEL)$(_THEOS_INTERNAL_USE_PARALLEL_BUILDING),0$(_THEOS_TRUE))
# If jobs haven’t already been specified, and we know how to get the number of logical cores on this
# platform, set jobs to the logical core count (CPU cores multiplied by threads per core).
ifneq ($(_THEOS_PLATFORM_GET_LOGICAL_CORES),)
ifeq ($(findstring -j,$(MFLAGS)),)
	MAKEFLAGS += -j$(shell $(_THEOS_PLATFORM_GET_LOGICAL_CORES))
endif
ifeq ($(findstring -O,$(MFLAGS)),)
	MAKEFLAGS += -Otarget
endif
endif
endif
'@
$expected=$expected.Replace("`r`n","`n")
if([regex]::Matches($master.body,[regex]::Escape($expected)+"(?=`n)").Count -ne 1){throw 'Expected exact previously installed respectJobs master block, retaining MAKELEVEL and parallel-enable guards.'}

# Validate both files before changing either one; unchanged files keep timestamps.
foreach($rule in @($platform,$master)){
 if($rule.body -ceq $rule.original){continue}
 $temporary=$rule.path+'.parallel-'+[Guid]::NewGuid().ToString('N')+'.tmp'
 try{
  $stream=[IO.File]::Open($temporary,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
  try{$bytes=$utf8.GetBytes($rule.body);$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
  if([Convert]::ToBase64String([IO.File]::ReadAllBytes($rule.path)) -cne [Convert]::ToBase64String($rule.bytes)){throw ('Rule changed concurrently: '+$rule.path)}
  [IO.File]::Replace($temporary,$rule.path,[System.Management.Automation.Language.NullString]::Value)
 }finally{if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary}}
}
Write-Host 'Parallel defaults patched; explicit make options and recursive jobserver remain authoritative.'
