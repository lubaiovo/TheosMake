[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$SourceDirectory,
 [Parameter(Mandatory=$true)][string]$BuildDirectory,
 [Parameter(Mandatory=$true)][string]$WindowsSdkPackages,
 [Parameter(Mandatory=$true)][string]$OutputDirectory,
 [string]$MsvcDirectory='C:\Program Files\Microsoft Visual Studio\18\Community\VC\Tools\MSVC\14.52.37025'
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
# The caller must hold Invoke-CpuWindow.ps1's shared measurement mutex.
$source=(Resolve-Path -LiteralPath $SourceDirectory).Path
$build=(Resolve-Path -LiteralPath $BuildDirectory).Path
$output=[IO.Path]::GetFullPath($OutputDirectory)
if(Test-Path -LiteralPath $output){throw 'Use a fresh CPU EqCache evidence directory'}
New-Item -ItemType Directory -Path $output | Out-Null
$utf8=[Text.UTF8Encoding]::new($false)
function Write-JSON([string]$Path,$Value){[IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Value -Depth 30),$utf8)}
function Hash([string]$Path){(Get-FileHash -LiteralPath $Path).Hash}
function Identity([string]$Path){[ordered]@{path=$Path;sha256=(Hash $Path);bytes=(Get-Item -LiteralPath $Path).Length}}
function Check([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message}}
$original=Join-Path $PSScriptRoot 'tests/ScalarEvolution.original.cpp'
$header=Join-Path $PSScriptRoot 'TheosSCEVFlatEqCache.h'
$apply=Join-Path $PSScriptRoot 'Apply-CpuPatch.ps1'
$parentSHA='7042BC8A5DB05B8205EA019C8B0816729DFA41CF9BDE77DC0B4F097EA1AFDD93'
Check ((Hash $original) -ceq $parentSHA) 'Frozen original ScalarEvolution identity differs'
Check ((Hash (Join-Path $PSScriptRoot 'tests/GroupComplexityProbe.cpp')) -ceq 'DECA39A2F6CF23B8A66594942B4F63692CC1F3E4D0DECF58BA86746D24E49AFC') 'Original 142-case probe changed'
Check ((Hash (Join-Path $PSScriptRoot 'tests/group.ll')) -ceq '702466AA4389D04D803A5653F29972A0215844BC74869B9811DD24342C31A2F6') 'Original verified IR fixture changed'
$globalTU=Join-Path $source 'llvm/lib/Analysis/ScalarEvolution.cpp'
$globalBefore=Hash $globalTU
$inputs=[Collections.Generic.List[object]]::new()
foreach($path in @($original,$header,$apply,$globalTU,(Join-Path $PSScriptRoot 'tests/GroupComplexityProbe.cpp'),(Join-Path $PSScriptRoot 'tests/group.ll'),(Join-Path $PSScriptRoot 'tests/GroupWrapper.inc'),(Join-Path $PSScriptRoot 'tests/CpuEqCacheUnit.cpp'),$PSCommandPath)){$inputs.Add((Identity $path))}
$fixture=Join-Path $output 'patched-fixture'
$analysis=Join-Path $fixture 'llvm/lib/Analysis'
New-Item -ItemType Directory -Path $analysis | Out-Null
Copy-Item -LiteralPath $original -Destination (Join-Path $analysis 'ScalarEvolution.cpp')
& $apply -SourceDirectory $fixture | Set-Content -LiteralPath (Join-Path $output 'apply.json') -Encoding utf8
$patchedBeforeWrapper=Hash (Join-Path $analysis 'ScalarEvolution.cpp')
$reapplyRejected=$false
try{& $apply -SourceDirectory $fixture | Out-Null}catch{$reapplyRejected=$true}
Check ($reapplyRejected -and (Hash (Join-Path $analysis 'ScalarEvolution.cpp')) -ceq $patchedBeforeWrapper) 'Reapplication was not rejected unchanged'
foreach($kind in @('rollback','undo','wrong-source')){
 $small=Join-Path $output ($kind+'/llvm/lib/Analysis')
 New-Item -ItemType Directory -Path $small | Out-Null
 $smallTU=Join-Path $small 'ScalarEvolution.cpp'
 Copy-Item -LiteralPath $original -Destination $smallTU
 $smallRoot=Join-Path $output $kind
 if($kind -eq 'rollback'){
  $rejected=$false
  try{& $apply -SourceDirectory $smallRoot -TestFailAfterHeaderInstall | Out-Null}catch{$rejected=$true;[IO.File]::WriteAllText((Join-Path $output 'rollback-error.log'),$_.Exception.Message,$utf8)}
  Check ($rejected -and (Hash $smallTU) -ceq $parentSHA -and -not(Test-Path -LiteralPath (Join-Path $small 'TheosSCEVFlatEqCache.h'))) 'Header-install transaction did not roll back'
 }elseif($kind -eq 'undo'){
  & $apply -SourceDirectory $smallRoot | Out-Null
  & $apply -SourceDirectory $smallRoot -Undo | Out-Null
  Check ((Hash $smallTU) -ceq $parentSHA -and -not(Test-Path -LiteralPath (Join-Path $small 'TheosSCEVFlatEqCache.h'))) 'Undo did not recover exact parent bytes'
 }else{
  [IO.File]::AppendAllText($smallTU,"`n// wrong-source rejection fixture`n",$utf8)
  $wrongSHA=Hash $smallTU;$rejected=$false
  try{& $apply -SourceDirectory $smallRoot | Out-Null}catch{$rejected=$true}
  Check ($rejected -and (Hash $smallTU) -ceq $wrongSHA -and -not(Test-Path -LiteralPath (Join-Path $small 'TheosSCEVFlatEqCache.h'))) 'Unexpected source was not rejected unchanged'
 }
 Check (@(Get-ChildItem -LiteralPath $small -File | Where-Object Name -like '*.theos-cpu-stage-*').Count -eq 0) 'Patch transaction leaked staging files'
}
$wrapper=Join-Path $output 'GroupWrapper.inc'
$probe=Join-Path $output 'GroupComplexityProbe.cpp'
$ir=Join-Path $output 'group.ll'
foreach($name in @('GroupWrapper.inc','GroupComplexityProbe.cpp','group.ll')){Copy-Item -LiteralPath (Join-Path $PSScriptRoot ('tests/'+$name)) -Destination (Join-Path $output $name)}
$nativeTU=Join-Path $output 'ScalarEvolution.original.wrapper.cpp'
Copy-Item -LiteralPath $original -Destination $nativeTU
$patchTU=Join-Path $analysis 'ScalarEvolution.cpp'
$wrapperBytes=$utf8.GetBytes("`n"+[IO.File]::ReadAllText($wrapper))
foreach($path in @($nativeTU,$patchTU)){$append=[IO.File]::Open($path,[IO.FileMode]::Append);try{$append.Write($wrapperBytes)}finally{$append.Dispose()}}
$sdk=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp/c'
$sdklib=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp.x64/c'
$cl=Join-Path $MsvcDirectory 'bin/Hostx64/x64/cl.exe'
$saved=@{};foreach($name in @('PATH','INCLUDE','LIB','VSLANG','CL','_CL_','LINK','_LINK_')){$saved[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
try {
 foreach($name in @('CL','_CL_','LINK','_LINK_')){[Environment]::SetEnvironmentVariable($name,$null,'Process')}
 $env:PATH=(Join-Path $MsvcDirectory 'bin/Hostx64/x64')+';'+$env:PATH
 $env:INCLUDE=(Join-Path $MsvcDirectory 'include')+';'+(Join-Path $sdk 'Include/10.0.26100.0/ucrt')+';'+(Join-Path $sdk 'Include/10.0.26100.0/shared')+';'+(Join-Path $sdk 'Include/10.0.26100.0/um')
 $env:LIB=(Join-Path $MsvcDirectory 'lib/x64')+';'+(Join-Path $sdklib 'um/x64')+';'+(Join-Path $sdklib 'ucrt/x64')
 $env:VSLANG='1033'
 $flags=@('/nologo','/utf-8','/std:c++17','/MD','/O2','/Ob2','/Oi','/Gw','/Zc:inline','/DNDEBUG','/D_HAS_EXCEPTIONS=0','/EHs-c-','/GR-','/Zc:preprocessor','/Zc:__cplusplus','/permissive-','/bigobj','/D__STDC_CONSTANT_MACROS','/D__STDC_FORMAT_MACROS','/D__STDC_LIMIT_MACROS')
 $includes=@(('/I'+$PSScriptRoot),('/I'+(Join-Path $source 'llvm/include')),('/I'+(Join-Path $build 'include')),('/I'+(Join-Path $source 'llvm/lib/Analysis')),('/I'+(Join-Path $build 'lib/Analysis')))
 $libs=@(Get-ChildItem -LiteralPath (Join-Path $build 'lib') -File -Filter 'LLVM*.lib' | ForEach-Object FullName)
 Check ($libs.Count -gt 0) 'LLVM build libraries are missing'
 $systemLibraries=@('psapi.lib','shell32.lib','ole32.lib','uuid.lib','advapi32.lib','ws2_32.lib')
 foreach($path in @($libs)+@($cl)){$inputs.Add((Identity $path))}
 $nativeObj=Join-Path $output 'ScalarEvolution.original.obj';$patchObj=Join-Path $output 'ScalarEvolution.flat.obj';$probeObj=Join-Path $output 'GroupComplexityProbe.obj'
 $nativeExe=Join-Path $output 'group-original.exe';$patchExe=Join-Path $output 'group-cpu.exe';$unitExe=Join-Path $output 'cpu-eqcache-unit.exe'
 $commands=@(
  [ordered]@{name='original-tu';arguments=$flags+$includes+@('/c',$nativeTU,('/Fo'+$nativeObj))},
  [ordered]@{name='patched-tu';arguments=$flags+$includes+@('/c',$patchTU,('/Fo'+$patchObj))},
  [ordered]@{name='probe-object';arguments=$flags+$includes+@('/c',$probe,('/Fo'+$probeObj))},
  [ordered]@{name='link-original';arguments=@('/nologo',$probeObj,$nativeObj,('/Fe'+$nativeExe),'/link')+$libs+$systemLibraries},
  [ordered]@{name='link-cpu';arguments=@('/nologo',$probeObj,$patchObj,('/Fe'+$patchExe),'/link')+$libs+$systemLibraries},
  [ordered]@{name='unit';arguments=$flags+$includes+@((Join-Path $PSScriptRoot 'tests/CpuEqCacheUnit.cpp'),('/Fe'+$unitExe),('/Fo'+(Join-Path $output 'CpuEqCacheUnit.obj')),'/link')+$libs+$systemLibraries}
 )
 $configuration=[ordered]@{schema=1;scope='Production CPU header synthetic model controls and exact complete GroupByComplexity 142-case final root-order fixture. No compiler speed claims.';sourceCommit='d2c98bfaf312d5301b91854992ccf64e9fbb3a0d';inputs=$inputs.ToArray();parentSourceSHA256=$parentSHA;patchedBeforeWrapperSHA256=$patchedBeforeWrapper;headerSHA256=(Hash $header);applySHA256=(Hash $apply);sourceDirectory=$source;buildDirectory=$build;commands=$commands;coordination='Local\TheosMakeResearchMeasurement';sourceSnapshots=@($nativeTU,$patchTU,$wrapper,$probe,$ir|ForEach-Object{Identity $_})}
 Write-JSON (Join-Path $output 'configuration.json') $configuration
 Push-Location $output
 try{foreach($command in $commands){$arguments=$command.arguments;& $cl @arguments *> (Join-Path $output ($command.name+'.log'));if($LASTEXITCODE){throw ('CPU fixture build failed at '+$command.name)}}}finally{Pop-Location}
 $settings=@(
  [pscustomobject]@{name='default';value=$null;enabled=$true},
  [pscustomobject]@{name='cpu';value='cpu';enabled=$true},
  [pscustomobject]@{name='off';value='off';enabled=$false},
  [pscustomobject]@{name='invalid';value='invalid';enabled=$false},
  [pscustomobject]@{name='empty';value='';enabled=$false},
  [pscustomobject]@{name='legacy-count';value='count';enabled=$false},
  [pscustomobject]@{name='legacy-oracle';value='oracle';enabled=$false}
 )
 $rows=[Collections.Generic.List[object]]::new()
 function Invoke-Probe([string]$Name,[string]$Executable,[string[]]$Arguments,$Setting,[bool]$ExpectStatsIgnored=$false){
  $folder=Join-Path $output $Name
  New-Item -ItemType Directory -Path $folder | Out-Null
  $info=[Diagnostics.ProcessStartInfo]::new();$info.FileName=$Executable;$info.WorkingDirectory=$folder;$info.UseShellExecute=$false;$info.CreateNoWindow=$true;$info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
  foreach($argument in $Arguments){$info.ArgumentList.Add($argument)}
  foreach($key in @($info.Environment.Keys)){if($key -like 'THEOSMAKE_*'){$info.Environment.Remove($key)|Out-Null}}
  if($null -ne $Setting.value){$info.Environment['THEOSMAKE_SCEV_EQCACHE']=$Setting.value}
  $unusedStats=Join-Path $folder 'never-created-stats.json'
  if($ExpectStatsIgnored){$info.Environment['THEOSMAKE_SCEV_EQCACHE_STATS']=$unusedStats}
  $environment=[ordered]@{};foreach($key in @($info.Environment.Keys|Where-Object {$_ -like 'THEOSMAKE_*'}|Sort-Object)){$environment[$key]=$info.Environment[$key]}
  $prestart=[ordered]@{schema=1;executable=$Executable;executableSHA256=(Hash $Executable);arguments=$Arguments;workingDirectory=$folder;environment=$environment;expectedEnabled=[bool]$Setting.enabled;recordedBeforeStart=$true}
  Write-JSON (Join-Path $folder 'command-before-start.json') $prestart
  $stdout=Join-Path $folder 'stdout.log';$stderr=Join-Path $folder 'stderr.log'
  $out=[IO.File]::Open($stdout,[IO.FileMode]::CreateNew);$err=[IO.File]::Open($stderr,[IO.FileMode]::CreateNew)
  $process=[Diagnostics.Process]::new();$process.StartInfo=$info;$started=$false;$outTask=$null;$errTask=$null;$code=$null
  try{$started=$process.Start();Check $started 'Owned CPU test process did not start';$outTask=$process.StandardOutput.BaseStream.CopyToAsync($out);$errTask=$process.StandardError.BaseStream.CopyToAsync($err);if(-not $process.WaitForExit(30000)){throw 'Owned CPU test process exceeded 30 seconds'};$code=$process.ExitCode}
  finally{try{if($started){if(-not $process.HasExited){$process.Kill($true);$process.WaitForExit()};if($outTask){$outTask.GetAwaiter().GetResult()|Out-Null};if($errTask){$errTask.GetAwaiter().GetResult()|Out-Null}}}finally{$out.Dispose();$err.Dispose();$process.Dispose()}}
  $row=[ordered]@{name=$Name;exitCode=$code;command=$prestart;stdout=(Identity $stdout);stderr=(Identity $stderr);legacyStatsRequested=$ExpectStatsIgnored;legacyStatsWritten=(Test-Path -LiteralPath $unusedStats)}
  Write-JSON (Join-Path $folder 'sample.json') $row
  $rows.Add([pscustomobject]$row)
  Check ($code -eq 0 -and (Get-Item -LiteralPath $stdout).Length -eq 0 -and (Get-Item -LiteralPath $stderr).Length -eq 0 -and -not(Test-Path -LiteralPath $unusedStats)) ('CPU probe failed or emitted output: '+$Name)
 }
 foreach($setting in $settings){foreach($threadMode in @('serial','threaded')){Invoke-Probe ('unit-'+$setting.name+'-'+$threadMode) $unitExe @($(if($setting.enabled){'1'}else{'0'}),$threadMode) $setting}}
 foreach($threadMode in @('serial','threaded')){Invoke-Probe ('unit-ignored-stats-'+$threadMode) $unitExe @('1',$threadMode) $settings[1] $true}
 $originalSetting=[pscustomobject]@{name='original';value=$null;enabled=$false}
 $groupSettings=@($originalSetting)+$settings
 $baseline=$null;$groupReports=[Collections.Generic.List[object]]::new()
 foreach($setting in $groupSettings){
  $report=Join-Path $output ('group-'+$setting.name+'/group-report.json')
  $exe=if($setting.name -eq 'original'){$nativeExe}else{$patchExe}
  Invoke-Probe ('group-'+$setting.name) $exe @($ir,$report) $setting
  $value=Get-Content -LiteralPath $report -Raw | ConvertFrom-Json
  Check ($value.status -ceq 'passed' -and $value.caseCount -eq 142 -and $value.casesPassed -eq 142 -and $value.rootCount -eq 125 -and $value.completeOriginalStaticRoutineInvoked -eq $true -and $value.cacheMode -eq $(if($setting.enabled){2}else{0}) -and -not $value.statisticsEnabled -and $value.cacheSupportCompiled -eq ($setting.name -ne 'original')) ('Actual production backend/case shape differs: '+$setting.name)
  $comparison=ConvertTo-Json -InputObject @($value.roots,$value.labelsToCanonicalRootId,$value.cases) -Depth 30 -Compress
  if($null -eq $baseline){$baseline=$comparison}else{Check ($comparison -ceq $baseline) ('Complete final root identities/order differ: '+$setting.name)}
  $groupReports.Add((Identity $report))
 }
 foreach($item in @($configuration.inputs)+@($configuration.sourceSnapshots)){Check ((Hash $item.path) -ceq $item.sha256) ('Protected source/library/test input changed: '+$item.path)}
 Check ((Hash $globalTU) -ceq $globalBefore) 'Global CPU ScalarEvolution changed during copied fixture'
 Write-JSON (Join-Path $output 'samples.json') $rows.ToArray()
 $result=[ordered]@{schema=1;status='passed';scope=$configuration.scope;configurationSHA256=(Hash (Join-Path $output 'configuration.json'));samplesSHA256=(Hash (Join-Path $output 'samples.json'));unitProcesses=16;groupProcesses=8;realCasesPerGroupProcess=142;rootCount=125;allCompleteRootOrdersEqual=$true;productionObserverAbsent=$true;legacyStatsIgnored=$true;transactionRollbackPassed=$true;exactUndoPassed=$true;reapplicationRejected=$true;wrongSourceRejected=$true;globalCPUtreeUnchanged=$true;groupReports=$groupReports.ToArray();limits=@('Finite semantic controls only; no timing or GPU result.','Production cache capacity fallback is tested with small compile-time domains; real uint32 exhaustion and OOM are not allocated.','Default/off/unknown selection is tested in separate owned processes because production selection is read once per process.')}
 Write-JSON (Join-Path $output 'results.json') $result
 [ordered]@{status='passed';unitProcesses=16;groupProcesses=8;casesPerGroup=142;output=$output}|ConvertTo-Json
} finally {foreach($entry in $saved.GetEnumerator()){[Environment]::SetEnvironmentVariable($entry.Key,$entry.Value,'Process')}}
