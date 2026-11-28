[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$SourceDirectory)
$ErrorActionPreference='Stop'
$root=(Resolve-Path -LiteralPath $SourceDirectory).Path
$lock=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'source.lock.json') -Raw|ConvertFrom-Json
$file=Join-Path $root $lock.relativePath
$hash=(Get-FileHash -LiteralPath $file).Hash
if($hash -ieq $lock.afterSHA256){Write-Output 'Constant vptr signing patch already applied.';return}
if($hash -ine $lock.beforeSHA256){throw 'Unexpected Clang source identity; patch refused.'}
$body=[IO.File]::ReadAllText($file)
if([regex]::Matches($body,[regex]::Escape($lock.anchor)).Count -ne 1){throw 'Expected exactly one constant vptr emission anchor.'}
$after=$body.Replace($lock.anchor,$lock.replacement)
$bytes=[Text.UTF8Encoding]::new($false).GetBytes($after)
$sha=[Security.Cryptography.SHA256]::Create()
try{$actual=([BitConverter]::ToString($sha.ComputeHash($bytes))).Replace('-','')}finally{$sha.Dispose()}
if($actual -ine $lock.afterSHA256){throw 'Patched source hash differs; no file written.'}
[IO.File]::WriteAllBytes($file,$bytes)
Write-Output 'Applied fixed-source constant C++ vptr authentication patch.'
