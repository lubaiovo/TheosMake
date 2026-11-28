[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
$ErrorActionPreference='Stop'
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$markerPath=Join-Path $root '.theosmake-runtime.json'
if(Test-Path -LiteralPath (Join-Path $root '.theosmake-install.json')){throw 'SSH patch refuses installed runtimes.'}
if(Test-Path -LiteralPath $markerPath){
 $marker=Get-Content -LiteralPath $markerPath -Raw|ConvertFrom-Json
 if($marker.version -cne '0.1.4-dev' -or $marker.backend -cne 'win32'){throw 'SSH patch requires the independent 0.1.4 Win32 candidate.'}
}
$specs=@(
 @('install.exec','install-exec','975AB64D4D47101CDA14DE33BE6DBE865AA33DF17AC9934DBE31D40A262AB75C'),
 @('install.copyFile','install-copy','AD5D8D39C1B87B7EFF6E57CB9216F36341262B820C4F012589C12868804EC9CB')
)
foreach($spec in $specs){
 $path=Join-Path $root ('theos/bin/'+$spec[0])
 $body='#!/bin/sh'+"`n"+'exec "$THEOSMAKE_HOME/bin/theosmake.exe" '+$spec[1]+' "$@"'+"`n"
 if([IO.File]::ReadAllText($path) -ceq $body){continue}
 if((Get-FileHash -LiteralPath $path).Hash -cne $spec[2]){throw ('Unrecognized upstream SSH helper: '+$spec[0])}
 [IO.File]::WriteAllText($path,$body,[Text.UTF8Encoding]::new($false))
}
Write-Output 'Native SSH install helpers prepared; no device connection made.'
