[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$project=Split-Path $PSScriptRoot -Parent
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
if($root -eq [IO.Path]::GetPathRoot($root).TrimEnd('\') -or ((Get-Item -LiteralPath $root).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Choose a separate non-root candidate runtime.'}
if(Test-Path -LiteralPath (Join-Path $root '.theosmake-install.json')){throw 'Substrate repair refuses installed runtimes. Prepare a new 0.1.4 candidate.'}
$marker=Join-Path $root '.theosmake-runtime.json'
if(Test-Path -LiteralPath $marker){
    $identity=[IO.File]::ReadAllText($marker)|ConvertFrom-Json
    if($identity.version -cne '0.1.4-dev'){throw 'Substrate repair refuses runtimes other than the 0.1.4-dev candidate.'}
}
$source=Join-Path $project 'native/substrate-stubs'
$lock=Get-Content -LiteralPath (Join-Path $source 'source.lock.json') -Raw|ConvertFrom-Json
if($lock.schema -ne 1 -or $lock.commit -cne '6f2af307568e6b8c52181d26314b0cd69ffaf188' -or $lock.inputs.Count -ne 2){throw 'Unexpected Substrate source lock.'}
$expectedSymbols=@('_MSCloseImage','_MSDebug','_MSFindAddress','_MSFindSymbol','_MSGetImageByName','_MSHookClassPair','_MSHookFunction','_MSHookMemory','_MSHookMessageEx','_MSImageAddress','_MSMapImage')
if(($lock.symbols -join ',') -cne ($expectedSymbols -join ',')){throw 'Substrate export lock changed.'}
$targets=@('armv7-ios','armv7s-ios','arm64-ios','arm64e-ios')
if(($lock.targets -join ',') -cne ($targets -join ',')){throw 'Substrate architecture lock changed.'}
$expectedHashes=@('5D2267F663AD55000A7FA94CBDB959F0AA1F44C0F3C5F674E86D3C838FA713E1','A755ABC1685F8C740B09CC8B4C9C9A607246BB306F6AC4D625A34DEB5D01D3A4')
$expectedNames=@('/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate','@rpath/CydiaSubstrate.framework/CydiaSubstrate')
$legacyHashes=@('35DB8CDC63BDD613F7510CB8185839EBC1532028147DA5564C92AEAC2DC0F523','17C7C09F08894CF5C003C8B8D870F802C4448B88219FC2EE317CB6FF4600C632')
$utf8=[Text.UTF8Encoding]::new($false,$true)
$changes=[Collections.Generic.List[object]]::new()
$master=Join-Path $root 'theos/makefiles/master/rules.mk'
if(-not(Test-Path -LiteralPath $master -PathType Leaf) -or ((Get-Item -LiteralPath $master).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Candidate lacks a regular Theos master rules.mk.'}
$masterBefore=[IO.File]::ReadAllBytes($master)
$masterBody=$utf8.GetString($masterBefore)
$oldCheck='$(call __exists,$(THEOS_VENDOR_LIBRARY_PATH)/CydiaSubstrate.framework/CydiaSubstrate)'
$newCheck='$(call __exists,$(THEOS_VENDOR_LIBRARY_PATH)/CydiaSubstrate.framework/CydiaSubstrate.tbd)'
$oldCount=[regex]::Matches($masterBody,[regex]::Escape($oldCheck)).Count
$newCount=[regex]::Matches($masterBody,[regex]::Escape($newCheck)).Count
if($oldCount -eq 1 -and $newCount -eq 0){
    $changes.Add([pscustomobject]@{path=$master;data=$utf8.GetBytes($masterBody.Replace($oldCheck,$newCheck));delete=$false;before=$masterBefore})
}elseif($oldCount -ne 0 -or $newCount -ne 1){throw 'Expected exactly one recognized Theos Substrate vendor preflight.'}
for($i=0;$i -lt 2;$i++){
    $input=$lock.inputs[$i]
    if($input.sha256 -cne $expectedHashes[$i] -or $input.installName -cne $expectedNames[$i]){throw 'Pinned Substrate identity changed.'}
    $inputPath=Join-Path $source $input.file
    if((Get-FileHash -LiteralPath $inputPath).Hash -cne $expectedHashes[$i]){throw 'Pinned upstream Substrate declaration checksum differs.'}
    $body=[IO.File]::ReadAllText($inputPath)
    $symbolMatches=[regex]::Matches($body,'(?s)symbols:\s*\[([^\]]+)\]')
    if($symbolMatches.Count -ne 1){throw 'Expected one pinned Substrate export list.'}
    $symbols=@($symbolMatches[0].Groups[1].Value -split '[,\s]+'|Where-Object {$_})
    if(($symbols -join ',') -cne ($expectedSymbols -join ',') -or $body -notmatch 'archs:\s*\[ armv7, armv7s, arm64, arm64e \]' -or -not $body.Contains($expectedNames[$i])){throw 'Pinned upstream Substrate API/target declarations differ.'}
    $relative=if($i -eq 0){'theos/vendor/lib'}else{'theos/vendor/lib/iphone/rootless'}
    $library=Join-Path $root $relative
    $framework=Join-Path $library 'CydiaSubstrate.framework'
    if(-not(Test-Path -LiteralPath $framework -PathType Container)){throw 'Candidate lacks the upstream Substrate framework directory.'}
    foreach($directory in @($library,$framework)){
        $checked=[IO.Path]::GetFullPath($directory)
        if(-not $checked.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase) -or ((Get-Item -LiteralPath $directory).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Candidate framework escapes runtime or is a reparse point.'}
    }
    $v4=@(
        '--- !tapi-tbd',
        'tbd-version: 4',
        ('targets: [ '+($targets -join ', ')+' ]'),
        ('install-name: '''+$expectedNames[$i]+''''),
        'current-version: 0.0.0',
        'compatibility-version: 0.0.0',
        'exports:',
        ('  - targets: [ '+($targets -join ', ')+' ]'),
        ('    symbols: [ '+($symbols -join ', ')+' ]'),
        '...',''
    ) -join "`n"
    foreach($path in @((Join-Path $framework 'CydiaSubstrate.tbd'),(Join-Path $library 'libsubstrate.tbd'))){
        if((Test-Path -LiteralPath $path) -and ((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Refusing to replace a reparse-point stub.'}
        $changes.Add([pscustomobject]@{path=$path;data=$utf8.GetBytes($v4);delete=$false;before=if(Test-Path -LiteralPath $path){[IO.File]::ReadAllBytes($path)}else{$null}})
    }
    $binary=Join-Path $framework 'CydiaSubstrate'
    if(Test-Path -LiteralPath $binary){
        if(((Get-Item -LiteralPath $binary).Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Get-FileHash -LiteralPath $binary).Hash -cne $legacyHashes[$i]){throw 'Refusing to remove an unknown Substrate framework binary.'}
        $changes.Add([pscustomobject]@{path=$binary;data=$null;delete=$true;before=[IO.File]::ReadAllBytes($binary)})
    }
}
try{
    foreach($change in $changes){
        if($change.delete){[IO.File]::Delete($change.path)}else{[IO.File]::WriteAllBytes($change.path,$change.data)}
    }
}catch{
    foreach($change in $changes){
        if($null -eq $change.before){if(Test-Path -LiteralPath $change.path){[IO.File]::Delete($change.path)}}else{[IO.File]::WriteAllBytes($change.path,$change.before)}
    }
    throw
}
Write-Output 'Installed pinned 11-export TAPI v4 Substrate declarations for rootful/rootless framework and -lsubstrate lookup.'
