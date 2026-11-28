[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$SourceDirectory,[switch]$Undo,[switch]$TestFailAfterHeaderInstall)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=(Resolve-Path -LiteralPath $SourceDirectory).Path
$file=Join-Path $root 'llvm/lib/Analysis/ScalarEvolution.cpp'
$header=Join-Path (Split-Path -Parent $file) 'TheosSCEVFlatEqCache.h'
$preparedHeader=Join-Path $PSScriptRoot 'TheosSCEVFlatEqCache.h'
$parent='7042BC8A5DB05B8205EA019C8B0816729DFA41CF9BDE77DC0B4F097EA1AFDD93'
$headerSHA=(Get-FileHash -LiteralPath $preparedHeader).Hash
$utf8=[Text.UTF8Encoding]::new($false)
function SHA([byte[]]$Bytes){[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($Bytes))}
function Replace-Exact([string]$Text,[string]$Before,[string]$After,[int]$Expected){
 $count=0;$offset=0
 while(($offset=$Text.IndexOf($Before,$offset,[StringComparison]::Ordinal)) -ge 0){++$count;$offset+=$Before.Length}
 if($count -ne $Expected){throw ('Unexpected exact CPU patch anchor count: '+$Before)}
 return $Text.Replace($Before,$After)
}
$pairs=@(
 @('#include "llvm/ADT/EquivalenceClasses.h"',"#include `"llvm/ADT/EquivalenceClasses.h`"`n#include `"TheosSCEVFlatEqCache.h`"",1),
 @('EquivalenceClasses<const Value *> &EqCacheValue','theos_scev_flat_eqcache::LocalEqCache<const Value *> &EqCacheValue',2),
 @('EquivalenceClasses<const SCEV *> &EqCacheSCEV','theos_scev_flat_eqcache::LocalEqCache<const SCEV *> &EqCacheSCEV',1),
 @('  EquivalenceClasses<const SCEV *> EqCacheSCEV;','  theos_scev_flat_eqcache::LocalEqCache<const SCEV *> EqCacheSCEV;',1),
 @('  EquivalenceClasses<const Value *> EqCacheValue;','  theos_scev_flat_eqcache::LocalEqCache<const Value *> EqCacheValue;',1)
)
$original=[IO.File]::ReadAllBytes($file);$oldSHA=SHA $original
if($Undo){
 if(-not (Test-Path -LiteralPath $header) -or (Get-FileHash -LiteralPath $header).Hash -cne $headerSHA){throw 'Undo requires this exact CPU-only installed header.'}
}else{
 if($oldSHA -cne $parent){throw 'Require exact clean LLVM ScalarEvolution.cpp parent7042; never patch the research source.'}
 if(Test-Path -LiteralPath $header){throw 'Refusing existing local EqCache header.'}
}
$body=$utf8.GetString($original)
foreach($pair in $pairs){if($Undo){$body=Replace-Exact $body $pair[1] $pair[0] $pair[2]}else{$body=Replace-Exact $body $pair[0] $pair[1] $pair[2]}}
$destination=$utf8.GetBytes($body)
if($Undo){if((SHA $destination) -cne $parent){throw 'Undo failed exact original source recovery.'}}
else{
 $reverse=$body;foreach($pair in $pairs){$reverse=Replace-Exact $reverse $pair[1] $pair[0] $pair[2]}
 if((SHA ($utf8.GetBytes($reverse))) -cne $parent){throw 'CPU patch changed bytes beyond private type/include replacements.'}
}
$suffix='.theos-cpu-stage-'+[Guid]::NewGuid().ToString('N')
$stage=$file+$suffix;$stageHeader=$header+$suffix;$backup=$file+$suffix+'.backup'
$installed=$false;$committed=$false;$complete=$false;$unresolved=$false
try{
 [IO.File]::WriteAllBytes($stage,$destination)
 if(-not $Undo){[IO.File]::WriteAllBytes($stageHeader,[IO.File]::ReadAllBytes($preparedHeader))}
 if((Get-FileHash -LiteralPath $file).Hash -cne $oldSHA -or (Get-FileHash -LiteralPath $preparedHeader).Hash -cne $headerSHA){throw 'Source/prepared header changed during staging.'}
 if(-not $Undo){
  if((Get-FileHash -LiteralPath $stageHeader).Hash -cne $headerSHA){throw 'Staged CPU header differs.'}
  [IO.File]::Move($stageHeader,$header);$installed=$true
  if($TestFailAfterHeaderInstall){throw 'Intentional copied-fixture failure after CPU header install.'}
 }
 if((Get-FileHash -LiteralPath $file).Hash -cne $oldSHA){throw 'Source changed before atomic CPU commit.'}
 [IO.File]::Replace($stage,$file,$backup);$committed=$true
 if($Undo){
  if((Get-FileHash -LiteralPath $header).Hash -cne $headerSHA){throw 'CPU header changed before Undo removal.'}
  [IO.File]::Delete($header)
 }
 $complete=$true
}catch{
 if($committed){
  $actual=(Get-FileHash -LiteralPath $file).Hash
  if($actual -ceq (SHA $destination)){$restore=$file+$suffix+'.restore';[IO.File]::WriteAllBytes($restore,$original);[IO.File]::Replace($restore,$file,[NullString]::Value)}
  elseif($actual -cne $oldSHA){$unresolved=$true}
 }
 if(-not $Undo -and $installed -and -not $unresolved -and (Get-FileHash -LiteralPath $file).Hash -ceq $oldSHA -and (Test-Path -LiteralPath $header) -and (Get-FileHash -LiteralPath $header).Hash -ceq $headerSHA){[IO.File]::Delete($header)}
 throw
}finally{
 foreach($path in @($stage,$stageHeader)){if(Test-Path -LiteralPath $path){[IO.File]::Delete($path)}}
 if(-not $unresolved -and (Test-Path -LiteralPath $backup)){[IO.File]::Delete($backup)}
 if($unresolved){Write-Warning 'Unknown concurrent source edits: original backup retained; no overwrite attempted.'}
}
if(-not $complete){throw 'CPU patch did not complete.'}
[ordered]@{schema=1;status=if($Undo){'reverted'}else{'applied'};variant='cpu-local-flat-eqcache-v1';scope='CPU-only local partition storage; no GroupScope, statistics, oracle or GPU integration';parentSourceSHA256=$parent;sourceSHA256=(Get-FileHash -LiteralPath $file).Hash;headerSHA256=$headerSHA;exactOriginalSourceReversalVerified=$true;defaultBackend='cpu';explicitOffOrUnknownBackend='native'}|ConvertTo-Json
