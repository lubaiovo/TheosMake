[CmdletBinding()]
param(
 [string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'),
 [string]$OutputDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) ('.work/compatibility-'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))),
 [ValidateRange(1,64)][int]$Jobs=4,
 [ValidateSet('application','bundle','framework')][string[]]$Kinds=@('application','bundle','framework'),
 [switch]$IncludeRootless
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$project=Split-Path $PSScriptRoot -Parent
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if(Test-Path -LiteralPath $output){throw 'Choose a new compatibility output directory; existing evidence is never overwritten.'}
if($output -eq [IO.Path]::GetPathRoot($output).TrimEnd('\') -or $output -eq $runtime -or $output.StartsWith($runtime+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Compatibility output must be outside the runtime and must not be a drive root.'}
if(@($Kinds|Select-Object -Unique).Count -ne $Kinds.Count){throw 'Duplicate compatibility kinds are not allowed.'}
$make=Join-Path $runtime 'shims/make.exe'
$helper=Join-Path $runtime 'shims/theosmake.exe'
foreach($path in @($make,$helper,(Join-Path $runtime 'theos/makefiles/common.mk'))){if(-not(Test-Path -LiteralPath $path)){throw "Missing compatibility input: $path"}}
New-Item -ItemType Directory -Path $output | Out-Null
$utf8=[Text.UTF8Encoding]::new($false)
$checks=[Collections.Generic.List[object]]::new()
$caseResults=[Collections.Generic.List[object]]::new()
$failure=$null
$runtimeGuardFailure=$null
function Write-CompatJSON([string]$Path,$Value){
 $bytes=$utf8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 25))
 $stream=[IO.File]::Open($Path,[IO.FileMode]::CreateNew)
 try{$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
}
function Assert-Compat([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message}}
function Forward-Compat([string]$Path){$Path.Replace('\','/')}
function Get-CompatTree([string]$Root,[switch]$RuntimeTree){
 @(Get-ChildItem -LiteralPath $Root -File -Recurse -Force | Sort-Object FullName | ForEach-Object {
  $relative=[IO.Path]::GetRelativePath($Root,$_.FullName).Replace('\','/')
  if(-not $RuntimeTree -or ($relative -notlike 'home/*' -and $relative -notlike 'tmp/*' -and $relative -notlike 'theos/.theos/*')){
   [pscustomobject]@{path=$relative;bytes=$_.Length;sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}
  }
 })
}
function Assert-CompatTree($Before,$After,[string]$Label){
 Assert-Compat ($Before.Count -eq $After.Count) ($Label+' file count changed; new or missing files are not allowed.')
 for($index=0;$index -lt $Before.Count;$index++){
  Assert-Compat ($Before[$index].path -ceq $After[$index].path -and $Before[$index].bytes -eq $After[$index].bytes -and $Before[$index].sha256 -ceq $After[$index].sha256) ($Label+' input changed: '+$Before[$index].path)
 }
}
function Invoke-CompatProcess([string]$Name,[string]$WorkingDirectory,[string]$Executable,[string[]]$Arguments,[string]$PrivateRoot){
 $folder=Join-Path $output ('logs/'+$Name)
 if(Test-Path -LiteralPath $folder){throw 'Existing compatibility process evidence refused.'}
 New-Item -ItemType Directory -Path $folder | Out-Null
 $info=[Diagnostics.ProcessStartInfo]::new()
 $info.FileName=$Executable;$info.WorkingDirectory=$WorkingDirectory
 $info.UseShellExecute=$false;$info.CreateNoWindow=$true
 $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
 foreach($argument in $Arguments){$info.ArgumentList.Add($argument)}
 $cleared=@(foreach($key in @($info.Environment.Keys)){
  if($key -like 'THEOS*' -or $key -like 'TARGET_*' -or $key -like 'ADDITIONAL_*' -or $key -in @('MAKEFLAGS','MFLAGS','GNUMAKEFLAGS','MAKEOVERRIDES','MAKELEVEL','CC','CXX','CFLAGS','CXXFLAGS','CPPFLAGS','LDFLAGS','OPTFLAG','DEBUGFLAG','SDKROOT','CPATH','C_INCLUDE_PATH','CPLUS_INCLUDE_PATH','OBJC_INCLUDE_PATH','LIBRARY_PATH','CCC_OVERRIDE_OPTIONS','CLANG_CONFIG_FILE_SYSTEM_DIR','CLANG_CONFIG_FILE_USER_DIR','CL','_CL_','LINK','_LINK_','SOURCE_DATE_EPOCH')){
   $info.Environment.Remove($key)|Out-Null;$key
  }
 })
 $info.Environment['USERPROFILE']=Join-Path $PrivateRoot 'home'
 $info.Environment['HOME']=Join-Path $PrivateRoot 'home'
 foreach($key in @('TEMP','TMP','TMPDIR')){$info.Environment[$key]=Join-Path $PrivateRoot 'temp'}
 foreach($key in @('LC_ALL','LC_CTYPE','LANG')){$info.Environment[$key]='C'}
 $info.Environment['SOURCE_DATE_EPOCH']='1000000000'
 $command=[ordered]@{schema=1;name=$Name;workingDirectory=$WorkingDirectory;executable=$Executable;executableSHA256=(Get-FileHash -LiteralPath $Executable).Hash;arguments=$Arguments;clearedEnvironment=$cleared;sourceDateEpoch='1000000000';userProfile=$info.Environment['USERPROFILE'];temporaryDirectory=$info.Environment['TEMP'];recordedBeforeStart=$true}
 Write-CompatJSON (Join-Path $folder 'command-before-start.json') $command
 $stdout=Join-Path $folder 'stdout.log';$stderr=Join-Path $folder 'stderr.log'
 $out=[IO.File]::Open($stdout,[IO.FileMode]::CreateNew);$err=[IO.File]::Open($stderr,[IO.FileMode]::CreateNew)
 $process=[Diagnostics.Process]::new();$process.StartInfo=$info
 $started=$false;$outTask=$null;$errTask=$null;$code=$null;$processFailure=$null;$timedOut=$false
 $watch=[Diagnostics.Stopwatch]::new()
 try{
  $watch.Start();$started=$process.Start()
  if(-not $started){throw 'Owned compatibility process did not start.'}
  $outTask=$process.StandardOutput.BaseStream.CopyToAsync($out)
  $errTask=$process.StandardError.BaseStream.CopyToAsync($err)
  while(-not $process.WaitForExit(100)){if($watch.Elapsed.TotalSeconds -gt 300){$timedOut=$true;throw 'Owned compatibility process exceeded 300 seconds.'}}
  $process.WaitForExit();$code=$process.ExitCode;$watch.Stop()
 }catch{$processFailure=$_.Exception.Message}
 finally{
  $watch.Stop()
  try{
   if($started){
    if(-not $process.HasExited){$process.Kill($true)}
    $process.WaitForExit()
    if($null -eq $code){$code=$process.ExitCode}
    if($outTask){$outTask.GetAwaiter().GetResult()|Out-Null}
    if($errTask){$errTask.GetAwaiter().GetResult()|Out-Null}
   }
  }finally{$out.Dispose();$err.Dispose();$process.Dispose()}
 }
 $row=[pscustomobject]@{schema=1;name=$Name;command=$command;exitCode=$code;milliseconds=$watch.Elapsed.TotalMilliseconds;timedOut=$timedOut;failure=$processFailure;stdout=$stdout;stderr=$stderr;stdoutSHA256=(Get-FileHash -LiteralPath $stdout).Hash;stderrSHA256=(Get-FileHash -LiteralPath $stderr).Hash}
 Write-CompatJSON (Join-Path $folder 'sample.json') $row
 $checks.Add($row)
 if($code -ne 0 -or $timedOut -or $processFailure){throw "Compatibility process $Name failed ($code). Raw logs: $folder"}
 Write-Host "[$Name] exit=$code"
 return $row
}
function Get-CompatObjects([string]$Directory){
 @(Get-ChildItem -LiteralPath (Join-Path $Directory '.theos/obj') -Filter '*.o' -File -Recurse | Sort-Object FullName | ForEach-Object {
  [pscustomobject]@{path=$_.FullName;bytes=$_.Length;sha256=(Get-FileHash -LiteralPath $_.FullName).Hash;lastWriteTimeUtcTicks=$_.LastWriteTimeUtc.Ticks}
 })
}
function Read-CompatOutput($Row){[IO.File]::ReadAllText($Row.stdout,[Text.Encoding]::UTF8)}
function Assert-CompatMachO($Row,[string]$ExpectedType){
 $inspection=Read-CompatOutput $Row | ConvertFrom-Json
 Assert-Compat (@($inspection.architectures).Count -eq 1) 'Expected one arm64 Mach-O architecture.'
 $arch=$inspection.architectures[0]
 Assert-Compat ($arch.cpu -ceq 'CpuArm64' -and $arch.platform -eq 2 -and $arch.type -ceq $ExpectedType -and $arch.signed -eq $true) 'Mach-O architecture/platform/type/signature differs.'
 Assert-Compat ($arch.minimumOS -ceq '14.0.0' -and $arch.signature.pageHashesValid -eq $true) 'Mach-O deployment version or signature pages differ.'
 return $inspection
}
$specifications=@{
 application=[pscustomobject]@{fixture='hello-application';name='NativeHelloApp';bundle='NativeHelloApp.app';install='/Applications/NativeHelloApp.app';type='Exec';package='dev.theosmake.nativehelloapp';source='main.m';header=$null}
 bundle=[pscustomobject]@{fixture='hello-bundle';name='NativeHelloBundle';bundle='NativeHelloBundle.bundle';install='/Library/Application Support/TheosMake/NativeHelloBundle.bundle';type='Dylib';package='dev.theosmake.nativehellobundle';source='NativeHelloBundle.m';header=$null}
 framework=[pscustomobject]@{fixture='hello-framework';name='NativeHelloFramework';bundle='NativeHelloFramework.framework';install='/Library/Frameworks/NativeHelloFramework.framework';type='Dylib';package='dev.theosmake.nativehelloframework';source='NativeHelloFramework.m';header='Headers/NativeHelloFramework.h'}
}
$fixtureInputs=@(foreach($kind in $Kinds){$fixtureRoot=Join-Path $project ('examples/'+$specifications[$kind].fixture);foreach($row in Get-CompatTree $fixtureRoot){[pscustomobject]@{root=$fixtureRoot;path=$row.path;bytes=$row.bytes;sha256=$row.sha256}}})
$runtimeBefore=@(Get-CompatTree $runtime -RuntimeTree)
Write-CompatJSON (Join-Path $output 'runtime-before.json') $runtimeBefore
Write-CompatJSON (Join-Path $output 'fixture-inputs-before.json') $fixtureInputs
Write-CompatJSON (Join-Path $output 'configuration.json') ([ordered]@{schema=1;scope='Standard Theos application/bundle/framework compile/link/sign/package/noop/header-dependency compatibility, not device execution or a performance benchmark.';runtime=$runtime;output=$output;jobs=$Jobs;kinds=$Kinds;includeRootless=[bool]$IncludeRootless;testProgram=$PSCommandPath;testProgramSHA256=(Get-FileHash -LiteralPath $PSCommandPath).Hash;runtimeGuardExcludes=@('home/*','tmp/*','theos/.theos/*');homeAndLibraryPolicy='All make calls use command-line HOME/TMPDIR/XDG*/THEOS_LIBRARY_PATH assignments, to override launcher environment and upstream unconditional assignments. Runtime static tree is verified afterward.'})
try{
 foreach($kind in $Kinds){
  $spec=$specifications[$kind]
  $schemes=@('rootful');if($IncludeRootless){$schemes+='rootless'}
  foreach($scheme in $schemes){
   $caseName=$kind+'-'+$scheme
   $caseRoot=Join-Path $output $caseName
   $directory=Join-Path $caseRoot 'project'
   foreach($folder in @($directory,(Join-Path $caseRoot 'home'),(Join-Path $caseRoot 'temp'),(Join-Path $caseRoot 'exported-frameworks'))){New-Item -ItemType Directory -Path $folder | Out-Null}
   foreach($folder in @('config','cache','data','state')){New-Item -ItemType Directory -Path (Join-Path $caseRoot ('home/'+$folder)) | Out-Null}
   & robocopy.exe (Join-Path $project ('examples/'+$spec.fixture)) $directory /E /XD .theos packages /NFL /NDL /NJH /NJS /NP | Out-Null
   Assert-Compat ($LASTEXITCODE -lt 8) ('Could not copy '+$spec.fixture)
   $library=Forward-Compat (Join-Path $caseRoot 'exported-frameworks')
   $common=@('FINALPACKAGE=1','COLOR=0',('-j'+$Jobs),('HOME='+(Forward-Compat (Join-Path $caseRoot 'home'))),('TMPDIR='+(Forward-Compat (Join-Path $caseRoot 'temp'))),('THEOS_LIBRARY_PATH='+$library))
   foreach($pair in @(@('XDG_CONFIG_HOME','config'),@('XDG_CACHE_HOME','cache'),@('XDG_DATA_HOME','data'),@('XDG_STATE_HOME','state'))){$common+=($pair[0]+'='+(Forward-Compat (Join-Path $caseRoot ('home/'+$pair[1]))))}
   $common+=('THEOS_PACKAGE_SCHEME='+$(if($scheme -eq 'rootless'){'rootless'}else{''}))
   $null=Invoke-CompatProcess ($caseName+'-build') $directory $make $common $caseRoot
   $binary=Join-Path $directory ('.theos/obj/'+$spec.bundle+'/'+$spec.name)
   Assert-Compat (Test-Path -LiteralPath $binary -PathType Leaf) ('Expected built bundle executable: '+$binary)
   $machoRow=Invoke-CompatProcess ($caseName+'-built-macho') $directory $helper @('inspect-macho',$binary) $caseRoot
   $builtInspection=Assert-CompatMachO $machoRow $spec.type
   $null=Invoke-CompatProcess ($caseName+'-package') $directory $make (@('package')+$common) $caseRoot
   $prefix=if($scheme -eq 'rootless'){'/var/jb'}else{''}
   $installed=$prefix+$spec.install
   $stagedRoot=Join-Path $directory ('.theos/_'+$installed)
   foreach($leaf in @($spec.name,'Info.plist','marker.txt')){Assert-Compat (Test-Path -LiteralPath (Join-Path $stagedRoot $leaf) -PathType Leaf) ('Missing staged '+$caseName+' file: '+$leaf)}
   Assert-Compat ((Get-FileHash -LiteralPath (Join-Path $stagedRoot 'marker.txt')).Hash -ceq (Get-FileHash -LiteralPath (Join-Path $directory 'Resources/marker.txt')).Hash) 'Staged resource bytes differ.'
   $plist=[IO.File]::ReadAllBytes((Join-Path $stagedRoot 'Info.plist'))
   Assert-Compat ($plist.Length -ge 8 -and [Text.Encoding]::ASCII.GetString($plist,0,8) -ceq 'bplist00') 'Final package Info.plist is not binary.'
   $stagedMachoRow=Invoke-CompatProcess ($caseName+'-staged-macho') $directory $helper @('inspect-macho',(Join-Path $stagedRoot $spec.name)) $caseRoot
   $stagedInspection=Assert-CompatMachO $stagedMachoRow $spec.type
   $packages=@(Get-ChildItem -LiteralPath (Join-Path $directory 'packages') -Filter '*.deb' -File)
   Assert-Compat ($packages.Count -eq 1) 'Expected one real Debian package.'
   $debRow=Invoke-CompatProcess ($caseName+'-deb') $directory $helper @('inspect-deb',$packages[0].FullName) $caseRoot
   $deb=Read-CompatOutput $debRow | ConvertFrom-Json
   Assert-Compat (($deb.members -join ',') -ceq 'debian-binary,control.tar.gz,data.tar.gz' -and $deb.control.package -ceq $spec.package) 'Debian package structure or package identity differs.'
   $entries=@($deb.entries.'data.tar.gz')
   Assert-Compat (@($entries|Where-Object {$_.uid -ne 0 -or $_.gid -ne 0}).Count -eq 0) 'Package entries are not root-owned.'
   foreach($leaf in @($spec.name,'Info.plist','marker.txt')){
    $entryName='.'+$installed+'/'+$leaf
    Assert-Compat (@($entries|Where-Object {$_.name -ceq $entryName}).Count -eq 1) ('Expected exactly one package entry: '+$entryName)
   }
   $binaryEntry=@($entries|Where-Object {$_.name -ceq ('.'+$installed+'/'+$spec.name)})[0]
   Assert-Compat ($binaryEntry.mode -ceq '0755') 'Packaged executable is not mode 0755.'
   if($spec.header){
    $headerEntry='.'+$installed+'/'+$spec.header
    Assert-Compat (@($entries|Where-Object {$_.name -ceq $headerEntry}).Count -eq 1) 'Framework public header is absent from package.'
    $exportedRoot=Join-Path $caseRoot 'exported-frameworks'
    if($scheme -eq 'rootless'){$exportedRoot=Join-Path $exportedRoot 'iphone/rootless'}
    $exportedRoot=Join-Path $exportedRoot $spec.bundle
    foreach($leaf in @($spec.name,'Info.plist','marker.txt',$spec.header)){Assert-Compat (Test-Path -LiteralPath (Join-Path $exportedRoot $leaf) -PathType Leaf) ('Missing private framework export: '+$leaf)}
    Assert-Compat ((Get-FileHash -LiteralPath (Join-Path $exportedRoot $spec.header)).Hash -ceq (Get-FileHash -LiteralPath (Join-Path $directory $spec.header)).Hash) 'Exported public header bytes differ.'
   }
   $objectsBefore=@(Get-CompatObjects $directory)
   Assert-Compat ($objectsBefore.Count -eq 1) 'Expected one fixture object file.'
   $noopRow=Invoke-CompatProcess ($caseName+'-noop') $directory $make $common $caseRoot
   $noopText=(Read-CompatOutput $noopRow)+[IO.File]::ReadAllText($noopRow.stderr,[Text.Encoding]::UTF8)
   Assert-Compat ($noopText -notmatch 'Compiling |Preprocessing |Linking |Signing ') 'No-op build recompiled, linked or signed.'
   $objectsAfter=@(Get-CompatObjects $directory)
   Assert-Compat ($objectsBefore.Count -eq $objectsAfter.Count) 'No-op object count changed.'
   for($i=0;$i -lt $objectsBefore.Count;$i++){Assert-Compat ($objectsBefore[$i].path -ceq $objectsAfter[$i].path -and $objectsBefore[$i].sha256 -ceq $objectsAfter[$i].sha256 -and $objectsBefore[$i].lastWriteTimeUtcTicks -eq $objectsAfter[$i].lastWriteTimeUtcTicks) 'No-op changed object contents or timestamps.'}
   $dependencyHeader=Join-Path $directory 'CompatConfig.h'
   [IO.File]::AppendAllText($dependencyHeader,"`n// Dependency rebuild verification in owned copy only.`n",$utf8)
   [IO.File]::SetLastWriteTimeUtc($dependencyHeader,[DateTime]::UtcNow.AddSeconds(2))
   $headerRow=Invoke-CompatProcess ($caseName+'-header-change') $directory $make $common $caseRoot
   [IO.File]::SetLastWriteTimeUtc($dependencyHeader,[DateTime]::UtcNow.AddSeconds(-1))
   $changedObjects=@(Get-CompatObjects $directory)
   Assert-Compat ($changedObjects.Count -eq 1 -and $changedObjects[0].lastWriteTimeUtcTicks -ne $objectsBefore[0].lastWriteTimeUtcTicks) 'Header dependency did not rebuild the object.'
   Assert-Compat ((Read-CompatOutput $headerRow) -match ('Compiling '+[regex]::Escape($spec.source))) 'Header dependency compiler stage was not observed.'
   $caseResults.Add([pscustomobject]@{kind=$kind;scheme=$scheme;status='passed';workingDirectory=$directory;standardInclude=$kind+'.mk';builtBinary=$binary;builtMachO=$builtInspection;stagedBinary=(Join-Path $stagedRoot $spec.name);stagedMachO=$stagedInspection;package=$packages[0].FullName;packageSHA256=(Get-FileHash -LiteralPath $packages[0].FullName).Hash;packageInstallDirectory=$installed;resourcesAndInfoPlist=$true;frameworkPublicHeaderAndPrivateExport=[bool]$spec.header;noopObjectUnchanged=$true;headerDependencyRebuild=$true;privateLibraryPath=$library})
  }
 }
}catch{$failure=$_}
finally{
 try{
  $runtimeAfter=@(Get-CompatTree $runtime -RuntimeTree)
  Write-CompatJSON (Join-Path $output 'runtime-after.json') $runtimeAfter
  Assert-CompatTree $runtimeBefore $runtimeAfter 'Runtime static tree'
  $fixtureAfter=@(foreach($kind in $Kinds){$fixtureRoot=Join-Path $project ('examples/'+$specifications[$kind].fixture);foreach($row in Get-CompatTree $fixtureRoot){[pscustomobject]@{root=$fixtureRoot;path=$row.path;bytes=$row.bytes;sha256=$row.sha256}}})
  Write-CompatJSON (Join-Path $output 'fixture-inputs-after.json') $fixtureAfter
  Assert-CompatTree $fixtureInputs $fixtureAfter 'Original fixture tree'
 }catch{$runtimeGuardFailure=$_.Exception.Message}
 $report=[ordered]@{schema=1;status=$(if($failure -or $runtimeGuardFailure){'failed'}else{'passed'});recordedUtc=[DateTime]::UtcNow.ToString('o');runtime=$runtime;cases=$caseResults.ToArray();checks=$checks.ToArray();failure=$(if($failure){$failure.Exception.Message}else{$null});runtimeOrFixtureGuardFailure=$runtimeGuardFailure;runtimeStaticTreeUnchanged=($null -eq $runtimeGuardFailure);scope='Windows-host application/bundle/framework compile/link/sign/package/noop/dependency compatibility. No device execution, App Store signing or speedup claim.'}
 Write-CompatJSON (Join-Path $output 'results.json') $report
}
if($failure){throw $failure}
if($runtimeGuardFailure){throw $runtimeGuardFailure}
Write-Host ('Compatibility passed: '+$output)
