# Private static helpers copied from the reviewed compatibility harness; no script is evaluated dynamically.
# Source helper implementation SHA256: 86C0FC84CBC903E602FE4D51F2ED59162676CF0804FE3C5FE8006D9633A9E855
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
