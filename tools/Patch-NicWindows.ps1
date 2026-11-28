[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
if(Test-Path -LiteralPath (Join-Path $root '.theosmake-install.json')){
 throw 'NIC patch refuses an installed runtime; patch a separate development candidate before packaging or installing.'
}
$marker=Join-Path $root '.theosmake-runtime.json'
if(Test-Path -LiteralPath $marker){
 $identity=[IO.File]::ReadAllText($marker)|ConvertFrom-Json
 if($identity.version -cnotin @('0.1.4','0.1.4-dev') -or $identity.backend -cne 'win32'){
  throw 'NIC patch only accepts a fresh unmarked runtime or a 0.1.4 Win32 runtime; preserved and installed older versions are refused.'
 }
}
$utf8=[Text.UTF8Encoding]::new($false,$true)
function Get-NicTextHash([string]$Text){
 $sha=[Security.Cryptography.SHA256]::Create()
 try{return [BitConverter]::ToString($sha.ComputeHash($utf8.GetBytes($Text))).Replace('-','')}finally{$sha.Dispose()}
}
$payloadPath=Join-Path $PSScriptRoot 'patches/nic-windows.json'
if((Get-FileHash -LiteralPath $payloadPath).Hash -cne '9F4C99CAFB79F6A30D9B018B7F8F761CDC18758E4C52ADEABA690556E43B2C63'){throw 'NIC patch payload identity differs from the reviewed source.'}
$payload=[IO.File]::ReadAllText($payloadPath)|ConvertFrom-Json
if($payload.schema -ne 1 -or @($payload.files).Count -ne 2){throw 'Unexpected NIC patch payload schema.'}
$prepared=[Collections.Generic.List[object]]::new()
foreach($file in $payload.files){
 if($file.path -cnotin @('theos/vendor/nic/bin/nic.pl','theos/vendor/nic/bin/lib/NIC/NICBase/File.pm')){throw 'Unexpected NIC patch target.'}
 $path=[IO.Path]::GetFullPath((Join-Path $root $file.path))
 if(-not $path.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'NIC patch target escaped its runtime.'}
 $bytes=[IO.File]::ReadAllBytes($path)
 if($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF){throw ('Expected BOM-free NIC input: '+$path)}
 $body=$utf8.GetString($bytes).Replace("`r`n","`n")
 $hash=Get-NicTextHash $body
 if($hash -ceq $file.afterSHA256){continue}
 $upgrading=$hash -cin @($file.upgradeFromSHA256)
 if($hash -cne $file.beforeSHA256 -and -not $upgrading){throw ('NIC input differs from the pinned upstream, exact known intermediate or patched source: '+$path)}
 foreach($change in $file.changes){
  # Upgrade only the explicitly pinned intermediate, skipping exact changes
  # it already contains. Arbitrary partial edits never enter this branch.
  if($upgrading -and [regex]::Matches($body,[regex]::Escape($change.after)).Count -eq 1){continue}
  if([string]::IsNullOrEmpty($change.before) -or [regex]::Matches($body,[regex]::Escape($change.before)).Count -ne 1){throw ('NIC patch anchor differs: '+$change.label)}
  $body=$body.Replace($change.before,$change.after)
 }
 if((Get-NicTextHash $body) -cne $file.afterSHA256){throw ('NIC patch output identity differs: '+$path)}
 $prepared.Add([pscustomobject]@{path=$path;bytes=$bytes;body=$body})
}
# Assert every file before writing any, and keep already-patched timestamps.
foreach($file in $prepared){
 $temporary=$file.path+'.nic-win32-'+[Guid]::NewGuid().ToString('N')+'.tmp'
 try{
  $stream=[IO.File]::Open($temporary,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
  try{$bytes=$utf8.GetBytes($file.body);$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
  if([Convert]::ToBase64String([IO.File]::ReadAllBytes($file.path)) -cne [Convert]::ToBase64String($file.bytes)){throw ('NIC input changed concurrently: '+$file.path)}
  [IO.File]::Replace($temporary,$file.path,[System.Management.Automation.Language.NullString]::Value)
 }finally{if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary}}
}
Write-Host ('Native NIC patch verified; changed files: '+$prepared.Count)
