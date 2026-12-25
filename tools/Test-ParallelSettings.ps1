[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory,[Parameter(Mandatory=$true)][string]$OutputDirectory)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$output=[IO.Path]::GetFullPath($OutputDirectory)
if(Test-Path -LiteralPath $output){throw 'Use a new parallel-settings test directory'}
if($output -eq [IO.Path]::GetPathRoot($output) -or $output.TrimEnd('\') -eq $runtime.TrimEnd('\') -or $output.StartsWith($runtime.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Parallel settings evidence must be outside the runtime and not a drive root.'}
$utf8=[Text.UTF8Encoding]::new($false)
$helper=Join-Path $runtime 'shims/theosmake.exe'
$make=Join-Path $runtime 'shims/make.exe'
foreach($path in @($make,$helper)){if(-not(Test-Path -LiteralPath $path -PathType Leaf)){throw ('Missing native scheduling input: '+$path)}}
New-Item -ItemType Directory -Path $output | Out-Null
$settings=Join-Path $output 'settings.json'
$fixture=Join-Path $output 'project'
New-Item -ItemType Directory -Path $fixture | Out-Null
function Write-ParallelJSON([string]$Path,$Value){[IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Value -Depth 15),$utf8)}
$makefile=@"
ARCHS = arm64
TARGET = iphone:clang:16.5:14.0
_THEOS_MAKE_PARALLEL = yes
include `$(THEOS)/makefiles/common.mk
.PHONY: probe recursive observe a b c d left right
probe: observe a b c d
a b c d:
`t@echo start-`$@; sleep 1; echo finish-`$@
recursive: observe left right
left right:
`t+@`$(MAKE) --no-print-directory -f Child.mk probe CHILD_ID=`$@
include `$(THEOS_MAKE_PATH)/aggregate.mk
observe:
`t@`$(info probe-flags|root|level=`$(MAKELEVEL)|mflags=`$(MFLAGS)|makeflags=`$(MAKEFLAGS)) :
"@
$childMakefile=@"
ARCHS = arm64
TARGET = iphone:clang:16.5:14.0
_THEOS_MAKE_PARALLEL = yes
include `$(THEOS)/makefiles/common.mk
.PHONY: probe observe a b
probe: observe a b
a b:
`t@echo start-`$(CHILD_ID)-`$@; sleep 1; echo finish-`$(CHILD_ID)-`$@
include `$(THEOS_MAKE_PATH)/aggregate.mk
observe:
`t@`$(info probe-flags|`$(CHILD_ID)|level=`$(MAKELEVEL)|mflags=`$(MFLAGS)|makeflags=`$(MAKEFLAGS)) :
"@
foreach($pair in @(@('Makefile',$makefile),@('Child.mk',$childMakefile))){[IO.File]::WriteAllText((Join-Path $fixture $pair[0]),$pair[1].Replace("`r`n","`n")+"`n",$utf8)}
$rows=[Collections.Generic.List[object]]::new()
$inputs=@(foreach($path in @($PSCommandPath,$helper,$make,(Join-Path $runtime 'libexec/gnumake.exe'),(Join-Path $runtime 'theos/makefiles/master/rules.mk'),(Join-Path $runtime 'theos/makefiles/platform/Windows.mk'),(Join-Path $fixture 'Makefile'),(Join-Path $fixture 'Child.mk'))){[pscustomobject]@{path=$path;sha256=(Get-FileHash -LiteralPath $path).Hash}})
Write-ParallelJSON (Join-Path $output 'inputs.json') $inputs
function Run-Case(
 [string]$Name,[string]$Content,[string[]]$Options,[int]$ExpectedJobs,
 [switch]$Invalid,[switch]$Missing,[hashtable]$EnvironmentOverrides=@{},
 [switch]$Recursive,[switch]$ExpectDefaultOutputSync
){
 if(-not $Missing){[IO.File]::WriteAllText($settings,$Content,$utf8)}elseif(Test-Path -LiteralPath $settings){Remove-Item -LiteralPath $settings}
 $folder=Join-Path $output $Name
 New-Item -ItemType Directory -Path $folder | Out-Null
 $info=[Diagnostics.ProcessStartInfo]::new()
 $info.FileName=$make;$info.WorkingDirectory=$fixture;$info.UseShellExecute=$false;$info.CreateNoWindow=$true
 $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
 $cleared=@(foreach($key in @($info.Environment.Keys)){if($key -like 'THEOS*' -or $key -in @('MAKEFLAGS','MFLAGS','MAKELEVEL','GNUMAKEFLAGS','MAKEOVERRIDES')){$info.Environment.Remove($key)|Out-Null;$key}})
 $info.Environment['THEOSMAKE_SETTINGS']=$settings
 foreach($key in $EnvironmentOverrides.Keys){$info.Environment[$key]=[string]$EnvironmentOverrides[$key]}
 $goal=if($Recursive){'recursive'}else{'probe'}
 # ArgumentList does not exist in Windows PowerShell 5.1; these arguments need no quoting.
 $arguments=@($goal,'COLOR=0')+$Options
 if($arguments -match '[\s"]'){throw 'Unexpected argument requiring quotes'}
 $info.Arguments=$arguments -join ' '
 $command=[ordered]@{name=$Name;executable=$make;workingDirectory=$fixture;arguments=$arguments;environmentOverrides=$EnvironmentOverrides;clearedEnvironment=$cleared;settings=$Content;settingsMissing=[bool]$Missing;recordedBeforeStart=$true}
 Write-ParallelJSON (Join-Path $folder 'command-before-start.json') $command
 $process=[Diagnostics.Process]::new();$process.StartInfo=$info
 $watch=[Diagnostics.Stopwatch]::new()
 $started=$false;$outTask=$null;$errTask=$null;$stdout='';$stderr='';$code=$null;$failure=$null;$timedOut=$false
 try{
  $watch.Start();$started=$process.Start()
  if(-not $started){throw 'Could not start scheduling probe'}
  $outTask=$process.StandardOutput.ReadToEndAsync();$errTask=$process.StandardError.ReadToEndAsync()
  if(-not $process.WaitForExit(30000)){$timedOut=$true;throw 'Scheduling probe exceeded 30s'}
  $process.WaitForExit();$code=$process.ExitCode
 }catch{$failure=$_.Exception.Message}
 finally{
  $watch.Stop()
  try{
   if($started){
    if(-not $process.HasExited){$process.Kill($true)}
    $process.WaitForExit();$code=$process.ExitCode
    if($outTask){$stdout=$outTask.GetAwaiter().GetResult()}
    if($errTask){$stderr=$errTask.GetAwaiter().GetResult()}
   }
  }finally{
   $process.Dispose()
   [IO.File]::WriteAllText((Join-Path $folder 'stdout.log'),$stdout,$utf8)
   [IO.File]::WriteAllText((Join-Path $folder 'stderr.log'),$stderr,$utf8)
  }
 }
 $row=[ordered]@{name=$Name;exitCode=$code;milliseconds=$watch.Elapsed.TotalMilliseconds;timedOut=$timedOut;processFailure=$failure;expectedJobs=$ExpectedJobs;command=$command;eventStates=$null;events=@();peakRecipes=$null;flags=@();status='failed';failure=$null}
 try{
  if($code -ne 0 -or $failure -or $timedOut){throw ('Scheduling process failed; raw evidence: '+$folder)}
  $ids=if($Recursive){@('left-a','left-b','right-a','right-b')}else{@('a','b','c','d')}
  $states=@{};foreach($id in $ids){$states[$id]='not-started'}
  $events=[Collections.Generic.List[object]]::new();$flags=[Collections.Generic.List[object]]::new()
  $active=0;$peak=0
  foreach($line in $stdout -split '\r?\n'){
   if($line -match '^(start|finish)-(.+)$'){
    $kind=$Matches[1];$id=$Matches[2]
    if(-not $states.ContainsKey($id)){throw ('Unexpected scheduling event ID: '+$id)}
    if($kind -eq 'start'){
     if($states[$id] -cne 'not-started'){throw ('Duplicate scheduling start: '+$id)}
     $states[$id]='active';$active++;$peak=[Math]::Max($peak,$active)
    }else{
     if($states[$id] -cne 'active'){throw ('Scheduling finish without one active start: '+$id)}
     $states[$id]='finished';$active--
    }
    $events.Add([pscustomobject]@{kind=$kind;id=$id;active=$active})
   }elseif($line -match '^probe-flags\|([^|]+)\|level=([0-9]+)\|mflags=([^|]*)\|makeflags=(.*)$'){
    $flags.Add([pscustomobject]@{id=$Matches[1];level=[int]$Matches[2];mflags=$Matches[3];makeflags=$Matches[4]})
   }
  }
  $row.eventStates=$states;$row.events=$events.ToArray();$row.peakRecipes=$peak;$row.flags=$flags.ToArray()
  if($active -ne 0 -or @($states.Values|Where-Object {$_ -cne 'finished'}).Count -ne 0 -or $events.Count -ne ($ids.Count*2)){throw 'Not every unique scheduling task completed exactly once.'}
  $rootFlags=@($flags|Where-Object {$_.id -ceq 'root'})
  if($rootFlags.Count -ne 1 -or $rootFlags[0].level -ne 0){throw 'Expected one top-level flag observation.'}
  if($ExpectDefaultOutputSync){
   # -Otarget buffers complete recipe output; its text order cannot measure
   # live concurrency. Assert the real normalized switch instead.
   if($rootFlags[0].mflags -notmatch '(?:^|\s)-Otarget(?:\s|$)'){throw 'Variable containing -O incorrectly suppressed default output synchronization.'}
   $row.peakRecipes=$null
  }else{
   if($rootFlags[0].mflags -notmatch '(?:^|\s)-Onone(?:\s|$)'){throw 'Live interval probe did not retain explicit -Onone.'}
   if($peak -ne [Math]::Min($ids.Count,$ExpectedJobs)){throw "$Name concurrency differs: peak=$peak expected=$ExpectedJobs"}
  }
  if($Invalid -and $stderr -notmatch 'using 1 job'){throw 'Invalid configuration did not report safe single-job fallback'}
  if(-not $Invalid -and $stderr -match 'invalid parallel settings'){throw 'Explicit scheduling unexpectedly queried invalid defaults.'}
  if($stderr -match 'jobserver unavailable|resetting jobserver mode|unable to open jobserver semaphore'){throw 'Scheduling did not preserve the inherited jobserver.'}
  if($Recursive){
   if($flags.Count -ne 3){throw 'Expected root and two real recursive flag observations.'}
   $auth=$null
   foreach($id in @('root','left','right')){
    $observed=@($flags|Where-Object {$_.id -ceq $id})
    if($observed.Count -ne 1 -or $observed[0].level -ne $(if($id -ceq 'root'){0}else{1})){throw ('Missing actual recursive make level: '+$id)}
    if($observed[0].mflags -notmatch '(?:^|\s)--jobserver-auth=([^\s]+)'){throw ('No live jobserver authority observed: '+$id)}
    if($null -eq $auth){$auth=$Matches[1]}elseif($auth -cne $Matches[1]){throw 'Recursive make did not share the parent jobserver authority.'}
    if($observed[0].mflags -notmatch '(?:^|\s)-j2(?:\s|$)'){throw 'Recursive make replaced inherited two-job scheduling.'}
   }
  }
  $row.status='passed'
 }catch{$row.failure=$_.Exception.Message;throw}
 finally{
  Write-ParallelJSON (Join-Path $folder 'sample.json') $row
  $rows.Add([pscustomobject]$row)
 }
 Write-Host ("[$Name] passed; peak="+$row.peakRecipes)
}
try{
 $available=[Environment]::ProcessorCount
 Run-Case 'missing-auto' '' @('-Onone') $available -Missing
 Run-Case 'configured-one' '{"schema":1,"maxJobs":1}' @('-Onone') 1
 Run-Case 'configured-two' '{"schema":1,"maxJobs":2}' @('-Onone') ([Math]::Min(2,$available))
 Run-Case 'explicit-j-four' '{"schema":1,"maxJobs":1}' @('-Onone','-j4') 4
 Run-Case 'explicit-long-one' '{"schema":1,"maxJobs":4}' @('-Onone','--jobs=1') 1
 Run-Case 'explicit-separated-j-two' '{"schema":1,"maxJobs":1}' @('-Onone','-j','2') 2
 Run-Case 'explicit-j-unlimited' '{"schema":1,"maxJobs":1}' @('-Onone','-j') 4
 Run-Case 'broken-fallback' '{broken' @('-Onone') 1 -Invalid
 Run-Case 'negative-fallback' '{"schema":1,"maxJobs":-2}' @('-Onone') 1 -Invalid
 Run-Case 'auto-saved' '{"schema":1,"maxJobs":0}' @('-Onone') $available
 Run-Case 'makeflags-one' '{"schema":1,"maxJobs":4}' @('-Onone') 1 -EnvironmentOverrides @{MAKEFLAGS='-j1'}
 Run-Case 'makeflags-two' '{"schema":1,"maxJobs":1}' @('-Onone') 2 -EnvironmentOverrides @{MAKEFLAGS='-j2'}
 Run-Case 'makeflags-argv-wins' '{"schema":1,"maxJobs":1}' @('-Onone','-j4') 4 -EnvironmentOverrides @{MAKEFLAGS='-j1'}
 Run-Case 'gnumakeflags-two' '{"schema":1,"maxJobs":1}' @('-Onone') 2 -EnvironmentOverrides @{GNUMAKEFLAGS='-j2'}
 Run-Case 'makeflags-over-gnumakeflags' '{"schema":1,"maxJobs":4}' @('-Onone') 1 -EnvironmentOverrides @{GNUMAKEFLAGS='-j2';MAKEFLAGS='-j1'}
 Run-Case 'explicit-skips-invalid-settings' '{broken' @('-Onone','-j2') 2
 Run-Case 'variable-j-is-not-option' '{"schema":1,"maxJobs":2}' @('-Onone','EXTRA=-j') ([Math]::Min(2,$available))
 Run-Case 'variable-O-is-not-option' '{"schema":1,"maxJobs":2}' @('OPTFLAG=-O3') ([Math]::Min(2,$available)) -ExpectDefaultOutputSync
 Run-Case 'recursive-shared-jobserver' '{broken' @('-Onone','-j2') 2 -Recursive
 Write-ParallelJSON (Join-Path $output 'results.json') ([ordered]@{status='passed';runtime=$runtime;settingsPath=$settings;inputs=$inputs;checks=$rows.ToArray();scope='Actual GNU make scheduling, explicit/environment precedence, normalized output-sync and real shared recursive jobserver. No CPU affinity or performance claim.'})
}catch{
 Write-ParallelJSON (Join-Path $output 'results.json') ([ordered]@{status='failed';runtime=$runtime;inputs=$inputs;error=$_.Exception.Message;checks=$rows.ToArray()})
 throw
}
