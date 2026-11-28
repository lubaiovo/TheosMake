#Requires -Version 7.0
[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
 [string]$OutputDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) ('.work/ipa-proof-'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))),
 [ValidateRange(1,64)][int]$Jobs=4,
 [ValidateSet('arm64','arm64e','arm64 arm64e')][string]$Architectures='arm64'
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$project=Split-Path $PSScriptRoot -Parent
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
$fixture=Join-Path $project 'examples/hello-application'
if(Test-Path -LiteralPath $output){throw 'Choose a new IPA evidence directory; existing files are never overlaid.'}
if($output -eq [IO.Path]::GetPathRoot($output).TrimEnd('\') -or $output -eq $runtime -or $output.StartsWith($runtime+'\',[StringComparison]::OrdinalIgnoreCase) -or $output.StartsWith($fixture+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'IPA proof output must be a separate non-root directory outside runtime and fixture.'}
$make=Join-Path $runtime 'shims/make.exe';$helper=Join-Path $runtime 'shims/theosmake.exe'
$zip=Join-Path $runtime 'bin/zip.exe'
$pin=[IO.File]::ReadAllText((Join-Path $project 'third_party/native-zip/provenance.json'))|ConvertFrom-Json
foreach($path in @($make,$helper,$zip,(Join-Path $runtime 'theos/makefiles/package/ipa.mk'))){if(-not(Test-Path -LiteralPath $path -PathType Leaf)){throw ('Missing IPA test input: '+$path)}}
if((Get-FileHash -LiteralPath $zip).Hash -ine $pin.files.'bin/zip.exe'){throw 'IPA test requires the exact pinned native ZIP binary.'}
$identity=[IO.File]::ReadAllText((Join-Path $runtime '.theosmake-runtime.json'))|ConvertFrom-Json
if($identity.version -cne '0.1.4-dev' -or $identity.backend -cne 'win32'){throw 'IPA proof requires the isolated 0.1.4-dev Win32 candidate.'}
$utf8=[Text.UTF8Encoding]::new($false,$true)
New-Item -ItemType Directory -Path $output|Out-Null
$checks=[Collections.Generic.List[object]]::new()
$failure=$null;$guardFailure=$null;$first=$null;$second=$null
function Write-IpaJSON([string]$Path,$Value){
 $bytes=$utf8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 30))
 $stream=[IO.File]::Open($Path,[IO.FileMode]::CreateNew)
 try{$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
}
function Assert-Ipa([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message}}
function Get-IpaTree([string]$Root,[switch]$RuntimeTree){
 @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force|Sort-Object FullName|ForEach-Object{
  $relative=[IO.Path]::GetRelativePath($Root,$_.FullName).Replace('\','/')
  if(-not $RuntimeTree -or ($relative -notlike 'home/*' -and $relative -notlike 'tmp/*' -and $relative -notlike 'theos/.theos/*')){[pscustomobject]@{path=$relative;bytes=$_.Length;sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}}
 })
}
function Assert-IpaTree($Before,$After,[string]$Label){
 Assert-Ipa ($Before.Count -eq $After.Count) ($Label+' file count changed.')
 for($i=0;$i -lt $Before.Count;$i++){Assert-Ipa ($Before[$i].path -ceq $After[$i].path -and $Before[$i].bytes -eq $After[$i].bytes -and $Before[$i].sha256 -ceq $After[$i].sha256) ($Label+' changed: '+$Before[$i].path)}
}
function Invoke-IpaProcess([string]$Name,[string]$Executable,[string[]]$Arguments,[switch]$ExpectFailure){
 $folder=Join-Path $output ('logs/'+$Name)
 New-Item -ItemType Directory -Path $folder|Out-Null
 $info=[Diagnostics.ProcessStartInfo]::new()
 $info.FileName=$Executable;$info.WorkingDirectory=$directory
 $info.UseShellExecute=$false;$info.CreateNoWindow=$true
 $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
 foreach($argument in $Arguments){$info.ArgumentList.Add($argument)}
 $cleared=@(foreach($key in @($info.Environment.Keys)){
  if($key -like 'THEOS*' -or $key -like 'TARGET_*' -or $key -like 'ADDITIONAL_*' -or $key -in @('MAKEFLAGS','MFLAGS','GNUMAKEFLAGS','MAKEOVERRIDES','MAKELEVEL','CC','CXX','CFLAGS','CXXFLAGS','CPPFLAGS','LDFLAGS','OPTFLAG','DEBUGFLAG','SDKROOT','CPATH','C_INCLUDE_PATH','CPLUS_INCLUDE_PATH','OBJC_INCLUDE_PATH','LIBRARY_PATH','CCC_OVERRIDE_OPTIONS','CLANG_CONFIG_FILE_SYSTEM_DIR','CLANG_CONFIG_FILE_USER_DIR','CL','_CL_','LINK','_LINK_','SOURCE_DATE_EPOCH','ZIPOPT','ZIP')){$info.Environment.Remove($key)|Out-Null;$key}
 })
 $info.Environment['USERPROFILE']=Join-Path $output 'home';$info.Environment['HOME']=Join-Path $output 'home'
 foreach($key in @('TEMP','TMP','TMPDIR')){$info.Environment[$key]=Join-Path $output 'temp'}
 foreach($key in @('LC_ALL','LC_CTYPE','LANG')){$info.Environment[$key]='C'}
 $info.Environment['SOURCE_DATE_EPOCH']='1000000000'
 # Deliberately invalid Windows ZIP defaults must not leak into the required
 # IPA recipe; a successful real build proves that it clears both variables.
 $info.Environment['ZIPOPT']='-y';$info.Environment['ZIP']='-y'
 $command=[ordered]@{schema=1;executable=$Executable;executableSHA256=(Get-FileHash -LiteralPath $Executable).Hash;arguments=$Arguments;workingDirectory=$directory;clearedEnvironment=$cleared;sourceDateEpoch='1000000000';zipopt='-y';zip='-y';expectedFailure=[bool]$ExpectFailure;recordedBeforeStart=$true}
 Write-IpaJSON (Join-Path $folder 'command-before-start.json') $command
 $stdout=Join-Path $folder 'stdout.log';$stderr=Join-Path $folder 'stderr.log'
 $out=[IO.File]::Open($stdout,[IO.FileMode]::CreateNew);$err=[IO.File]::Open($stderr,[IO.FileMode]::CreateNew)
 $process=[Diagnostics.Process]::new();$process.StartInfo=$info
 $started=$false;$code=$null;$outTask=$null;$errTask=$null;$processFailure=$null
 $watch=[Diagnostics.Stopwatch]::StartNew()
 try{
  $started=$process.Start();if(-not $started){throw 'IPA process did not start.'}
  $outTask=$process.StandardOutput.BaseStream.CopyToAsync($out);$errTask=$process.StandardError.BaseStream.CopyToAsync($err)
  while(-not $process.WaitForExit(100)){if($watch.Elapsed.TotalSeconds -gt 300){throw 'Owned IPA process exceeded 300 seconds.'}}
  $process.WaitForExit();$code=$process.ExitCode
 }catch{$processFailure=$_.Exception.Message}
 finally{
  $watch.Stop()
  try{
   if($started){
    if(-not $process.HasExited){$process.Kill($true)}
    $process.WaitForExit();if($null -eq $code){$code=$process.ExitCode}
    if($outTask){$outTask.GetAwaiter().GetResult()|Out-Null};if($errTask){$errTask.GetAwaiter().GetResult()|Out-Null}
   }
  }finally{$out.Dispose();$err.Dispose();$process.Dispose()}
 }
 $row=[pscustomobject]@{name=$Name;exitCode=$code;milliseconds=$watch.Elapsed.TotalMilliseconds;processFailure=$processFailure;stdout=$stdout;stderr=$stderr;stdoutSHA256=(Get-FileHash -LiteralPath $stdout).Hash;stderrSHA256=(Get-FileHash -LiteralPath $stderr).Hash;expectedFailure=[bool]$ExpectFailure}
 Write-IpaJSON (Join-Path $folder 'sample.json') $row;$checks.Add($row)
 Assert-Ipa ($null -eq $processFailure) ('IPA process failed to complete: '+$processFailure)
 if($ExpectFailure){Assert-Ipa ($code -ne 0) ('IPA failure was masked by a successful exit: '+$Name)}else{Assert-Ipa ($code -eq 0) ('IPA process '+$Name+' failed ('+$code+'). Raw logs: '+$folder)}
 Write-Host ('['+$Name+'] exit='+$code)
 return $row
}
function Get-IpaPlist([byte[]]$Bytes){
 # Read the actual packaged binary plist's offset table and object references.
 # No external Python, macOS plutil or regex over binary data is needed.
 Assert-Ipa ($Bytes.Length -ge 40 -and [Text.Encoding]::ASCII.GetString($Bytes,0,8) -ceq 'bplist00') 'IPA Info.plist is not a binary plist.'
 function Read-PlistUInt([long]$Offset,[int]$Width){
  Assert-Ipa ($Width -in @(1,2,4,8) -and $Offset -ge 0 -and $Offset+$Width -le $Bytes.LongLength) 'Invalid binary plist integer bounds.'
  [ulong]$value=0
  for($i=0;$i -lt $Width;$i++){Assert-Ipa ($value -le ([ulong]::MaxValue -shr 8)) 'Binary plist integer overflow.';$value=($value -shl 8) -bor $Bytes[$Offset+$i]}
  return $value
 }
 $trailer=$Bytes.Length-32;$offsetWidth=[int]$Bytes[$trailer+6];$referenceWidth=[int]$Bytes[$trailer+7]
 $objectCount=Read-PlistUInt ($trailer+8) 8;$top=Read-PlistUInt ($trailer+16) 8;$offsetTable=Read-PlistUInt ($trailer+24) 8
 Assert-Ipa ($objectCount -gt 0 -and $objectCount -lt 10000 -and $top -lt $objectCount -and $offsetTable -ge 8 -and $offsetTable+$objectCount*$offsetWidth -le $trailer) 'Invalid binary plist object table.'
 function Read-PlistObject([ulong]$Reference,[int]$Depth){
  Assert-Ipa ($Reference -lt $objectCount -and $Depth -lt 32) 'Invalid or cyclic binary plist object reference.'
  $offset=Read-PlistUInt ($offsetTable+$Reference*$offsetWidth) $offsetWidth
  Assert-Ipa ($offset -ge 8 -and $offset -lt $offsetTable) 'Invalid binary plist object offset.'
  $marker=$Bytes[$offset];$kind=$marker -shr 4;[ulong]$length=$marker -band 15;$cursor=$offset+1
  if($kind -in @(5,6,10,13) -and $length -eq 15){
   $lengthMarker=$Bytes[$cursor];$cursor++
   Assert-Ipa (($lengthMarker -shr 4) -eq 1 -and ($lengthMarker -band 15) -le 3) 'Invalid binary plist extended length.'
   $width=1 -shl ($lengthMarker -band 15);$length=Read-PlistUInt $cursor $width;$cursor+=$width
  }
  switch($kind){
   0 {if($marker -eq 8){return $false};if($marker -eq 9){return $true};throw 'Unexpected null binary plist object.'}
   1 {Assert-Ipa ($length -le 3) 'Unsupported plist integer width.';return Read-PlistUInt $cursor (1 -shl [int]$length)}
   5 {Assert-Ipa ($cursor+$length -le $offsetTable) 'Invalid plist string bounds.';return [Text.Encoding]::ASCII.GetString($Bytes,[int]$cursor,[int]$length)}
   6 {Assert-Ipa ($cursor+2*$length -le $offsetTable) 'Invalid plist Unicode bounds.';return [Text.Encoding]::BigEndianUnicode.GetString($Bytes,[int]$cursor,[int](2*$length))}
   10 {
    Assert-Ipa ($cursor+$length*$referenceWidth -le $offsetTable) 'Invalid plist array bounds.'
    $items=@(for([ulong]$i=0;$i -lt $length;$i++){Read-PlistObject (Read-PlistUInt ($cursor+$i*$referenceWidth) $referenceWidth) ($Depth+1)})
    return ,$items
   }
   13 {
    Assert-Ipa ($cursor+2*$length*$referenceWidth -le $offsetTable) 'Invalid plist dictionary bounds.'
    $dictionary=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    for([ulong]$i=0;$i -lt $length;$i++){
     $key=Read-PlistObject (Read-PlistUInt ($cursor+$i*$referenceWidth) $referenceWidth) ($Depth+1)
     $value=Read-PlistObject (Read-PlistUInt ($cursor+($length+$i)*$referenceWidth) $referenceWidth) ($Depth+1)
     Assert-Ipa ($key -is [string] -and -not $dictionary.ContainsKey($key)) 'Invalid or duplicate plist dictionary key.'
     $dictionary.Add($key,$value)
    }
    return ,$dictionary
   }
   default {throw ('Unexpected fixture plist object kind '+$kind)}
  }
 }
 return Read-PlistObject $top 0
}
function Assert-IpaArchive([string]$Archive,[string]$Label,[bool]$HasObsolete){
 $extract=Join-Path $output ($Label+'/extracted')
 New-Item -ItemType Directory -Path $extract -Force|Out-Null
 $archiveCopy=Join-Path $output ($Label+'/archive.ipa')
 Copy-Item -LiteralPath $Archive -Destination $archiveCopy
 $archiveBytes=[IO.File]::ReadAllBytes($Archive)
 Assert-Ipa ($archiveBytes.Length -ge 4 -and [BitConverter]::ToUInt32($archiveBytes,0) -eq 0x04034b50) 'IPA is not a real ZIP file (a Debian archive or placeholder is not accepted).'
 $stream=[IO.Compression.ZipFile]::OpenRead($Archive)
 $entries=[Collections.Generic.List[object]]::new();$names=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
 try{
  foreach($entry in $stream.Entries){
   $name=$entry.FullName
   Assert-Ipa ($names.Add($name)) ('Duplicate IPA entry: '+$name)
   Assert-Ipa ($name.StartsWith('Payload/',[StringComparison]::Ordinal) -and -not $name.Contains('\') -and -not @($name.Split('/')|Where-Object {$_ -eq '..' -or $_ -eq '.'}).Count) ('Unsafe or unexpected IPA path: '+$name)
   Assert-Ipa ($name -notlike 'Payload/Payload/*' -and $name -notlike 'Payload/Applications/*' -and $name -notlike '*.deb') ('Nested payload or Debian content in IPA: '+$name)
   $destination=[IO.Path]::GetFullPath((Join-Path $extract $name))
   Assert-Ipa ($destination.StartsWith($extract+'\',[StringComparison]::OrdinalIgnoreCase)) 'IPA entry escapes the owned extraction directory.'
   if($name.EndsWith('/')){New-Item -ItemType Directory -Path $destination -Force|Out-Null}
   else{
    New-Item -ItemType Directory -Path (Split-Path $destination -Parent) -Force|Out-Null
    [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$destination,$false)
   }
   $entries.Add([pscustomobject]@{name=$name;bytes=$entry.Length;compressedBytes=$entry.CompressedLength;externalAttributes=$entry.ExternalAttributes})
  }
 }finally{$stream.Dispose()}
 $actual=@(Get-IpaTree $extract)
 $expected=@(Get-IpaTree (Join-Path $directory '.theos/_/Payload')|ForEach-Object{[pscustomobject]@{path=('Payload/'+$_.path);bytes=$_.bytes;sha256=$_.sha256}})
 Assert-IpaTree $expected $actual 'ZIP entries versus the complete staged Payload'
 $app='Payload/NativeHelloApp.app/'
 foreach($leaf in @('NativeHelloApp','Info.plist','marker.txt','.hidden-ipa-proof.txt')){Assert-Ipa ($names.Contains($app+$leaf)) ('IPA misses application file: '+$leaf)}
 Assert-Ipa ($names.Contains($app+'obsolete-ipa-proof.txt') -eq $HasObsolete) 'IPA stale-resource state differs.'
 Assert-Ipa (-not $names.Contains($app+'archive-stale.txt') -and -not $names.Contains('Payload/stale-payload.txt')) 'Repack retained stale ZIP or Payload content.'
 $appRoot=Join-Path $extract $app
 $plist=Get-IpaPlist ([IO.File]::ReadAllBytes((Join-Path $appRoot 'Info.plist')))
 foreach($pair in @(@('CFBundleIdentifier','dev.theosmake.nativehelloapp'),@('CFBundleExecutable','NativeHelloApp'),@('CFBundlePackageType','APPL'),@('MinimumOSVersion','14.0'))){Assert-Ipa ($plist[$pair[0]] -ceq $pair[1]) ('Packaged plist identity differs: '+$pair[0])}
 Assert-Ipa ($plist['LSRequiresIPhoneOS'] -eq $true) 'Packaged Info.plist does not require iPhoneOS.'
 $machoRow=Invoke-IpaProcess ($Label+'-macho') $helper @('inspect-macho',(Join-Path $appRoot 'NativeHelloApp'))
 $inspection=[IO.File]::ReadAllText($machoRow.stdout)|ConvertFrom-Json
 $expectedArchs=@($Architectures -split ' ')
 Assert-Ipa (@($inspection.architectures).Count -eq $expectedArchs.Count) 'IPA executable architecture count differs.'
 Assert-Ipa ((@($inspection.architectures.architecture|Sort-Object) -join ' ') -ceq (@($expectedArchs|Sort-Object) -join ' ')) 'IPA executable slice names differ.'
 foreach($arch in $inspection.architectures){
  Assert-Ipa ($arch.cpu -ceq 'CpuArm64' -and $arch.platform -eq 2 -and $arch.type -ceq 'Exec' -and $arch.signed -eq $true -and $arch.signature.pageHashesValid -eq $true) 'IPA executable lacks a valid signed iOS slice.'
  if($arch.architecture -ceq 'arm64e'){
   Assert-Ipa ($arch.subtype -eq 2147483650 -and $arch.pointerAuthentication.versioned -and $arch.pointerAuthentication.abiVersion -eq 0 -and @($arch.chainedFixups.pointerFormats).Count -eq 1 -and $arch.chainedFixups.pointerFormats[0] -eq 1) 'IPA arm64e ABI or iOS14 chained pointer format differs.'
  }else{Assert-Ipa ($arch.subtype -eq 0) 'IPA arm64 subtype differs.'}
 }
 Write-IpaJSON (Join-Path $output ($Label+'/zip-entries.json')) $entries.ToArray()
 Write-IpaJSON (Join-Path $output ($Label+'/contents.json')) $actual
 return [pscustomobject]@{archive=$archiveCopy;sha256=(Get-FileHash -LiteralPath $Archive).Hash;entries=$entries.ToArray();plist=$plist;machO=$inspection;completePayloadBytesMatch=$true;hiddenResourceIncluded=$true;obsoleteResourceIncluded=$HasObsolete}
}
$runtimeBefore=@(Get-IpaTree $runtime -RuntimeTree);$fixtureBefore=@(Get-IpaTree $fixture)
Write-IpaJSON (Join-Path $output 'runtime-before.json') $runtimeBefore
Write-IpaJSON (Join-Path $output 'fixture-before.json') $fixtureBefore
$directory=Join-Path $output 'project'
try{
 foreach($folder in @($directory,(Join-Path $output 'home'),(Join-Path $output 'temp'),(Join-Path $output 'exported-frameworks'))){New-Item -ItemType Directory -Path $folder|Out-Null}
 foreach($name in @('config','cache','data','state')){New-Item -ItemType Directory -Path (Join-Path $output ('home/'+$name))|Out-Null}
 & robocopy.exe $fixture $directory /E /XD .theos packages /NFL /NDL /NJH /NJS /NP|Out-Null
 Assert-Ipa ($LASTEXITCODE -lt 8) 'Could not copy the application fixture.'
 [IO.File]::WriteAllText((Join-Path $directory 'Resources/obsolete-ipa-proof.txt'),'Must disappear from the second IPA.',$utf8)
 $hidden=Join-Path $directory 'Resources/.hidden-ipa-proof.txt'
 [IO.File]::WriteAllText($hidden,'A real Windows hidden resource must be preserved.',$utf8)
 [IO.File]::SetAttributes($hidden,([IO.File]::GetAttributes($hidden) -bor [IO.FileAttributes]::Hidden))
 $common=@(('ARCHS='+$Architectures),'PACKAGE_FORMAT=ipa','FINALPACKAGE=1','PACKAGE_VERSION=1.0.0','THEOS_PACKAGE_SCHEME=','COLOR=0',('-j'+$Jobs),('HOME='+(Join-Path $output 'home').Replace('\','/')),('TMPDIR='+(Join-Path $output 'temp').Replace('\','/')),('THEOS_LIBRARY_PATH='+(Join-Path $output 'exported-frameworks').Replace('\','/')))
 foreach($pair in @(@('XDG_CONFIG_HOME','config'),@('XDG_CACHE_HOME','cache'),@('XDG_DATA_HOME','data'),@('XDG_STATE_HOME','state'))){$common+=($pair[0]+'='+(Join-Path $output ('home/'+$pair[1])).Replace('\','/'))}
 Write-IpaJSON (Join-Path $output 'configuration.json') ([ordered]@{schema=1;runtime=$runtime;fixture=$fixture;make=$make;arguments=$common;jobs=$Jobs;testProgram=$PSCommandPath;testProgramSHA256=(Get-FileHash -LiteralPath $PSCommandPath).Hash;zipSHA256=(Get-FileHash -LiteralPath $zip).Hash;scope='Host-side real application.mk IPA compile/link/sign/package and stale/failure behavior, not device install, provisioning, POSIX symlinks, executable permission equivalence or speed.'})
 $preflight=Invoke-IpaProcess 'ipa-recipe-preflight' $make (@('-n','internal-package')+$common)
 $preflightText=[IO.File]::ReadAllText($preflight.stdout)
 Assert-Ipa ($preflightText.Contains('ZIPOPT= ZIP= zip -qrS9 ') -and -not $preflightText.Contains('dpkg-deb')) 'Selected package format did not resolve to the real native IPA recipe.'
 $null=Invoke-IpaProcess 'application-package' $make (@('package')+$common)
 $packages=@(Get-ChildItem -LiteralPath (Join-Path $directory 'packages') -File -Force)
 Assert-Ipa ($packages.Count -eq 1 -and $packages[0].Name -ceq 'dev.theosmake.nativehelloapp_1.0.0.ipa') 'Expected exactly the upstream-named IPA and no Debian package or stub.'
 $archive=$packages[0].FullName
 $first=Assert-IpaArchive $archive 'first' $true
 $obsolete=Join-Path $directory '.theos/_/Applications/NativeHelloApp.app/obsolete-ipa-proof.txt'
 Assert-Ipa (Test-Path -LiteralPath $obsolete -PathType Leaf) 'First package did not stage the obsolete resource.'
 Remove-Item -LiteralPath $obsolete -Force
 Remove-Item -LiteralPath (Join-Path $directory 'Resources/obsolete-ipa-proof.txt') -Force
 $stagedHidden=Join-Path $directory '.theos/_/Applications/NativeHelloApp.app/.hidden-ipa-proof.txt'
 [IO.File]::SetAttributes($stagedHidden,([IO.File]::GetAttributes($stagedHidden) -bor [IO.FileAttributes]::Hidden))
 [IO.File]::WriteAllText((Join-Path $directory '.theos/_/Payload/stale-payload.txt'),'Old staged Payload must not survive.',$utf8)
 $mutate=[IO.Compression.ZipFile]::Open($archive,[IO.Compression.ZipArchiveMode]::Update)
 try{
  $entry=$mutate.CreateEntry('Payload/NativeHelloApp.app/archive-stale.txt')
  $writer=[IO.StreamWriter]::new($entry.Open(),$utf8)
  try{$writer.Write('A stale archive-only entry must disappear.')}finally{$writer.Dispose()}
 }finally{$mutate.Dispose()}
 $null=Invoke-IpaProcess 'repackage-same-stage' $make (@('internal-package')+$common)
 $second=Assert-IpaArchive $archive 'second' $false
 Assert-Ipa (@(Get-ChildItem -LiteralPath (Join-Path $directory 'packages') -File -Force).Count -eq 1) 'Repack left an extra final/temporary package.'
 $validHash=(Get-FileHash -LiteralPath $archive).Hash
 $missingArchive=Join-Path $output 'nonexistent-output-parent/failure.ipa'
 Assert-Ipa (-not(Test-Path -LiteralPath (Split-Path $missingArchive -Parent))) 'ZIP failure probe needs an absent parent.'
 $null=Invoke-IpaProcess 'zip-write-failure' $make (@('internal-package')+$common+('_THEOS_IPA_PACKAGE_FILENAME='+$missingArchive.Replace('\','/'))) -ExpectFailure
 Assert-Ipa (-not(Test-Path -LiteralPath $missingArchive) -and -not(Test-Path -LiteralPath ($missingArchive+'.theosmake-tmp.ipa'))) 'Failed ZIP creation left a package or temporary artifact.'
 Assert-Ipa ((Get-FileHash -LiteralPath $archive).Hash -ceq $validHash) 'Failed ZIP creation changed the previous valid IPA.'
 Assert-Ipa (@(Get-ChildItem -LiteralPath $directory -Recurse -File -Force -Filter '*.deb').Count -eq 0) 'IPA path unexpectedly produced a Debian package.'
}catch{$failure=$_}
finally{
 try{
  $runtimeAfter=@(Get-IpaTree $runtime -RuntimeTree);$fixtureAfter=@(Get-IpaTree $fixture)
  Write-IpaJSON (Join-Path $output 'runtime-after.json') $runtimeAfter
  Write-IpaJSON (Join-Path $output 'fixture-after.json') $fixtureAfter
  Assert-IpaTree $runtimeBefore $runtimeAfter 'Runtime static tree'
  Assert-IpaTree $fixtureBefore $fixtureAfter 'Original application fixture'
 }catch{$guardFailure=$_.Exception.Message}
 Write-IpaJSON (Join-Path $output 'results.json') ([ordered]@{schema=1;status=$(if($failure -or $guardFailure){'failed'}else{'passed'});recordedUtc=[DateTime]::UtcNow.ToString('o');runtime=$runtime;first=$first;second=$second;checks=$checks.ToArray();zipFailurePropagated=(@($checks|Where-Object {$_.name -ceq 'zip-write-failure' -and $_.exitCode -ne 0 -and $null -eq $_.processFailure}).Count -eq 1);runtimeAndOriginalFixtureUnchanged=($null -eq $guardFailure);failure=$(if($failure){$failure.Exception.Message}else{$null});guardFailure=$guardFailure;deviceInstallationTested=$false;nativeSymlinkStorageTested=$false})
}
if($failure){throw $failure}
if($guardFailure){throw $guardFailure}
Write-Host ('IPA package proof passed. Evidence: '+$output)
