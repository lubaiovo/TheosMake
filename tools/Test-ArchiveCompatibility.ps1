[CmdletBinding()]
param(
 [string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'),
 [string]$OutputDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) ('.work/archive-compatibility-'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))),
 [ValidateRange(1,64)][int]$Jobs=4,
 [ValidateSet('both','static')][string[]]$LinkageTypes=@('both','static'),
 [switch]$IncludeRootless
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$project=Split-Path $PSScriptRoot -Parent
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if(Test-Path -LiteralPath $output){throw 'Choose a new archive compatibility output directory.'}
if($output -eq [IO.Path]::GetPathRoot($output).TrimEnd('\') -or $output -eq $runtime -or $output.StartsWith($runtime+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Archive compatibility output must be outside the runtime and not a drive root.'}
if(@($LinkageTypes|Select-Object -Unique).Count -ne $LinkageTypes.Count){throw 'Duplicate linkage modes are not allowed.'}
$fixture=(Resolve-Path -LiteralPath (Join-Path $project 'examples/hello-archive')).Path
$make=Join-Path $runtime 'shims/make.exe';$helper=Join-Path $runtime 'shims/theosmake.exe'
$toolRoot=Join-Path $runtime 'toolchain/windows/iphone/bin'
$ar=Join-Path $toolRoot 'ar.exe';$nm=Join-Path $toolRoot 'nm.exe';$otool=Join-Path $toolRoot 'otool.exe';$lipo=Join-Path $toolRoot 'lipo.exe';$libtool=Join-Path $toolRoot 'libtool.exe'
$commonProgram=Join-Path $PSScriptRoot 'Archive-Compatibility-Common.ps1'
foreach($path in @($make,$helper,$ar,$nm,$otool,$lipo,$libtool,$commonProgram,(Join-Path $runtime 'theos/makefiles/instance/rules.mk'))){if(-not(Test-Path -LiteralPath $path)){throw "Missing real native archive compatibility input: $path"}}
New-Item -ItemType Directory -Path $output | Out-Null
$utf8=[Text.UTF8Encoding]::new($false)
$checks=[Collections.Generic.List[object]]::new()
$caseResults=[Collections.Generic.List[object]]::new()
. $commonProgram
$failure=$null;$guardFailure=$null
function Get-ArchiveMagic([string]$Path){
 $stream=[IO.File]::OpenRead($Path)
 try{$bytes=[byte[]]::new(8);$count=$stream.Read($bytes,0,$bytes.Length);if($count -ne 8){throw 'Archive is shorter than its magic.'};return [BitConverter]::ToString($bytes)}finally{$stream.Dispose()}
}
function Assert-ArchiveExports($Row){
 $text=Read-CompatOutput $Row
 foreach($symbol in @('_NativeArchiveAdd','_NativeArchiveMultiply')){
  Assert-Compat ($text -match ('(?m)^\s*[0-9a-fA-F]+\s+T\s+'+[regex]::Escape($symbol)+'\s*$')) ('Missing defined external symbol '+$symbol)
 }
}
function Get-ArchiveState([string]$Path){
 $file=Get-Item -LiteralPath $Path
 [pscustomobject]@{path=$file.FullName;bytes=$file.Length;sha256=(Get-FileHash -LiteralPath $Path).Hash;lastWriteTimeUtcTicks=$file.LastWriteTimeUtc.Ticks}
}
function Assert-ArchiveMerged($Row,[string]$Reason){
 # Verbose make also echoes the guard recipe when it does not execute lipo.
 # Only the actual stage message, on its own line, proves that it merged.
 Assert-Compat ((Read-CompatOutput $Row) -match '(?m)^==> Merging library NativeArchive\.\.\.\r?$') $Reason
}
function Assert-ArchiveObjectsUnchanged($Before,$After,[string]$Reason){
 Assert-Compat ($Before.Count -eq $After.Count) ($Reason+' (object count)')
 for($index=0;$index -lt $Before.Count;$index++){
  Assert-Compat ($Before[$index].path -ceq $After[$index].path -and $Before[$index].sha256 -ceq $After[$index].sha256 -and $Before[$index].lastWriteTimeUtcTicks -eq $After[$index].lastWriteTimeUtcTicks) $Reason
 }
}
$runtimeBefore=@(Get-CompatTree $runtime -RuntimeTree)
$fixtureBefore=@(Get-CompatTree $fixture)
Write-CompatJSON (Join-Path $output 'runtime-before.json') $runtimeBefore
Write-CompatJSON (Join-Path $output 'fixture-before.json') $fixtureBefore
Write-CompatJSON (Join-Path $output 'configuration.json') ([ordered]@{schema=1;runtime=$runtime;output=$output;fixture=$fixture;linkageTypes=$LinkageTypes;includeRootless=[bool]$IncludeRootless;jobs=$Jobs;testProgram=$PSCommandPath;testProgramSHA256=(Get-FileHash -LiteralPath $PSCommandPath).Hash;commonProgram=$commonProgram;commonProgramSHA256=(Get-FileHash -LiteralPath $commonProgram).Hash;tools=@(foreach($path in @($ar,$nm,$otool,$lipo,$libtool)){[pscustomobject]@{path=$path;sha256=(Get-FileHash -LiteralPath $path).Hash;bytes=(Get-Item -LiteralPath $path).Length}});archiveRule='Standard library.mk invokes TARGET_LIBTOOL -static; CPU archive macro only guards the outer lipo merge against unchanged inputs. No replacement ar build recipe. Actual verbose output must prove static linking and required merge stages.';staticTreeExcludes=@('home/*','tmp/*','theos/.theos/*');scope='Native Windows standard both/static library compile/libtool archive/link/sign/package/noop/header-dependency/missing-output/forced-rebuild verification; no performance or device-execution claim.'})
try{
 foreach($linkage in $LinkageTypes){
  $schemes=@('rootful');if($IncludeRootless){$schemes+='rootless'}
  foreach($scheme in $schemes){
   $caseName=$linkage+'-'+$scheme
   $caseRoot=Join-Path $output $caseName
   $directory=Join-Path $caseRoot 'project'
   foreach($folder in @($directory,(Join-Path $caseRoot 'home'),(Join-Path $caseRoot 'temp'),(Join-Path $caseRoot 'exported-libraries'))){New-Item -ItemType Directory -Path $folder | Out-Null}
   foreach($folder in @('config','cache','data','state')){New-Item -ItemType Directory -Path (Join-Path $caseRoot ('home/'+$folder)) | Out-Null}
   & robocopy.exe $fixture $directory /E /XD .theos packages /NFL /NDL /NJH /NJS /NP | Out-Null
   Assert-Compat ($LASTEXITCODE -lt 8) 'Could not copy hello-archive fixture.'
   $library=Forward-Compat (Join-Path $caseRoot 'exported-libraries')
   $common=@('FINALPACKAGE=1','COLOR=0','messages=yes',('-j'+$Jobs),('NativeArchive_LINKAGE_TYPE='+$linkage),('HOME='+(Forward-Compat (Join-Path $caseRoot 'home'))),('TMPDIR='+(Forward-Compat (Join-Path $caseRoot 'temp'))),('THEOS_LIBRARY_PATH='+$library))
   foreach($pair in @(@('XDG_CONFIG_HOME','config'),@('XDG_CACHE_HOME','cache'),@('XDG_DATA_HOME','data'),@('XDG_STATE_HOME','state'))){$common+=($pair[0]+'='+(Forward-Compat (Join-Path $caseRoot ('home/'+$pair[1]))))}
   $common+=('THEOS_PACKAGE_SCHEME='+$(if($scheme -eq 'rootless'){'rootless'}else{''}))
   $buildRow=Invoke-CompatProcess ($caseName+'-build') $directory $make $common $caseRoot
   $buildText=(Read-CompatOutput $buildRow)+[IO.File]::ReadAllText($buildRow.stderr,[Text.Encoding]::UTF8)
   Assert-Compat ($buildText -match '[/\\]libtool(?:\.exe)?\s+-static\s+-o\s+') 'Actual verbose build did not show the native standard libtool -static invocation.'
   $archive=Join-Path $directory '.theos/obj/NativeArchive.a'
   $sourceArchive=Join-Path $directory '.theos/obj/arm64/NativeArchive.a'
   Assert-Compat (Test-Path -LiteralPath $archive -PathType Leaf) 'Expected real static archive was not generated.'
   $validatedArchive=Join-Path $caseRoot 'validated-build-NativeArchive.a'
   Copy-Item -LiteralPath $archive -Destination $validatedArchive
   $validatedArchiveSHA256=(Get-FileHash -LiteralPath $validatedArchive).Hash
   Assert-Compat ($validatedArchiveSHA256 -ceq (Get-FileHash -LiteralPath $archive).Hash) 'Frozen built archive copy differs.'
   $archsRow=Invoke-CompatProcess ($caseName+'-archive-archs') $directory $lipo @('-archs',$validatedArchive) $caseRoot
   Assert-Compat ((Read-CompatOutput $archsRow).Trim() -ceq 'arm64') 'Archive must contain exactly the arm64 architecture.'
   $nativeArchive=$validatedArchive
   $originalMagic=Get-ArchiveMagic $validatedArchive
   if($originalMagic -cne '21-3C-61-72-63-68-3E-0A'){
    Assert-Compat ($originalMagic.Substring(0,11) -cin @('CA-FE-BA-BE','BE-BA-FE-CA','CA-FE-BA-BF','BF-BA-FE-CA')) 'Archive is neither a normal archive nor a Mach-O universal container.'
    $nativeArchive=Join-Path $caseRoot 'NativeArchive.arm64.a'
    $null=Invoke-CompatProcess ($caseName+'-thin-archive') $directory $lipo @($validatedArchive,'-thin','arm64','-output',$nativeArchive) $caseRoot
   }
   Assert-Compat ((Get-ArchiveMagic $nativeArchive) -ceq '21-3C-61-72-63-68-3E-0A') 'Native arch slice is not a real archive.'
   $membersRow=Invoke-CompatProcess ($caseName+'-archive-members') $directory $ar @('t',$nativeArchive) $caseRoot
   $members=@((Read-CompatOutput $membersRow) -split '\r?\n' | Where-Object {$_ -ne ''})
   $objectMembers=@($members|Where-Object {$_ -match '\.o$'})
   $otherMembers=@($members|Where-Object {$_ -notmatch '\.o$' -and $_ -cnotin @('__.SYMDEF','__.SYMDEF SORTED')})
   Assert-Compat ($objectMembers.Count -eq 2 -and @($objectMembers|Select-Object -Unique).Count -eq 2 -and $otherMembers.Count -eq 0) 'Archive member list differs from the two C objects and an optional symbol table.'
   foreach($stem in @('Add','Multiply')){Assert-Compat (@($objectMembers|Where-Object {$_ -match ('^'+$stem+'\.c(?:\.[^.]+)?\.o$')}).Count -eq 1) ('Missing expected archive member '+$stem)}
   $archiveSymbolsRow=Invoke-CompatProcess ($caseName+'-archive-symbols') $directory $nm @('-g','-U',$nativeArchive) $caseRoot
   Assert-ArchiveExports $archiveSymbolsRow
   $memberResults=@(for($index=0;$index -lt $objectMembers.Count;$index++){
    $member=$objectMembers[$index]
    Assert-Compat ($member -notmatch '[/\\:]') 'Unexpected path in the archive member name.'
    $extractRow=Invoke-CompatProcess ($caseName+'-member-'+$index+'-extract') $directory $ar @('p',$nativeArchive,$member) $caseRoot
    $objectPath=$extractRow.stdout
    Assert-Compat ((Get-Item -LiteralPath $objectPath).Length -gt 0) 'Native ar produced an empty object.'
    $otoolRow=Invoke-CompatProcess ($caseName+'-member-'+$index+'-otool') $directory $otool @('-hv',$objectPath) $caseRoot
    $headerText=Read-CompatOutput $otoolRow
    Assert-Compat ($headerText -match '\bARM64\b' -and $headerText -match '\bOBJECT\b') 'Native LLVM otool did not identify an ARM64 OBJECT.'
    $inspectionRow=Invoke-CompatProcess ($caseName+'-member-'+$index+'-macho') $directory $helper @('inspect-macho',$objectPath) $caseRoot
    $inspection=Read-CompatOutput $inspectionRow | ConvertFrom-Json
    Assert-Compat (@($inspection.architectures).Count -eq 1) 'Archive member is not a single object.'
    $arch=$inspection.architectures[0]
    Assert-Compat ($arch.cpu -ceq 'CpuArm64' -and $arch.type -ceq 'Obj' -and $arch.platform -eq 2 -and $arch.minimumOS -ceq '14.0.0' -and $arch.signed -eq $false) 'Archive member architecture/type/platform differs.'
    [pscustomobject]@{name=$member;extracted=$objectPath;sha256=(Get-FileHash -LiteralPath $objectPath).Hash;machO=$inspection;nativeOtoolLog=$otoolRow.stdout}
   })
   $dynamic=Join-Path $directory '.theos/obj/NativeArchive.dylib'
   $dynamicInspection=$null
   if($linkage -eq 'both'){
    Assert-Compat (Test-Path -LiteralPath $dynamic -PathType Leaf) 'Both linkage did not produce a dynamic library.'
    $dynamicRow=Invoke-CompatProcess ($caseName+'-dynamic-macho') $directory $helper @('inspect-macho',$dynamic) $caseRoot
    $dynamicInspection=Assert-CompatMachO $dynamicRow 'Dylib'
    $dynamicSymbolsRow=Invoke-CompatProcess ($caseName+'-dynamic-symbols') $directory $nm @('-g','-U',$dynamic) $caseRoot
    Assert-ArchiveExports $dynamicSymbolsRow
   }else{Assert-Compat (-not(Test-Path -LiteralPath $dynamic)) 'Static-only linkage unexpectedly produced a dynamic library.'}
   $null=Invoke-CompatProcess ($caseName+'-package') $directory $make (@('package')+$common) $caseRoot
   $prefix=if($scheme -eq 'rootless'){'/var/jb'}else{''}
   $installed=$prefix+'/usr/lib'
   $stagedRoot=Join-Path $directory ('.theos/_'+$installed)
   $exportedRoot=Join-Path $caseRoot 'exported-libraries'
   if($scheme -eq 'rootless'){$exportedRoot=Join-Path $exportedRoot 'iphone/rootless'}
   $expectedLibraries=@('NativeArchive.a');if($linkage -eq 'both'){$expectedLibraries+='NativeArchive.dylib'}
   foreach($leaf in $expectedLibraries){
    $original=Join-Path (Join-Path $directory '.theos/obj') $leaf
    foreach($copy in @((Join-Path $stagedRoot $leaf),(Join-Path $exportedRoot $leaf))){Assert-Compat ((Test-Path -LiteralPath $copy -PathType Leaf) -and (Get-FileHash -LiteralPath $copy).Hash -ceq (Get-FileHash -LiteralPath $original).Hash) ('Staged/private library bytes differ: '+$leaf)}
   }
   $packages=@(Get-ChildItem -LiteralPath (Join-Path $directory 'packages') -Filter '*.deb' -File)
   Assert-Compat ($packages.Count -eq 1) 'Expected one real Debian package.'
   $debRow=Invoke-CompatProcess ($caseName+'-deb') $directory $helper @('inspect-deb',$packages[0].FullName) $caseRoot
   $deb=Read-CompatOutput $debRow | ConvertFrom-Json
   Assert-Compat (($deb.members -join ',') -ceq 'debian-binary,control.tar.gz,data.tar.gz' -and $deb.control.package -ceq 'dev.theosmake.nativearchive') 'Archive Debian package identity or structure differs.'
   $entries=@($deb.entries.'data.tar.gz')
   Assert-Compat (@($entries|Where-Object {$_.uid -ne 0 -or $_.gid -ne 0}).Count -eq 0) 'Archive package owners are not root.'
   foreach($leaf in $expectedLibraries){Assert-Compat (@($entries|Where-Object {$_.name -ceq ('.'+$installed+'/'+$leaf)}).Count -eq 1) ('Expected one packaged library '+$leaf)}
   if($linkage -eq 'static'){Assert-Compat (@($entries|Where-Object {$_.name -like '*.dylib'}).Count -eq 0) 'Static-only package unexpectedly contains a dylib.'}
   $objectsBefore=@(Get-CompatObjects $directory)
   Assert-Compat ($objectsBefore.Count -eq 2) 'Expected two original object files.'
   $archiveBeforeHash=(Get-FileHash -LiteralPath $archive).Hash
   $archiveBeforeTime=(Get-Item -LiteralPath $archive).LastWriteTimeUtc.Ticks
   $noopRow=Invoke-CompatProcess ($caseName+'-noop') $directory $make $common $caseRoot
   $noopText=(Read-CompatOutput $noopRow)+[IO.File]::ReadAllText($noopRow.stderr,[Text.Encoding]::UTF8)
   Assert-Compat ($noopText -notmatch 'Compiling |Preprocessing |Linking |Signing |[/\\]libtool(?:\.exe)?\s+-static\s+-o\s+') 'No-op archive build compiled, linked or signed again.'
   $objectsAfter=@(Get-CompatObjects $directory)
   Assert-Compat ($objectsAfter.Count -eq $objectsBefore.Count) 'No-op object count changed.'
   for($i=0;$i -lt $objectsBefore.Count;$i++){Assert-Compat ($objectsBefore[$i].path -ceq $objectsAfter[$i].path -and $objectsBefore[$i].sha256 -ceq $objectsAfter[$i].sha256 -and $objectsBefore[$i].lastWriteTimeUtcTicks -eq $objectsAfter[$i].lastWriteTimeUtcTicks) 'No-op archive object bytes or timestamps changed.'}
   Assert-Compat ((Get-FileHash -LiteralPath $archive).Hash -ceq $archiveBeforeHash -and (Get-Item -LiteralPath $archive).LastWriteTimeUtc.Ticks -eq $archiveBeforeTime) 'No-op archive contents or timestamp changed.'
   Assert-Compat ($noopText -notmatch '(?m)^==> Merging library NativeArchive') 'No-op archive build unexpectedly merged.'
   $sourceBeforeHeader=Get-ArchiveState $sourceArchive
   $header=Join-Path $directory 'NativeArchive.h'
   [IO.File]::AppendAllText($header,"`n// Owned dependency rebuild verification.`n",$utf8)
   [IO.File]::SetLastWriteTimeUtc($header,[DateTime]::UtcNow.AddSeconds(2))
   $headerRow=Invoke-CompatProcess ($caseName+'-header-change') $directory $make $common $caseRoot
   [IO.File]::SetLastWriteTimeUtc($header,[DateTime]::UtcNow.AddSeconds(-1))
   $headerText=Read-CompatOutput $headerRow
   $changedObjects=@(Get-CompatObjects $directory)
   Assert-Compat ($changedObjects.Count -eq 2) 'Header change object count differs.'
   foreach($stem in @('Add','Multiply')){Assert-Compat ($headerText -match ('Compiling '+$stem+'\.c')) ('Header did not recompile '+$stem+'.c')}
   for($i=0;$i -lt $objectsBefore.Count;$i++){Assert-Compat ($objectsBefore[$i].path -ceq $changedObjects[$i].path -and $objectsBefore[$i].lastWriteTimeUtcTicks -ne $changedObjects[$i].lastWriteTimeUtcTicks) 'Shared header did not rebuild both archive objects.'}
   Assert-ArchiveMerged $headerRow 'Header change rebuilt objects but did not actually merge the top-level archive.'
   $sourceAfterHeader=Get-ArchiveState $sourceArchive
   $archiveAfterHeader=Get-ArchiveState $archive
   Assert-Compat ($sourceAfterHeader.lastWriteTimeUtcTicks -gt $sourceBeforeHeader.lastWriteTimeUtcTicks -and $archiveAfterHeader.lastWriteTimeUtcTicks -gt $archiveBeforeTime) 'Header change did not update source and top-level archive timestamps.'

   # Delete only the owned top-level output. Recursive FORCE must check inputs,
   # regenerate this output, and leave all up-to-date objects/slices untouched.
   $resolvedArchive=(Resolve-Path -LiteralPath $archive).Path
   $ownedProject=(Resolve-Path -LiteralPath $directory).Path.TrimEnd('\')
   Assert-Compat ($resolvedArchive.StartsWith($ownedProject+'\',[StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($resolvedArchive) -ceq 'NativeArchive.a') 'Refusing to delete an archive outside the owned fixture copy.'
   Remove-Item -LiteralPath $resolvedArchive
   Assert-Compat (-not(Test-Path -LiteralPath $archive)) 'Owned top-level archive was not deleted.'
   $regenerateRow=Invoke-CompatProcess ($caseName+'-missing-output') $directory $make $common $caseRoot
   Assert-Compat (Test-Path -LiteralPath $archive -PathType Leaf) 'Missing top-level archive did not regenerate.'
   Assert-ArchiveMerged $regenerateRow 'Missing top-level archive did not actually invoke the merge stage.'
   Assert-Compat ((Read-CompatOutput $regenerateRow) -notmatch '(?m)^==> (?:Compiling |Preprocessing |Linking static library )') 'Deleting only the top-level archive unnecessarily rebuilt objects or source archive.'
   $objectsAfterRegenerate=@(Get-CompatObjects $directory)
   Assert-ArchiveObjectsUnchanged $changedObjects $objectsAfterRegenerate 'Deleting the top-level archive changed object bytes or timestamps.'
   $sourceAfterRegenerate=Get-ArchiveState $sourceArchive
   $archiveAfterRegenerate=Get-ArchiveState $archive
   Assert-Compat ($sourceAfterRegenerate.sha256 -ceq $sourceAfterHeader.sha256 -and $sourceAfterRegenerate.lastWriteTimeUtcTicks -eq $sourceAfterHeader.lastWriteTimeUtcTicks) 'Top-level regeneration changed the up-to-date source archive.'
   Assert-Compat ($archiveAfterRegenerate.sha256 -ceq $archiveAfterHeader.sha256) 'Regenerated top-level archive bytes differ from the same input archive.'

   # -B must propagate through the recursive make and rebuild the input slice;
   # its new timestamp must make the guarded outer merge run as well.
   $forcedRow=Invoke-CompatProcess ($caseName+'-forced') $directory $make (@('-B')+$common) $caseRoot
   $forcedText=Read-CompatOutput $forcedRow
   foreach($stem in @('Add','Multiply')){Assert-Compat ($forcedText -match ('(?m)^==> Compiling '+$stem+'\.c \(arm64\)\.\.\.\r?$')) ('make -B did not actually recompile '+$stem+'.c')}
   Assert-Compat ($forcedText -match '(?m)^==> Linking static library NativeArchive \(arm64\)\.\.\.\r?$') 'make -B did not rebuild the source archive with the static linker.'
   Assert-ArchiveMerged $forcedRow 'make -B rebuilt the source archive but did not merge the top-level archive.'
   $forcedObjects=@(Get-CompatObjects $directory)
   Assert-Compat ($forcedObjects.Count -eq $objectsAfterRegenerate.Count) 'make -B changed the object count.'
   for($i=0;$i -lt $forcedObjects.Count;$i++){Assert-Compat ($forcedObjects[$i].path -ceq $objectsAfterRegenerate[$i].path -and $forcedObjects[$i].lastWriteTimeUtcTicks -gt $objectsAfterRegenerate[$i].lastWriteTimeUtcTicks) 'make -B did not update both object timestamps.'}
   $sourceAfterForced=Get-ArchiveState $sourceArchive
   $archiveAfterForced=Get-ArchiveState $archive
   Assert-Compat ($sourceAfterForced.lastWriteTimeUtcTicks -gt $sourceAfterRegenerate.lastWriteTimeUtcTicks -and $archiveAfterForced.lastWriteTimeUtcTicks -gt $archiveAfterRegenerate.lastWriteTimeUtcTicks) 'make -B did not update source and top-level archive timestamps.'

   $finalNoopRow=Invoke-CompatProcess ($caseName+'-final-noop') $directory $make $common $caseRoot
   Assert-Compat ((Read-CompatOutput $finalNoopRow) -notmatch '(?m)^==> (?:Compiling |Preprocessing |Linking |Linking static |Signing |Merging )') 'Final no-op unexpectedly rebuilt or merged.'
   Assert-ArchiveObjectsUnchanged $forcedObjects @(Get-CompatObjects $directory) 'Final no-op changed object bytes or timestamps.'
   $sourceAfterFinalNoop=Get-ArchiveState $sourceArchive
   $archiveAfterFinalNoop=Get-ArchiveState $archive
   Assert-Compat ($sourceAfterFinalNoop.sha256 -ceq $sourceAfterForced.sha256 -and $sourceAfterFinalNoop.lastWriteTimeUtcTicks -eq $sourceAfterForced.lastWriteTimeUtcTicks -and $archiveAfterFinalNoop.sha256 -ceq $archiveAfterForced.sha256 -and $archiveAfterFinalNoop.lastWriteTimeUtcTicks -eq $archiveAfterForced.lastWriteTimeUtcTicks) 'Final no-op changed source or top-level archive bytes/timestamps.'
   $caseResults.Add([pscustomobject]@{linkageType=$linkage;scheme=$scheme;status='passed';standardInclude='library.mk';actualLibtoolStaticCommandObserved=$true;archive=$archive;finalArchiveSHA256=$archiveAfterFinalNoop.sha256;validatedBuildArchive=$validatedArchive;validatedBuildArchiveSHA256=$validatedArchiveSHA256;postPackageArchiveSHA256=$archiveBeforeHash;archiveMembers=$memberResults;nativeArchiveValidation=$nativeArchive;dynamic=$dynamic;dynamicInspectionAtInitialBuild=$dynamicInspection;package=$packages[0].FullName;packageSHA256=(Get-FileHash -LiteralPath $packages[0].FullName).Hash;packageLibraries=$expectedLibraries;packageInstallDirectory=$installed;privateLibraryPath=$library;noopObjectsAndArchiveUnchanged=$true;sharedHeaderRebuiltBothObjects=$true;sharedHeaderMergedArchive=$true;missingTopLevelOutputRegeneratedWithoutCompile=$true;forcedBuildRebuiltObjectsSourceArchiveAndMerge=$true;finalNoopObjectsAndArchivesUnchanged=$true;archiveUpdateEvidence=[ordered]@{sourceBeforeHeader=$sourceBeforeHeader;sourceAfterHeader=$sourceAfterHeader;archiveAfterHeader=$archiveAfterHeader;sourceAfterRegenerate=$sourceAfterRegenerate;archiveAfterRegenerate=$archiveAfterRegenerate;sourceAfterForced=$sourceAfterForced;archiveAfterForced=$archiveAfterForced;sourceAfterFinalNoop=$sourceAfterFinalNoop;archiveAfterFinalNoop=$archiveAfterFinalNoop}})
  }
 }
}catch{$failure=$_}
finally{
 try{
  $runtimeAfter=@(Get-CompatTree $runtime -RuntimeTree)
  $fixtureAfter=@(Get-CompatTree $fixture)
  Write-CompatJSON (Join-Path $output 'runtime-after.json') $runtimeAfter
  Write-CompatJSON (Join-Path $output 'fixture-after.json') $fixtureAfter
  Assert-CompatTree $runtimeBefore $runtimeAfter 'Runtime static tree'
  Assert-CompatTree $fixtureBefore $fixtureAfter 'Original archive fixture'
 }catch{$guardFailure=$_.Exception.Message}
 Write-CompatJSON (Join-Path $output 'results.json') ([ordered]@{schema=1;status=$(if($failure -or $guardFailure){'failed'}else{'passed'});recordedUtc=[DateTime]::UtcNow.ToString('o');runtime=$runtime;cases=$caseResults.ToArray();checks=$checks.ToArray();failure=$(if($failure){$failure.Exception.Message}else{$null});runtimeOrFixtureGuardFailure=$guardFailure;runtimeStaticTreeUnchanged=($null -eq $guardFailure);scope='Standard Theos both/static archive and dynamic library functionality. No arbitrary Makefile, device-execution or speedup conclusion.'})
}
if($failure){throw $failure}
if($guardFailure){throw $guardFailure}
Write-Host ('Archive compatibility passed: '+$output)
