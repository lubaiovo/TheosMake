[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
 [string]$OutputDirectory,
 [string]$FixtureProofDirectory
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
# Execute inside Invoke-CpuWindow.ps1. This script never changes a user project,
# installed runtime, source flags, or optimization/debug policy.
$sourceRoot=Split-Path $PSScriptRoot -Parent
$workspace=(Resolve-Path -LiteralPath (Join-Path $sourceRoot '../../..')).Path
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
if(-not $OutputDirectory){$OutputDirectory=Join-Path $workspace ('.work/cpu-v0.1.2/theos-ab-'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))}
if(-not $FixtureProofDirectory){$FixtureProofDirectory=Join-Path $workspace 'research/gpu-v0.2/integration/scev-flat-theos-proof/prepared-20261128-010941'}
$proof=(Resolve-Path -LiteralPath $FixtureProofDirectory).Path
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if(Test-Path -LiteralPath $output){throw 'A/B output already exists; choose a new directory.'}
if($runtime -match '[\s"'']' -or $output -match '[\s"'']' -or $output -eq [IO.Path]::GetPathRoot($output).TrimEnd('\') -or $output -eq $runtime -or $output.StartsWith($runtime+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Use a separate non-root A/B directory and native runtime paths without whitespace/quotes.'}
$make=Join-Path $runtime 'shims/make.exe'
$helper=Join-Path $runtime 'shims/theosmake.exe'
$cc=Join-Path $runtime 'toolchain/windows/iphone/bin/clang.exe'
$cxx=Join-Path $runtime 'toolchain/windows/iphone/bin/clang++.exe'
$markerPath=Join-Path $runtime '.theosmake-runtime.json'
$marker=Get-Content -Raw -LiteralPath $markerPath | ConvertFrom-Json
if($marker.version -cne '0.1.4-dev' -or $marker.cpuCompilerProfile -cne 'cpu-local-flat-eqcache-v1-arm64e-vptr' -or -not $marker.PSObject.Properties['cpuCompilerSHA256']){throw 'Require the completed pure CPU 0.1.2 candidate runtime.'}
$compilerSHA=[string]$marker.cpuCompilerSHA256
foreach($path in @($cc,$cxx)){if((Get-FileHash -LiteralPath $path).Hash -ine $compilerSHA){throw 'Candidate real Clang identities differ from its CPU marker.'}}
$historicalConfigPath=Join-Path $proof 'configuration.json'
$historicalResultsPath=Join-Path $proof 'results.json'
$historical=Get-Content -Raw -LiteralPath $historicalConfigPath | ConvertFrom-Json
$historicalResults=Get-Content -Raw -LiteralPath $historicalResultsPath | ConvertFrom-Json
$names=@('imconfig.h','imgui.cpp','imgui.h','imgui_demo.cpp','imgui_draw.cpp','imgui_impl_metal.h','imgui_impl_metal.mm','imgui_internal.h','imgui_tables.cpp','imgui_tools.h','imgui_widgets.cpp','imstb_rectpack.h','imstb_textedit.h','imstb_truetype.h')
$translationUnits=@('imgui.cpp','imgui_draw.cpp','imgui_tables.cpp','imgui_widgets.cpp','imgui_demo.cpp','imgui_impl_metal.mm')
if($historicalResults.status -cne 'passed' -or $historicalResults.allSixObjectsBitIdentical -ne $true -or @($historical.sources).Count -ne 14 -or (@($historical.sources.name|Sort-Object)-join ',') -cne (@($names|Sort-Object)-join ',') -or (@($historical.translationUnits)-join ',') -cne ($translationUnits-join ',')){throw 'Require the frozen passed fourteen-input/six-TU Theos proof.'}
$utf8=[Text.UTF8Encoding]::new($false,$true)
$project=Join-Path $output 'project'
$privateHome=Join-Path $output 'home'
$temp=Join-Path $output 'temp'
$privateLibrary=Join-Path $output 'private-lib'
$runID=[Guid]::NewGuid().ToString('N')
$samples=[Collections.Generic.List[object]]::new()
$processes=[Collections.Generic.List[object]]::new()
$protected=[Collections.Generic.List[object]]::new()
$failure=$null
$runtimeGuardFailure=$null
$runtimeBefore=$null
$baseline=$null
$noopBaseline=$null
$blocks=@(@('default','off','off','default'),@('off','default','default','off'),@('default','off','off','default'))
function Write-ABJSON([string]$Path,$Value){
 $bytes=$utf8.GetBytes((ConvertTo-Json -InputObject $Value -Depth 35))
 $stream=[IO.File]::Open($Path,[IO.FileMode]::CreateNew)
 try{$stream.Write($bytes,0,$bytes.Length)}finally{$stream.Dispose()}
}
function Assert-AB([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message}}
function Fwd-AB([string]$Path){$Path.Replace('\','/')}
function Hash-AB([string]$Path){(Get-FileHash -LiteralPath $Path).Hash}
function Same-ABBytes([string]$Left,[string]$Right){
 $a=[IO.File]::OpenRead($Left);$b=[IO.File]::OpenRead($Right)
 try{
  if($a.Length -ne $b.Length){return $false}
  $x=[byte[]]::new(1048576);$y=[byte[]]::new(1048576)
  while(($count=$a.Read($x,0,$x.Length)) -gt 0){
   $read=$b.Read($y,0,$count);if($read -ne $count){return $false}
   if([BitConverter]::ToString($x,0,$count) -cne [BitConverter]::ToString($y,0,$read)){return $false}
  }
  return $true
 }finally{$a.Dispose();$b.Dispose()}
}
function Tree-AB([string]$Root,[switch]$RuntimeTree){
 @(Get-ChildItem -LiteralPath $Root -Recurse -File -Force | Sort-Object FullName | ForEach-Object {
  $relative=[IO.Path]::GetRelativePath($Root,$_.FullName).Replace('\','/')
  if(-not $RuntimeTree -or ($relative -notlike 'home/*' -and $relative -notlike 'tmp/*' -and $relative -notlike 'theos/.theos/*')){[pscustomobject]@{path=$relative;bytes=$_.Length;sha256=(Hash-AB $_.FullName)}}
 })
}
function Assert-ABTree($Before,$After,[string]$Label){
 Assert-AB ($Before.Count -eq $After.Count) ($Label+' inventory count differs.')
 for($i=0;$i -lt $Before.Count;$i++){Assert-AB ($Before[$i].path -ceq $After[$i].path -and $Before[$i].bytes -eq $After[$i].bytes -and $Before[$i].sha256 -ceq $After[$i].sha256) ($Label+' changed: '+$Before[$i].path)}
}
function Protect-AB([string]$Kind,[string]$Path,[string]$Expected=''){
 $actual=Hash-AB $Path
 if($Expected){Assert-AB ($actual -ieq $Expected) ('Frozen input differs: '+$Path)}
 $protected.Add([pscustomobject]@{kind=$Kind;path=$Path;sha256=$actual;bytes=(Get-Item -LiteralPath $Path).Length})
}
function Integrity-AB([string]$Destination){
 $rows=@(foreach($entry in $protected){$actual=Hash-AB $entry.path;[pscustomobject]@{kind=$entry.kind;path=$entry.path;expectedSHA256=$entry.sha256;actualSHA256=$actual;unchanged=($entry.sha256 -ceq $actual)}})
 Write-ABJSON $Destination $rows
 Assert-AB (@($rows|Where-Object {-not $_.unchanged}).Count -eq 0) 'Source/compiler/helper/rule integrity changed.'
}
function Invoke-ABProcess([string]$Mode,[string]$Stem,[string]$Executable,[string[]]$Arguments){
 $folder=Join-Path $output ('logs/'+$Stem)
 Assert-AB (-not(Test-Path -LiteralPath $folder)) 'Existing process evidence refused.'
 New-Item -ItemType Directory -Path $folder | Out-Null
 $info=[Diagnostics.ProcessStartInfo]::new();$info.FileName=$Executable;$info.WorkingDirectory=$project
 $info.UseShellExecute=$false;$info.CreateNoWindow=$true;$info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
 foreach($argument in $Arguments){$info.ArgumentList.Add($argument)}
 $cleared=@(foreach($key in @($info.Environment.Keys)){
  if($key -like 'THEOS*' -or $key -like '_THEOS*' -or $key -like '__THEOS*' -or $key -like 'TARGET_*' -or $key -like 'ADDITIONAL_*' -or $key -in @('MAKEFLAGS','MFLAGS','GNUMAKEFLAGS','MAKEOVERRIDES','MAKELEVEL','MAKE','CC','CXX','AR','AS','LD','OBJC','OBJCXX','CFLAGS','CXXFLAGS','CPPFLAGS','LDFLAGS','OPTFLAG','DEBUGFLAG','DEBUG','FINALPACKAGE','PACKAGE_VERSION','PACKAGE_BUILDNAME','messages','MESSAGES','COLOR','SDKROOT','CPATH','C_INCLUDE_PATH','CPLUS_INCLUDE_PATH','OBJC_INCLUDE_PATH','LIBRARY_PATH','CLANG_CONFIG_FILE_SYSTEM_DIR','CLANG_CONFIG_FILE_USER_DIR','CCC_OVERRIDE_OPTIONS','SOURCE_DATE_EPOCH','CL','_CL_','LINK','_LINK_','INCLUDE','LIB','LIBPATH')){$info.Environment.Remove($key)|Out-Null;$key}
 })
 $info.Environment['HOME']=$privateHome;$info.Environment['USERPROFILE']=$privateHome
 foreach($key in @('TEMP','TMP','TMPDIR')){$info.Environment[$key]=$temp}
 foreach($key in @('XDG_CONFIG_HOME','XDG_CACHE_HOME','XDG_DATA_HOME','XDG_STATE_HOME')){$info.Environment[$key]=Join-Path $privateHome $key.ToLowerInvariant()}
 foreach($key in @('LC_ALL','LC_CTYPE','LANG')){$info.Environment[$key]='C'}
 $info.Environment['SOURCE_DATE_EPOCH']='1000000000'
 $info.Environment['PATH']=(@((Join-Path $runtime 'shims'),(Join-Path $runtime 'bin'),(Join-Path $runtime 'theos/bin'),(Join-Path $runtime 'perl/perl/bin'),(Join-Path $runtime 'toolchain/windows/iphone/bin'),(Join-Path $env:SystemRoot 'System32'),$env:SystemRoot)-join ';')
 if($Mode -eq 'off'){$info.Environment['THEOSMAKE_SCEV_EQCACHE']='off'}elseif($Mode -cne 'default'){throw 'Unknown CPU A/B mode.'}
 $experimentNames=@($info.Environment.Keys|Where-Object {$_ -like 'THEOSMAKE_*'}|Sort-Object)
 $expectedNames=if($Mode -eq 'off'){@('THEOSMAKE_SCEV_EQCACHE')}else{@()}
 Assert-AB (($experimentNames-join ',') -ceq ($expectedNames-join ',')) 'Unexpected experiment/statistics environment.'
 $envRecord=[ordered]@{}
 foreach($key in @('HOME','USERPROFILE','TEMP','TMP','TMPDIR','SOURCE_DATE_EPOCH','PATH','LC_ALL','LC_CTYPE','LANG','XDG_CONFIG_HOME','XDG_CACHE_HOME','XDG_DATA_HOME','XDG_STATE_HOME')){$envRecord[$key]=$info.Environment[$key]}
 if($Mode -eq 'off'){$envRecord['THEOSMAKE_SCEV_EQCACHE']='off'}
 $command=[ordered]@{schema=1;runID=$runID;mode=$Mode;executable=$Executable;executableSHA256=(Hash-AB $Executable);arguments=$Arguments;workingDirectory=$project;environmentValues=$envRecord;experimentNames=$experimentNames;entryEqCache=if($Mode -eq 'off'){'off'}else{'unset'};compilerChildEqCache=if($Mode -eq 'off'){'off, explicitly preserved by helper'}else{'cpu, default injected by public helper'};clearedEnvironment=$cleared;recordedBeforeStart=$true}
 Write-ABJSON (Join-Path $folder 'command-before-start.json') $command
 $stdout=Join-Path $folder 'stdout.log';$stderr=Join-Path $folder 'stderr.log'
 $out=[IO.File]::Open($stdout,[IO.FileMode]::CreateNew);$err=[IO.File]::Open($stderr,[IO.FileMode]::CreateNew)
 $process=[Diagnostics.Process]::new();$process.StartInfo=$info
 $started=$false;$outTask=$null;$errTask=$null;$code=$null;$processFailure=$null;$timedOut=$false;$watch=[Diagnostics.Stopwatch]::new()
 try{
  $watch.Start();$started=$process.Start();if(-not $started){throw 'Owned process did not start.'}
  $outTask=$process.StandardOutput.BaseStream.CopyToAsync($out);$errTask=$process.StandardError.BaseStream.CopyToAsync($err)
  while(-not $process.WaitForExit(100)){if($watch.Elapsed.TotalSeconds -gt 600){$timedOut=$true;throw 'Owned make/inspection exceeded 600 seconds.'}}
  $process.WaitForExit();$code=$process.ExitCode;$watch.Stop()
 }catch{$processFailure=$_.Exception.Message}
 finally{
  $watch.Stop()
  try{if($started){if(-not $process.HasExited){$process.Kill($true)};$process.WaitForExit();if($null -eq $code){$code=$process.ExitCode};if($outTask){$outTask.GetAwaiter().GetResult()|Out-Null};if($errTask){$errTask.GetAwaiter().GetResult()|Out-Null}}}
  finally{$out.Dispose();$err.Dispose();$process.Dispose()}
 }
 $row=[pscustomobject]@{schema=1;runID=$runID;mode=$Mode;command=$command;exitCode=$code;milliseconds=$watch.Elapsed.TotalMilliseconds;timer='QPC/Stopwatch; immediately before Process.Start through public make launcher exit; capture drains after exit';timedOut=$timedOut;failure=$processFailure;stdout=$stdout;stderr=$stderr;stdoutSHA256=(Hash-AB $stdout);stderrSHA256=(Hash-AB $stderr)}
 Write-ABJSON (Join-Path $folder 'process.json') $row;$processes.Add($row)
 Assert-AB ($code -eq 0 -and -not $timedOut -and -not $processFailure) ('Owned process failed; retain raw evidence: '+$folder)
 return $row
}
function Products-AB([string]$Archive){
 New-Item -ItemType Directory -Path $Archive,(Join-Path $Archive 'objects'),(Join-Path $Archive 'debug') | Out-Null
 $objects=@(Get-ChildItem -LiteralPath (Join-Path $project '.theos/obj') -Recurse -File -Filter '*.o')
 Assert-AB ($objects.Count -eq 6) 'Expected exactly six fresh real objects.'
 $rows=[Collections.Generic.List[object]]::new()
 foreach($tu in $translationUnits){
  $sourceObjects=@($objects|Where-Object {$_.Name -like ($tu+'.*.o')})
  Assert-AB ($sourceObjects.Count -eq 1) ('Missing/duplicate object: '+$tu)
  $saved=Join-Path $Archive ('objects/'+$tu+'.o');Copy-Item -LiteralPath $sourceObjects[0].FullName -Destination $saved
  $rows.Add([pscustomobject]@{kind='object';relative=('objects/'+$tu+'.o');path=$saved;projectPath=$sourceObjects[0].FullName;bytes=(Get-Item -LiteralPath $saved).Length;sha256=(Hash-AB $saved);writeTicks=$sourceObjects[0].LastWriteTimeUtc.Ticks})
 }
 $dylib=Join-Path $project '.theos/obj/ImGuiReal.dylib'
 $savedDylib=Join-Path $Archive 'ImGuiReal.dylib';Copy-Item -LiteralPath $dylib -Destination $savedDylib
 $rows.Add([pscustomobject]@{kind='dylib';relative='ImGuiReal.dylib';path=$savedDylib;projectPath=$dylib;bytes=(Get-Item -LiteralPath $savedDylib).Length;sha256=(Hash-AB $savedDylib);writeTicks=(Get-Item -LiteralPath $dylib).LastWriteTimeUtc.Ticks})
 $debs=@(Get-ChildItem -LiteralPath (Join-Path $project 'packages') -File -Filter '*.deb')
 Assert-AB ($debs.Count -eq 1) 'Expected one exact fixed-version Debian package.'
 Assert-AB ($debs[0].Name -ceq 'dev.theosmake.research.imguireal_0.2.0_iphoneos-arm64.deb') 'Unexpected package version/name; no counter normalization is allowed.'
 $savedDeb=Join-Path $Archive 'ImGuiReal.deb';Copy-Item -LiteralPath $debs[0].FullName -Destination $savedDeb
 $rows.Add([pscustomobject]@{kind='deb';relative='ImGuiReal.deb';path=$savedDeb;projectPath=$debs[0].FullName;bytes=$debs[0].Length;sha256=(Hash-AB $savedDeb);writeTicks=$debs[0].LastWriteTimeUtc.Ticks})
 $debugFiles=@(Get-ChildItem -LiteralPath (Join-Path $project '.theos') -Recurse -File | Where-Object {$_.FullName -match '\.dSYM\\'} | Sort-Object FullName)
 Assert-AB ($debugFiles.Count -gt 0) 'Expected a complete dSYM tree with original -ggdb retained.'
 foreach($file in $debugFiles){
  $relative='debug/'+[IO.Path]::GetRelativePath((Join-Path $project '.theos'),$file.FullName).Replace('\','/')
  $saved=Join-Path $Archive $relative;New-Item -ItemType Directory -Path (Split-Path $saved -Parent) -Force | Out-Null
  Copy-Item -LiteralPath $file.FullName -Destination $saved
  $rows.Add([pscustomobject]@{kind='debug';relative=$relative;path=$saved;projectPath=$file.FullName;bytes=$file.Length;sha256=(Hash-AB $saved);writeTicks=$file.LastWriteTimeUtc.Ticks})
 }
 return $rows.ToArray()
}
function Assert-ABProducts($Expected,$Actual){
 Assert-AB ($Expected.Count -eq $Actual.Count) 'Product count differs, including complete dSYM tree.'
 for($i=0;$i -lt $Expected.Count;$i++){
  Assert-AB ($Expected[$i].kind -ceq $Actual[$i].kind -and $Expected[$i].relative -ceq $Actual[$i].relative -and $Expected[$i].bytes -eq $Actual[$i].bytes -and $Expected[$i].sha256 -ceq $Actual[$i].sha256 -and (Same-ABBytes $Expected[$i].path $Actual[$i].path)) ('Whole product bytes differ: '+$Expected[$i].relative+'; no path/UUID/package normalization is performed.')
 }
}
function Assert-ABRawDiagnostics($Expected,$Actual){
 Assert-AB (Same-ABBytes $Expected.stderr $Actual.stderr) 'Raw compiler/make stderr bytes differ; no warning/diagnostic normalization is allowed.'
 $stdoutText=$utf8.GetString([IO.File]::ReadAllBytes($Actual.stdout))
 Assert-AB ($stdoutText -notmatch '(?im)^(?:==>\s*)?(?:fatal error|error|warning|note):|:\s(?:fatal error|error|warning|note):') 'Unexpected diagnostic headline on stdout; retain full streams for manual review.'
}
function Median-AB([double[]]$Values){$ordered=@($Values|Sort-Object);Assert-AB ($ordered.Count -gt 0) 'Empty median';if($ordered.Count%2){return [double]$ordered[[int][Math]::Floor($ordered.Count/2)]};return ([double]$ordered[$ordered.Count/2-1]+[double]$ordered[$ordered.Count/2])/2}
New-Item -ItemType Directory -Path $output,$project,$privateHome,$temp,(Join-Path $privateLibrary 'iphone/rootless') | Out-Null
foreach($name in @('xdg_config_home','xdg_cache_home','xdg_data_home','xdg_state_home')){New-Item -ItemType Directory -Path (Join-Path $privateHome $name) | Out-Null}
$flags=@('FINALPACKAGE=1','PACKAGE_VERSION=0.2.0','COLOR=0','messages=no','-j4',('HOME='+(Fwd-AB $privateHome)),('TMPDIR='+(Fwd-AB $temp)),('THEOS_LIBRARY_PATH='+(Fwd-AB $privateLibrary)))
foreach($key in @('XDG_CONFIG_HOME','XDG_CACHE_HOME','XDG_DATA_HOME','XDG_STATE_HOME')){$flags+=($key+'='+(Fwd-AB (Join-Path $privateHome $key.ToLowerInvariant())))}
try{
 foreach($name in $names){
  $binding=@($historical.sources|Where-Object {$_.name -ceq $name})
  Assert-AB ($binding.Count -eq 1) 'Duplicate frozen source binding.'
  Protect-AB 'frozenSource' $binding[0].copy $binding[0].sha256
  $copy=Join-Path $project $name;Copy-Item -LiteralPath $binding[0].copy -Destination $copy
  Protect-AB 'ownedSourceCopy' $copy $binding[0].sha256
 }
 foreach($name in @('Makefile','control')){
  $original=Join-Path $historical.fixture $name
  $binding=@($historical.generatedInputs|Where-Object {$_.path -ceq $original})
  Assert-AB ($binding.Count -eq 1) 'Missing frozen Makefile/control binding.'
  Protect-AB 'frozenGeneratedInput' $original $binding[0].sha256
  $copy=Join-Path $project $name;Copy-Item -LiteralPath $original -Destination $copy
  Protect-AB 'ownedGeneratedCopy' $copy $binding[0].sha256
 }
 foreach($path in @($historicalConfigPath,$historicalResultsPath,$PSCommandPath,$markerPath,$make,$helper,$cc,$cxx,(Join-Path $runtime 'bin/clang.exe'),(Join-Path $runtime 'bin/clang++.exe'),(Join-Path $runtime 'theos/makefiles/common.mk'),(Join-Path $runtime 'theos/makefiles/platform/Windows.mk'),(Join-Path $runtime 'theos/makefiles/instance/library.mk'))){Protect-AB 'support' $path}
 $runtimeBefore=@(Tree-AB $runtime -RuntimeTree)
 Write-ABJSON (Join-Path $output 'runtime-before.json') $runtimeBefore
 Write-ABJSON (Join-Path $output 'configuration.json') ([ordered]@{schema=1;runID=$runID;status='configured-before-builds';runtime=$runtime;output=$output;project=$project;home=$privateHome;temp=$temp;privateLibrary=$privateLibrary;proof=$proof;protectedInputs=$protected.ToArray();translationUnits=$translationUnits;compilerSHA256=$compilerSHA;makeSHA256=(Hash-AB $make);helperSHA256=(Hash-AB $helper);flags=$flags;sourceDateEpoch='1000000000';jobs=4;blocks=$blocks;timedOperation='Public make.exe package, including launcher, all six compiles, link, dSYM, sign, stage and Debian packaging. Clean, integrity checks, product verification and no-op are outside each timed interval.';modePolicy='default: public entry EQCACHE unset, helper injects compiler child cpu. off: public entry off, helper preserves off. No TARGET_CC/CXX/LD override. This tests public make policy, not raw compiler-unset attribution.';stdoutPolicy='All raw stdout retained, but status line ordering under -j4 may differ. Exact raw stderr bytes must match every build; unexpected stdout diagnostic headline fails closed.';normalization='None. All six objects, complete dSYM, signed dylib and DEB must match raw bytes in the same cwd.';runtimeGuardExcludes=@('home/*','tmp/*','theos/.theos/*');coordination='Caller must own Local\TheosMakeResearchMeasurement for the entire run.'})
 Integrity-AB (Join-Path $output 'integrity-before.json')
 foreach($mode in @('default','off')){
  $dry=Invoke-ABProcess $mode ('preflight-'+$mode) $make (@('-n','package')+$flags)
  $text=$utf8.GetString([IO.File]::ReadAllBytes($dry.stdout))
  $commands=@($text -split '\r?\n'|Where-Object {$_ -match '\s-x (c\+\+|objective-c\+\+) -c\s'})
  Assert-AB ($commands.Count -eq 6) 'Dry-run must expose exactly six original-policy compiler commands.'
  foreach($tu in $translationUnits){
   $tuCommands=@($commands|Where-Object {$_ -match ('\s'+[regex]::Escape($tu)+'\s+-o\s')})
   Assert-AB ($tuCommands.Count -eq 1) ('Missing/duplicate dry-run TU: '+$tu)
   foreach($token in @('-O3','-ggdb','-target arm64-apple-ios14.0','-std=gnu++17','iPhoneOS16.5.sdk',(Fwd-AB (Join-Path $runtime 'bin/clang++.exe')))){Assert-AB ($tuCommands[0].Contains($token)) ('Required original compile policy absent: '+$tu+' '+$token)}
   Assert-AB ($tuCommands[0] -notmatch '(?:^|\s)(?:-g0|-O[012sz]|-ftime-[^\s]+)(?:\s|$)') 'Changed debug/optimization policy or tracing is forbidden.'
   if($tu.EndsWith('.mm')){Assert-AB ($tuCommands[0].Contains('-x objective-c++') -and $tuCommands[0].Contains('-fobjc-arc')) 'Metal TU must retain Objective-C++ ARC.'}else{Assert-AB ($tuCommands[0].Contains('-x c++') -and -not $tuCommands[0].Contains('-fobjc-arc')) 'ARC must be restricted to Metal TU.'}
   Assert-AB ($tuCommands[0].Contains('-F'+(Fwd-AB (Join-Path $privateLibrary 'iphone/rootless')))) 'Private library search path was ignored.'
  }
  Assert-AB (@(Get-ChildItem -LiteralPath $project -Recurse -File|Where-Object {$_.Extension -in @('.o','.dylib','.deb')}).Count -eq 0) 'Preflight unexpectedly produced build products.'
 }
 $sequence=0
 for($blockIndex=0;$blockIndex -lt $blocks.Count;$blockIndex++){
  foreach($mode in $blocks[$blockIndex]){
   $sequence++;$stem=('{0:D2}-{1}' -f $sequence,$mode);$sampleRoot=Join-Path $output ('samples/'+$stem)
   New-Item -ItemType Directory -Path $sampleRoot | Out-Null
   Integrity-AB (Join-Path $sampleRoot 'integrity-before.json')
   $clean=Invoke-ABProcess $mode ($stem+'-clean') $make (@('clean')+$flags)
   Assert-AB (@(Get-ChildItem -LiteralPath $project -Recurse -File|Where-Object {$_.Extension -in @('.o','.dylib')}).Count -eq 0) 'make clean left object/dylib output; do not measure an incremental build.'
   $package=Invoke-ABProcess $mode ($stem+'-package') $make (@('package')+$flags)
   $products=@(Products-AB (Join-Path $sampleRoot 'artifacts'))
   if($null -eq $baseline){$baseline=[pscustomobject]@{products=$products;package=$package}}else{Assert-ABProducts $baseline.products $products}
   Assert-ABRawDiagnostics $baseline.package $package
   $privateInstalled=Join-Path $privateLibrary 'iphone/rootless/ImGuiReal.dylib'
   Assert-AB (Same-ABBytes $privateInstalled (Join-Path $sampleRoot 'artifacts/ImGuiReal.dylib')) 'Private library export differs from signed dylib.'
   $machoRow=Invoke-ABProcess $mode ($stem+'-macho') $helper @('inspect-macho',(Join-Path $sampleRoot 'artifacts/ImGuiReal.dylib'))
   $macho=$utf8.GetString([IO.File]::ReadAllBytes($machoRow.stdout)) | ConvertFrom-Json
   Assert-AB (@($macho.architectures).Count -eq 1) 'Expected one Mach-O architecture.'
   $arch=$macho.architectures[0]
   Assert-AB ($arch.cpu -ceq 'CpuArm64' -and $arch.type -ceq 'Dylib' -and $arch.platform -eq 2 -and $arch.minimumOS -ceq '14.0.0' -and $arch.signed -eq $true -and $arch.signature.pageHashesValid -eq $true) 'Mach-O target/signature/page-integrity check failed.'
   foreach($framework in @('Foundation','Metal','QuartzCore')){Assert-AB (@($arch.libraries|Where-Object {$_ -match ('/'+$framework+'\.framework/'+$framework+'$')}).Count -eq 1) ('Linked framework missing/duplicated: '+$framework)}
   $debRow=Invoke-ABProcess $mode ($stem+'-deb') $helper @('inspect-deb',(Join-Path $sampleRoot 'artifacts/ImGuiReal.deb'))
   $deb=$utf8.GetString([IO.File]::ReadAllBytes($debRow.stdout)) | ConvertFrom-Json
   Assert-AB (($deb.members-join ',') -ceq 'debian-binary,control.tar.gz,data.tar.gz' -and $deb.control.package -ceq 'dev.theosmake.research.imguireal' -and $deb.control.version -ceq '0.2.0') 'Debian structure/identity/fixed version differs.'
   Assert-AB (@($deb.entries.'data.tar.gz'|Where-Object {$_.uid -ne 0 -or $_.gid -ne 0}).Count -eq 0) 'Debian payload ownership differs.'
   $noop=Invoke-ABProcess $mode ($stem+'-noop') $make (@('package')+$flags)
   $noopText=$utf8.GetString([IO.File]::ReadAllBytes($noop.stdout))+$utf8.GetString([IO.File]::ReadAllBytes($noop.stderr))
   Assert-AB ($noopText -notmatch 'Compiling |Preprocessing |Linking |Generating debug symbols|Signing ImGuiReal') 'No-op recompiled/relinked/resigned; no dependency repair is allowed.'
   foreach($product in $products){
    Assert-AB ((Hash-AB $product.projectPath) -ceq $product.sha256 -and (Same-ABBytes $product.projectPath $product.path)) ('No-op changed whole product bytes: '+$product.relative)
    if($product.kind -ne 'deb'){Assert-AB ((Get-Item -LiteralPath $product.projectPath).LastWriteTimeUtc.Ticks -eq $product.writeTicks) ('No-op rewrote object/dylib/dSYM: '+$product.relative)}
   }
   if($null -eq $noopBaseline){$noopBaseline=$noop}else{Assert-ABRawDiagnostics $noopBaseline $noop}
   Integrity-AB (Join-Path $sampleRoot 'integrity-after.json')
   $sample=[pscustomobject]@{schema=1;runID=$runID;sequence=$sequence;block=($blockIndex+1);mode=$mode;clean=$clean;package=$package;products=$products;rawStderrMatchesFirstBuild=$true;wholeObjectsDsymSignedDylibDebMatchFirstBuild=$true;macho=$macho;deb=$deb;noop=$noop;noopProductBytesAndNonDebTimesUnchanged=$true;privateLibraryExportMatches=$true}
   Write-ABJSON (Join-Path $sampleRoot 'sample.json') $sample;$samples.Add($sample)
   Write-Host ('[CPU Theos {0}/12 {1}] package={2:N3} ms; objects/dSYM/dylib/DEB/raw diagnostics identical' -f $sequence,$mode,$package.milliseconds)
  }
 }
 Assert-AB ($samples.Count -eq 12) 'Expected exactly twelve complete measured packages.'
}catch{$failure=$_}
finally{
 try{
  if($null -ne $runtimeBefore){$runtimeAfter=@(Tree-AB $runtime -RuntimeTree);Write-ABJSON (Join-Path $output 'runtime-after.json') $runtimeAfter;Assert-ABTree $runtimeBefore $runtimeAfter 'Runtime static tree'}
  if($protected.Count){Integrity-AB (Join-Path $output 'integrity-final.json')}
 }catch{$runtimeGuardFailure=$_}
}
Write-ABJSON (Join-Path $output 'processes.json') $processes.ToArray()
Write-ABJSON (Join-Path $output 'samples.json') $samples.ToArray()
if($failure -or $runtimeGuardFailure){
 Write-ABJSON (Join-Path $output 'failure.json') ([ordered]@{schema=1;status='failed';runID=$runID;completedSamples=$samples.Count;failure=if($failure){$failure.ToString()}else{$null};runtimeOrInputGuardFailure=if($runtimeGuardFailure){$runtimeGuardFailure.ToString()}else{$null};scope='All raw evidence retained. No normalization or speed claim; start a new run after fixing the cause.'})
 if($failure){throw $failure};throw $runtimeGuardFailure
}
$defaultTimes=@($samples|Where-Object mode -ceq 'default'|ForEach-Object {[double]$_.package.milliseconds})
$offTimes=@($samples|Where-Object mode -ceq 'off'|ForEach-Object {[double]$_.package.milliseconds})
$defaultMedian=Median-AB $defaultTimes;$offMedian=Median-AB $offTimes
$blockRows=@(foreach($block in 1..3){
 $default=Median-AB @($samples|Where-Object {$_.block -eq $block -and $_.mode -ceq 'default'}|ForEach-Object {[double]$_.package.milliseconds})
 $off=Median-AB @($samples|Where-Object {$_.block -eq $block -and $_.mode -ceq 'off'}|ForEach-Object {[double]$_.package.milliseconds})
 [pscustomobject]@{block=$block;order=$blocks[$block-1];defaultMedianMilliseconds=$default;offMedianMilliseconds=$off;defaultReductionPercentVsOff=(100.0*($off-$default)/$off)}
})
$results=[ordered]@{schema=1;status='passed';runID=$runID;scope='One real six-TU standard rootless Theos library: public make default policy versus explicit CPU EqCache off, twelve complete clean-to-package builds. No GPU or cross-project performance claim.';configurationSHA256=(Hash-AB (Join-Path $output 'configuration.json'));samplesSHA256=(Hash-AB (Join-Path $output 'samples.json'));processesSHA256=(Hash-AB (Join-Path $output 'processes.json'));compilerSHA256=$compilerSHA;defaultSamples=6;offSamples=6;defaultMedianMilliseconds=$defaultMedian;offMedianMilliseconds=$offMedian;defaultReductionPercentVsOff=(100.0*($offMedian-$defaultMedian)/$offMedian);blocks=$blockRows;allSixWholeObjectsDsymSignedDylibDebRawStderrIdentical=$true;noopPassedEverySample=$true;runtimeAndSourceInputsUnchanged=$true;limits=@('Three fixed interleaved ABBA/BAAB blocks; no confidence interval or statistical significance asserted.','First measured build retained; no unreported warmup or discarded outlier.','Clean, integrity/product checks and no-op are outside the timed make package interval.','Public entry default environment is unset; candidate helper injects cpu into compiler child. This is not raw Clang unset/off attribution.','Full raw stdout/stderr preserved. Concurrent status-line ordering is not required identical; raw stderr is byte-identical and unexpected diagnostic headlines on stdout fail closed.','No time trace, -g0, optimization change, output normalization, GPU, user-source modification or installed-runtime overlay.')}
Write-ABJSON (Join-Path $output 'results.json') $results
$evidence=@(Get-ChildItem -LiteralPath $output -Recurse -File | Where-Object {$_.FullName -notlike ($project+'\*') -and $_.FullName -notlike ($privateLibrary+'\*') -and $_.FullName -notlike ($privateHome+'\*') -and $_.FullName -notlike ($temp+'\*')} | Sort-Object FullName | ForEach-Object {[pscustomobject]@{file=[IO.Path]::GetRelativePath($output,$_.FullName).Replace('\','/');sha256=(Hash-AB $_.FullName);bytes=$_.Length}})
Write-ABJSON (Join-Path $output 'completion.json') ([ordered]@{schema=1;status='completed-twelve-interleaved-full-builds';runID=$runID;resultsSHA256=(Hash-AB (Join-Path $output 'results.json'));evidence=$evidence})
[pscustomobject]@{status='passed';output=$output;defaultMedianMilliseconds=$defaultMedian;offMedianMilliseconds=$offMedian;defaultReductionPercentVsOff=$results.defaultReductionPercentVsOff;blocks=$blockRows}|ConvertTo-Json -Depth 8
