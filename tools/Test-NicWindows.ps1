[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
 [Parameter(Mandatory=$true)][string]$OutputDirectory,
 [string]$PerlExecutable
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if(Test-Path -LiteralPath $output){throw 'Choose a new NIC test output directory.'}
if($output -eq [IO.Path]::GetPathRoot($output).TrimEnd('\') -or $output -eq $runtime -or $output.StartsWith($runtime+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'NIC test output must be outside the runtime and not a drive root.'}
if(-not $PerlExecutable){$PerlExecutable=Join-Path $runtime 'perl/perl/bin/perl.exe'}
$perl=(Resolve-Path -LiteralPath $PerlExecutable).Path
$wrapper=Join-Path $runtime 'theos/bin/nic.pl'
$vendor=Join-Path $runtime 'theos/vendor/nic/bin/nic.pl'
$inspect=Join-Path $PSScriptRoot 'patches/inspect-nic-templates.pl'
foreach($path in @($wrapper,$vendor,$inspect)){if(-not(Test-Path -LiteralPath $path -PathType Leaf)){throw ('Missing NIC test input: '+$path)}}
$utf8=[Text.UTF8Encoding]::new($false)
$rows=[Collections.Generic.List[object]]::new()
function Write-NicJSON([string]$Path,$Value){[IO.File]::WriteAllText($Path,(ConvertTo-Json -InputObject $Value -Depth 20),$utf8)}
function Assert-Nic([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message}}
function Get-NicTree([string]$Path){
 @(Get-ChildItem -LiteralPath $Path -Recurse -Force | Sort-Object FullName | ForEach-Object {
  [pscustomobject]@{path=[IO.Path]::GetRelativePath($Path,$_.FullName).Replace('\','/');directory=$_.PSIsContainer;sha256=$(if($_.PSIsContainer){$null}else{(Get-FileHash -LiteralPath $_.FullName).Hash})}
 })
}
function Assert-NicTree($Before,$After,[string]$Label){
 Assert-Nic ($Before.Count -eq $After.Count) ($Label+' file/directory count changed.')
 for($index=0;$index -lt $Before.Count;$index++){Assert-Nic ($Before[$index].path -ceq $After[$index].path -and $Before[$index].directory -eq $After[$index].directory -and $Before[$index].sha256 -ceq $After[$index].sha256) ($Label+' changed: '+$Before[$index].path)}
}
function Get-NicRuntimeInputs{
 @(foreach($relative in @('theos/vendor/nic','theos/vendor/templates','theos/templates')){
  $path=Join-Path $runtime $relative
  if(Test-Path -LiteralPath $path){foreach($item in @(Get-NicTree $path)){[pscustomobject]@{path=$relative+'/'+$item.path;directory=$item.directory;sha256=$item.sha256}}}
 }) + @([pscustomobject]@{path='theos/bin/nic.pl';directory=$false;sha256=(Get-FileHash -LiteralPath $wrapper).Hash})
}
function New-NicCase([string]$Name){
 $caseRoot=Join-Path $output ('cases/'+$Name)
 foreach($leaf in @('project','home','temp')){New-Item -ItemType Directory -Path (Join-Path $caseRoot $leaf) -Force | Out-Null}
 [pscustomobject]@{name=$Name;root=$caseRoot;project=(Join-Path $caseRoot 'project');home=(Join-Path $caseRoot 'home');temp=(Join-Path $caseRoot 'temp')}
}
function Invoke-Nic($Case,[string]$Entry,[string[]]$Arguments,[string]$InputText='', [ValidateSet('runtime','fallback','invalid')][string]$RootMode='runtime',[switch]$ExpectFailure){
 $log=Join-Path $output ('logs/'+$Case.name)
 New-Item -ItemType Directory -Path $log | Out-Null
 $info=[Diagnostics.ProcessStartInfo]::new();$info.FileName=$perl;$info.WorkingDirectory=$Case.project;$info.UseShellExecute=$false;$info.CreateNoWindow=$true
 $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true;$info.RedirectStandardInput=$true
 $cleared=@(foreach($key in @($info.Environment.Keys)){if($key -like 'THEOS*' -or $key -in @('PERL5LIB','PERLLIB','PERL5OPT','PERL_UNICODE','XDG_CONFIG_HOME','XDG_CACHE_HOME','XDG_DATA_HOME','XDG_STATE_HOME')){$info.Environment.Remove($key)|Out-Null;$key}})
 foreach($key in @('HOME','USERPROFILE')){$info.Environment[$key]=$Case.home}
 foreach($key in @('TMP','TEMP','TMPDIR')){$info.Environment[$key]=$Case.temp}
 foreach($key in @('LC_ALL','LC_CTYPE','LANG')){$info.Environment[$key]='C'}
 $info.Environment['USERNAME']='Native NIC User'
 $info.Environment['PATH']=(Split-Path $perl -Parent)+';'+(Join-Path $env:SystemRoot 'System32')+';'+$env:SystemRoot
 if($RootMode -eq 'runtime'){$info.Environment['THEOSMAKE_HOME']=$runtime;$info.Environment['THEOS']=Join-Path $Case.root 'deliberately-wrong-legacy-theos'}
 elseif($RootMode -eq 'invalid'){$info.Environment['THEOSMAKE_HOME']=Join-Path $Case.root 'missing-runtime'}
 foreach($arg in @($Entry)+$Arguments){$info.ArgumentList.Add($arg)}
 Write-NicJSON (Join-Path $log 'command-before-start.json') ([ordered]@{executable=$perl;arguments=@($info.ArgumentList);workingDirectory=$Case.project;rootMode=$RootMode;clearedEnvironment=$cleared;privateHome=$Case.home;privateTemp=$Case.temp;stdin=$InputText;recordedBeforeStart=$true})
 $process=[Diagnostics.Process]::new();$process.StartInfo=$info
 $started=$false;$outTask=$null;$errTask=$null;$stdout='';$stderr='';$code=$null;$failure=$null;$timedOut=$false
 try{
  $started=$process.Start();if(-not $started){throw 'Native NIC process did not start.'}
  $outTask=$process.StandardOutput.ReadToEndAsync();$errTask=$process.StandardError.ReadToEndAsync()
  if($InputText){$process.StandardInput.Write($InputText)}
  $process.StandardInput.Close()
  if(-not $process.WaitForExit(30000)){$timedOut=$true;throw 'Native NIC exceeded 30 seconds.'}
 }catch{$failure=$_.Exception.Message}
 finally{
  try{
   if($started){if(-not $process.HasExited){$process.Kill($true)};$process.WaitForExit();$code=$process.ExitCode
    if($outTask){$stdout=$outTask.GetAwaiter().GetResult()};if($errTask){$stderr=$errTask.GetAwaiter().GetResult()}}
  }finally{$process.Dispose();[IO.File]::WriteAllText((Join-Path $log 'stdout.log'),$stdout,$utf8);[IO.File]::WriteAllText((Join-Path $log 'stderr.log'),$stderr,$utf8)}
 }
 $row=[pscustomobject]@{name=$Case.name;entry=$Entry;arguments=$Arguments;exitCode=$code;timedOut=$timedOut;failure=$failure;stdout=$stdout;stderr=$stderr;log=$log;expectedFailure=[bool]$ExpectFailure}
 Write-NicJSON (Join-Path $log 'sample.json') $row;$rows.Add($row)
 Assert-Nic (-not $failure -and -not $timedOut -and $null -ne $code) ('NIC process failed: '+$Case.name)
 if($ExpectFailure){Assert-Nic ($code -eq 1) ('Invalid NIC invocation must return its deliberate exit 1, not a runtime crash: '+$Case.name+'; exit='+$code+'; '+$stderr)}else{Assert-Nic ($code -eq 0) ('NIC invocation failed: '+$Case.name+'; '+$stderr)}
 Assert-Nic ($stderr -notmatch 'getpwuid|Setting locale failed|Unimplemented|unimplemented') ('Native Windows compatibility error: '+$Case.name)
 Assert-Nic ($stderr -notmatch '(?i)\bwarning\b|Unrecognized escape') ('NIC emitted a warning: '+$Case.name+'; '+$stderr)
 if(-not $ExpectFailure){Assert-Nic ($stderr -ceq '') ('Successful NIC invocation wrote unexpected diagnostics: '+$Case.name+'; '+$stderr)}
 Write-Host ('['+$Case.name+'] exit='+$code)
 return $row
}
New-Item -ItemType Directory -Path $output | Out-Null
$before=@(Get-NicRuntimeInputs)
Write-NicJSON (Join-Path $output 'runtime-inputs-before.json') $before
Write-NicJSON (Join-Path $output 'configuration.json') ([ordered]@{runtime=$runtime;perl=$perl;perlSHA256=(Get-FileHash -LiteralPath $perl).Hash;testSHA256=(Get-FileHash -LiteralPath $PSCommandPath).Hash;scope='Native Perl NIC listing and project creation only. No make, compiler, installation or device execution.'})
$expectedNames=@('iphone/application_modern','iphone/application_swift_modern','iphone/application_swiftui','iphone/control_center_module-11up','iphone/framework','iphone/library','iphone/null','iphone/preference_bundle','iphone/preference_bundle_swift','iphone/theme','iphone/tool','iphone/tool_swift','iphone/tweak','iphone/tweak_swift','iphone/tweak_with_simple_preferences','iphone/xpc_service_modern')|Sort-Object
$failure=$null;$guardFailure=$null;$generated=[Collections.Generic.List[object]]::new();$binaryResourceEvidence=$null
try{
 $inventoryCase=New-NicCase 'native-parser-inventory'
 $include='-I'+(Join-Path $runtime 'theos/vendor/nic/bin/lib')
 $inventoryRow=Invoke-Nic $inventoryCase $include @($inspect,(Join-Path $runtime 'theos/vendor/templates'))
 $inventory=$inventoryRow.stdout|ConvertFrom-Json
 Assert-Nic ($inventory.perlOS -ceq 'MSWin32') 'Test used a nonnative Perl interpreter.'
 $actualNames=@($inventory.templates|ForEach-Object {$_.name}|Sort-Object)
 Assert-Nic (($actualNames -join ',') -ceq ($expectedNames -join ',')) 'Native NIC parser did not validate all 16 pinned templates.'
 foreach($pair in @(@('wrapper',$wrapper),@('vendor',$vendor))){foreach($option in @('help','list')){
  $case=New-NicCase ($pair[0]+'-'+$option);$caseBefore=@(Get-NicTree $case.root)
  $row=Invoke-Nic $case $pair[1] @('--'+$option)
  if($option -eq 'list'){$names=@($row.stdout -split '\r?\n'|Where-Object {$_ -ne ''}|Sort-Object);Assert-Nic (($names -join ',') -ceq ($expectedNames -join ',')) 'List differs from the 16 real installed NIC templates.'}
  else{Assert-Nic ($row.stdout -match 'Usage: nic\.pl' -and $row.stdout -match '--list') 'Help output did not explain the native entry point.'}
  Assert-NicTree $caseBefore @(Get-NicTree $case.root) 'Read-only NIC help/list case'
 }}
 foreach($pair in @(@('wrapper',$wrapper),@('vendor',$vendor))){
  $case=New-NicCase ($pair[0]+'-relative-fallback');$caseBefore=@(Get-NicTree $case.root)
  $row=Invoke-Nic $case $pair[1] @('--list') -RootMode fallback
  $names=@($row.stdout -split '\r?\n'|Where-Object {$_ -ne ''}|Sort-Object)
  Assert-Nic (($names -join ',') -ceq ($expectedNames -join ',')) 'Vendor-relative Theos root fallback failed.'
  Assert-NicTree $caseBefore @(Get-NicTree $case.root) 'Read-only NIC relative fallback'
 }
 foreach($invalid in @(
  @{name='unknown-option';args=@('--definitely-invalid')},
  @{name='invalid-template';args=@('-t','iphone/does-not-exist')},
  @{name='missing-nic';args=@('--nic',(Join-Path $output 'missing.nic.tar'))},
  @{name='empty-template';args=@('--template=')},
  @{name='unusable-name';args=@('-t','iphone/tool','-n','..')},
  @{name='extra-positional';args=@('one','two')},
  @{name='conflicting-selection';args=@('-t','iphone/tool','--nic',(Join-Path $runtime 'theos/vendor/templates/iphone_tool.nic.tar'))}
 )){
  $case=New-NicCase $invalid.name;$caseBefore=@(Get-NicTree $case.root)
  $row=Invoke-Nic $case $wrapper $invalid.args -ExpectFailure
  Assert-Nic ($row.stdout -notmatch 'Choose a Template|Project Name \(required\)|Instantiating') 'Invalid NIC arguments entered interaction or creation.'
  Assert-NicTree $caseBefore @(Get-NicTree $case.root) 'Invalid NIC invocation'
 }
 $case=New-NicCase 'invalid-explicit-root';$caseBefore=@(Get-NicTree $case.root)
 $null=Invoke-Nic $case $wrapper @('--list') -RootMode invalid -ExpectFailure
 Assert-NicTree $caseBefore @(Get-NicTree $case.root) 'Invalid explicit runtime root'
 foreach($spec in @(
  @{kind='tweak';template='iphone/tweak';name='NativeTweak';input="com.apple.springboard`n-`n";files=@('Tweak.x','NativeTweak.plist')},
  @{kind='tool';template='iphone/tool';name='NativeTool';input='';files=@('main.m')},
  @{kind='application';template='iphone/application_modern';name='NativeApplication';input="NT`n";files=@('main.m','NTAppDelegate.h','NTAppDelegate.m','NTRootViewController.h','NTRootViewController.m','Resources/Info.plist')}
 )){
  $case=New-NicCase ('create-'+$spec.kind)
  $package='dev.theosmake.'+$spec.name.ToLowerInvariant()
  $row=Invoke-Nic $case $wrapper @('-t',$spec.template,'-n',$spec.name,'-p',$package,'-u','TheosMake Native Test') $spec.input
  $project=Join-Path $case.project $spec.name
  Assert-Nic ($row.stdout -match 'Done\.') 'Native NIC generation did not complete.'
  foreach($leaf in @('Makefile','control','.gitignore')+$spec.files){Assert-Nic (Test-Path -LiteralPath (Join-Path $project $leaf) -PathType Leaf) ('Missing generated '+$spec.kind+' file: '+$leaf)}
  $control=[IO.File]::ReadAllText((Join-Path $project 'control'))
  Assert-Nic ($control.Contains($package) -and $control.Contains('TheosMake Native Test')) 'NIC did not preserve -p/-u values in package metadata.'
  $makefile=[IO.File]::ReadAllText((Join-Path $project 'Makefile'))
  Assert-Nic ($makefile.Contains('$(THEOS)/makefiles/common.mk') -and $makefile.Contains($spec.name)) 'Generated project does not use the standard Theos Makefile.'
  foreach($file in Get-ChildItem -LiteralPath $project -File -Recurse | Where-Object {$_.Extension -in @('.m','.h','.x','.plist') -or $_.Name -in @('Makefile','control')}){Assert-Nic ([IO.File]::ReadAllText($file.FullName) -notmatch '@@[A-Z_]+@@') ('Unexpanded NIC variable: '+$file.FullName)}
  $images=@(@($inventory.templates|Where-Object {$_.name -ceq $spec.template})[0].images)
  foreach($image in $images){$path=Join-Path $project $image.path;Assert-Nic ((Test-Path -LiteralPath $path -PathType Leaf) -and (Get-Item -LiteralPath $path).Length -eq $image.bytes -and (Get-FileHash -LiteralPath $path).Hash -ceq $image.sha256) ('Official NIC image member changed: '+$image.path);Assert-Nic ($image.archiveDeclaredBytes -eq $image.bytes) ('Archive header and parser disagree: '+$image.path)}
  $emptyImages=@($images|Where-Object {$_.bytes -eq 0}).Count
  $nonemptyImages=@($images|Where-Object {$_.bytes -gt 0}).Count
  if($spec.kind -eq 'application'){Assert-Nic ($images.Count -gt 0) 'Official application fixture has no image members to inventory.'}
  # Current official application PNGs are zero-byte placeholders. Matching
  # those files verifies placeholders only; the private fixture below proves
  # preservation of actual image and mixed-newline binary bytes.
  $generated.Add([pscustomobject]@{kind=$spec.kind;template=$spec.template;project=$project;package=$package;officialImageMembersVerified=$images.Count;emptyImagePlaceholders=$emptyImages;nonemptyImageMembers=$nonemptyImages;files=@(Get-NicTree $project)})
 }
 $case=New-NicCase 'build-binary-template'
 $privateArchive=Join-Path $case.root 'native-binary.nic.tar'
 $fixtureRow=Invoke-Nic $case $include @($inspect,'--build-binary-fixture',$privateArchive)
 $binaryFixture=$fixtureRow.stdout|ConvertFrom-Json
 Assert-Nic ($binaryFixture.pngIsGeneratedOnePixelRGBA -eq $true -and $binaryFixture.includesCRLFAndBareLFAndNUL -eq $true) 'Private binary fixture did not include a real PNG and mixed newline/NUL data.'
 Assert-Nic (@($binaryFixture.files).Count -eq 2 -and @($binaryFixture.files|Where-Object {$_.bytes -le 0}).Count -eq 0) 'Binary fixture contains empty files.'
 $case=New-NicCase 'create-binary-resource'
 $null=Invoke-Nic $case $wrapper @('--nic',$privateArchive,'-n','BinaryResources','-p','dev.theosmake.binaryresources','-u','Native Binary Test')
 $binaryProject=Join-Path $case.project 'BinaryResources'
 foreach($file in $binaryFixture.files){
  $path=Join-Path $binaryProject $file.path
  Assert-Nic ((Test-Path -LiteralPath $path -PathType Leaf) -and (Get-Item -LiteralPath $path).Length -eq $file.bytes -and (Get-FileHash -LiteralPath $path).Hash -ceq $file.sha256) ('Nonempty binary NIC resource bytes changed: '+$file.path)
 }
 $pngPath=Join-Path $binaryProject 'Resources/real-pixel.png'
 $png=[IO.File]::ReadAllBytes($pngPath)
 Assert-Nic ($png.Length -gt 8 -and [BitConverter]::ToString($png,0,8) -ceq '89-50-4E-47-0D-0A-1A-0A') 'Generated real PNG signature was changed.'
 $binaryResourceEvidence=[ordered]@{archive=$privateArchive;project=$binaryProject;realPNGAndMixedBinaryFiles=$binaryFixture.files;byteLengthsAndSHA256Preserved=$true;pngSignaturePreserved=$true;scope='Actual nonempty generated PNG and a binary payload containing CRLF, bare LF, NUL, 0x1A, high bytes and all byte values. Official empty image placeholders do not establish this result.'}
 $case=New-NicCase 'windows-default-author'
 $null=Invoke-Nic $case $wrapper @('-t','iphone/tool','-n','DefaultAuthor','-p','dev.theosmake.defaultauthor') "`n"
 Assert-Nic ([IO.File]::ReadAllText((Join-Path $case.project 'DefaultAuthor/control')).Contains('Native NIC User')) 'Native Windows username fallback was not used.'
}catch{$failure=$_}
finally{
 try{$after=@(Get-NicRuntimeInputs);Write-NicJSON (Join-Path $output 'runtime-inputs-after.json') $after;Assert-NicTree $before $after 'Runtime NIC/templates'}catch{$guardFailure=$_.Exception.Message}
 Write-NicJSON (Join-Path $output 'results.json') ([ordered]@{status=$(if($failure -or $guardFailure){'failed'}else{'passed'});runtime=$runtime;nativePerl=$perl;expectedTemplates=$expectedNames;checks=$rows.ToArray();generatedProjects=$generated.ToArray();nonemptyBinaryResourceEvidence=$binaryResourceEvidence;runtimeInputsUnchanged=($null -eq $guardFailure);failure=$(if($failure){$failure.Exception.Message}else{$null});runtimeGuardFailure=$guardFailure;scope='Native Windows NIC parsing, side-effect-free discovery/errors, upstream tweak/tool/application generation, official empty placeholder inventory and separate nonempty binary fixture integrity. No compilation claim.'})
}
if($failure){throw $failure};if($guardFailure){throw $guardFailure}
Write-Host ('Native NIC validation passed: '+$output)
