[CmdletBinding()]
param(
    [string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'),
    [string]$OutputDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) ('.work\integration-'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))),
    [string]$GoExecutable
)
$ErrorActionPreference='Stop'
$project=Split-Path $PSScriptRoot -Parent
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$output=[IO.Path]::GetFullPath($OutputDirectory)
if (Test-Path -LiteralPath $output) { throw 'Use a new output directory so test artifacts cannot be mistaken for fresh results.' }
New-Item -ItemType Directory -Path $output -Force | Out-Null
$integrationGo=if($GoExecutable){(Resolve-Path -LiteralPath $GoExecutable).Path}else{Join-Path $project '.work/tooling/go/bin/go.exe'}
$integrationPrivate=Join-Path $output 'private'
foreach($name in @('home','temp','library')){New-Item -ItemType Directory -Path (Join-Path $integrationPrivate $name) -Force | Out-Null}
$make=Join-Path $runtime 'shims\make.exe'
$helper=Join-Path $runtime 'shims\theosmake.exe'
$utf8=[Text.UTF8Encoding]::new($false)
$checks=[Collections.Generic.List[object]]::new()
function Assert([bool]$Condition,[string]$Message) { if (-not $Condition) { throw $Message } }
function Run-Native([string]$Name,[string]$Directory,[string]$Executable,[string[]]$Arguments,[int]$Expected=0) {
    if($Executable -ieq $make){
        $Arguments+=@(('HOME='+(Join-Path $integrationPrivate 'home').Replace('\','/')),('TMPDIR='+(Join-Path $integrationPrivate 'temp').Replace('\','/')),('THEOS_LIBRARY_PATH='+(Join-Path $integrationPrivate 'library').Replace('\','/')))
    }
    Push-Location $Directory
    try {
        # Windows PowerShell 5.1 turns redirected native stderr into a terminating
        # NativeCommandError under 'Stop'; exit codes are asserted explicitly below.
        $ErrorActionPreference='Continue'
        $timer=[Diagnostics.Stopwatch]::StartNew()
        $lines=@(& $Executable @Arguments 2>&1 | ForEach-Object { $_.ToString() })
        $code=$LASTEXITCODE
        $timer.Stop()
    } finally { Pop-Location }
    $text=$lines -join "`n"
    [IO.File]::WriteAllText((Join-Path $output ($Name+'.log')),$text+"`n",$utf8)
    $checks.Add([ordered]@{name=$Name;exitCode=$code;seconds=[Math]::Round($timer.Elapsed.TotalSeconds,4);arguments=$Arguments;log=$Name+'.log'})
    if ($Expected -eq 0) { Assert ($code -eq 0) "$Name failed ($code): $text" } else { Assert ($code -ne 0) "$Name unexpectedly succeeded" }
    Write-Host "[$Name] exit=$code, $([Math]::Round($timer.Elapsed.TotalSeconds,3))s"
    return $text
}
function Object-Times([string]$Directory) {
    $map=@{}
    Get-ChildItem -LiteralPath (Join-Path $Directory '.theos\obj') -Recurse -Filter '*.o' | ForEach-Object { $map[$_.FullName]=$_.LastWriteTimeUtc.Ticks }
    return $map
}
$originalHome=$env:THEOSMAKE_HOME
$originalPath=$env:PATH
$originalSettings=$env:THEOSMAKE_SETTINGS
try {
    $env:THEOSMAKE_SETTINGS=Join-Path $integrationPrivate 'missing-settings.json'
    # Deliberately stale environment: adjacent runtime must take precedence.
    $env:THEOSMAKE_HOME=Join-Path $output 'missing-runtime'
    $doctor=Run-Native 'doctor' $project $helper @('doctor','--json') | ConvertFrom-Json
    Assert ($doctor.failures -eq 0) 'Doctor reported failures.'
    Assert ($doctor.home -eq $runtime) 'Adjacent runtime did not take precedence.'
    foreach ($name in @('hello-tweak','hello-tool','hello-library','suite','parallel-probe')) {
        $destination=Join-Path $output $name
        New-Item -ItemType Directory -Path $destination | Out-Null
        & robocopy.exe (Join-Path $project "examples\$name") $destination /E /XD .theos packages /NFL /NDL /NJH /NJS /NP | Out-Null
        Assert ($LASTEXITCODE -lt 8) "Could not copy $name fixture"
    }
    $tweak=Join-Path $output 'hello-tweak'
    $null=Run-Native 'tweak-build' $tweak $make @('-j8','COLOR=0')
    $before=Object-Times $tweak
    Assert ($before.Count -eq 2) 'Tweak did not produce the two expected object files.'
    $noop=Run-Native 'tweak-noop' $tweak $make @('-j8','COLOR=0')
    Assert ($noop -notmatch 'Compiling |Preprocessing |Linking ') 'No-op rebuild performed compilation.'
    $after=Object-Times $tweak
    foreach ($key in $before.Keys) { Assert ($before[$key] -eq $after[$key]) 'No-op rebuild changed an object timestamp.' }
    $header=Join-Path $tweak 'Helpers.h'
    [IO.File]::AppendAllText($header,"`n// dependency rebuild probe`n",$utf8)
    $headerTime=[DateTime]::UtcNow.AddSeconds(2)
    [IO.File]::SetLastWriteTimeUtc($header,$headerTime)
    $changed=Run-Native 'tweak-header-change' $tweak $make @('-j8','COLOR=0')
    Assert ($changed -match 'Compiling Helpers.c' -and $changed -match 'Compiling Tweak.x') 'Header dependency did not rebuild both consumers.'
    # Reset future timestamp to avoid forcing all later rebuilds.
    [IO.File]::SetLastWriteTimeUtc($header,[DateTime]::UtcNow.AddSeconds(-1))
    $null=Run-Native 'tweak-package' $tweak $make @('package','FINALPACKAGE=1','COLOR=0','-j8')
    $binary=Join-Path $tweak '.theos\obj\theosmake-standard\NativeHello.dylib'
    $macho=Run-Native 'tweak-macho' $project $helper @('inspect-macho',$binary) | ConvertFrom-Json
    $arch=$macho.architectures[0]
    Assert ($arch.cpu -eq 'CpuArm64' -and $arch.platform -eq 2 -and $arch.signed) 'Incorrect Mach-O platform or signature.'
    Assert ($arch.signature.pageHashesValid) 'Invalid code-signature page hashes.'
    $tampered=Join-Path $output 'tampered.dylib'
    $bytes=[IO.File]::ReadAllBytes($binary)
    $at=[int]$arch.signature.codeLimit-16
    $bytes[$at]=$bytes[$at] -bxor 1
    [IO.File]::WriteAllBytes($tampered,$bytes)
    $tamperResult=Run-Native 'expected-signature-failure' $project $helper @('inspect-macho',$tampered) 1
    Assert ($tamperResult -match 'hash mismatch') 'Signature inspection did not reject tampered code.'
    $symbols=Run-Native 'tweak-symbols' $project (Join-Path $runtime 'toolchain\windows\iphone\bin\nm.exe') @('-u',$binary)
    Assert ($symbols -match '_MSHookMessageEx' -and $symbols -match '_objc_getClass') 'Generated tweak does not contain the hook.'
    $package=Get-ChildItem -LiteralPath (Join-Path $tweak 'packages') -Filter '*.deb' | Select-Object -First 1
    Assert ($null -ne $package) 'No Debian package produced.'
    $deb=Run-Native 'tweak-deb' $project $helper @('inspect-deb',$package.FullName) | ConvertFrom-Json
    Assert (($deb.members -join ',') -eq 'debian-binary,control.tar.gz,data.tar.gz') 'Wrong Debian archive structure.'
    $postinst=@($deb.entries.'control.tar.gz' | Where-Object name -eq './postinst')
    Assert ($postinst.Count -eq 1 -and $postinst[0].mode -eq '0755') 'Maintainer script mode was not preserved.'
    Assert (@($deb.entries.'data.tar.gz' | Where-Object { $_.uid -ne 0 -or $_.gid -ne 0 }).Count -eq 0) 'Package owner is not root.'
    Assert (@($deb.entries.'data.tar.gz' | Where-Object name -eq './usr/share/theosmake/hello.txt').Count -eq 1) 'Layout resource was not staged.'
    $prefix=[IO.File]::ReadAllBytes((Join-Path $tweak '.theos\_\Library\MobileSubstrate\DynamicLibraries\NativeHello.plist'))
    Assert ([Text.Encoding]::ASCII.GetString($prefix,0,8) -eq 'bplist00') 'Release plist was not converted to binary.'

    $rootless=Join-Path $output 'rootless'
    New-Item -ItemType Directory -Path $rootless | Out-Null
    & robocopy.exe (Join-Path $project 'examples\hello-tweak') $rootless /E /XD .theos packages /NFL /NDL /NJH /NJS /NP | Out-Null
    Assert ($LASTEXITCODE -lt 8) 'Copying rootless fixture failed.'
    $null=Run-Native 'rootless-package' $rootless $make @('package','THEOS_PACKAGE_SCHEME=rootless','FINALPACKAGE=1','COLOR=0','-j4')
    $rootlessMachO=Run-Native 'rootless-macho' $rootless $helper @('inspect-macho',(Join-Path $rootless '.theos\obj\theosmake-standard\NativeHello.dylib')) | ConvertFrom-Json
    Assert ($rootlessMachO.architectures[0].libraries -contains '@rpath/CydiaSubstrate.framework/CydiaSubstrate') 'Rootless framework uses the wrong install name.'
    Assert ($rootlessMachO.architectures[0].rpaths -contains '/var/jb/Library/Frameworks') 'Rootless framework search path is missing.'

    foreach ($name in @('hello-tool','hello-library')) {
        $null=Run-Native ($name+'-package') (Join-Path $output $name) $make @('package','FINALPACKAGE=1','COLOR=0','-j8')
    }
    $null=Run-Native 'recursive-build' (Join-Path $output 'suite') $make @('-j8','COLOR=0')

    $null=Run-Native 'parallel-one' (Join-Path $output 'parallel-probe') $make @('probe','-j1','COLOR=0')
    $serial=$checks[$checks.Count-1].seconds
    $null=Run-Native 'parallel-four' (Join-Path $output 'parallel-probe') $make @('probe','-j4','COLOR=0')
    $parallel=$checks[$checks.Count-1].seconds
    Assert ($serial -gt 3.6 -and $parallel -lt $serial*0.7) 'Explicit parallelism did not change task concurrency.'

    # Compile failure must propagate to both the launcher and callers.
    $broken=Join-Path $output 'hello-tool\main.m'
    [IO.File]::AppendAllText($broken,"`n#error THEOSMAKE_EXPECTED_ERROR`n",$utf8)
    $diagnostic=Run-Native 'expected-compile-failure' (Join-Path $output 'hello-tool') $make @('COLOR=0','-j8') 1
    Assert ($diagnostic -match 'THEOSMAKE_EXPECTED_ERROR' -and $diagnostic -match 'main.m:[0-9]+:') 'Source diagnostic was lost.'

    # Invoked by name from CMD, not via a Bash setup script.
    $env:PATH=(Join-Path $runtime 'shims')+';'+$originalPath
    $cmdOutput=Run-Native 'cmd-entry' $tweak $env:ComSpec @('/d','/c','make --version')
    Assert ($cmdOutput -match 'GNU Make 4.4.1') 'CMD did not resolve make.'
    $psOutput=Run-Native 'powershell-entry' $tweak (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') @('-NoProfile','-Command','make --version; exit $LASTEXITCODE')
    Assert ($psOutput -match 'GNU Make 4.4.1') 'PowerShell did not resolve make.'

    $cmdPrivate=' "HOME='+((Join-Path $integrationPrivate 'home').Replace('\','/'))+'" "TMPDIR='+((Join-Path $integrationPrivate 'temp').Replace('\','/'))+'" "THEOS_LIBRARY_PATH='+((Join-Path $integrationPrivate 'library').Replace('\','/'))+'"'
    $cmdBuild=Run-Native 'cmd-real-build' $tweak $env:ComSpec @('/d','/c',('make clean COLOR=0'+$cmdPrivate+' && make -j4 COLOR=1'+$cmdPrivate))
    Assert ($cmdBuild -match 'Compiling Tweak.x' -and $cmdBuild.Contains([string][char]27+'[') -and $cmdBuild.Contains([string][char]0x2026)) 'CMD compilation or ANSI/UTF-8 stage output failed.'
    $psBuild=Run-Native 'powershell-real-package' $tweak (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') @('-NoProfile','-Command',('$OutputEncoding=[Console]::OutputEncoding=New-Object System.Text.UTF8Encoding; make package FINALPACKAGE=1 COLOR=0 -j4'+$cmdPrivate+'; exit $LASTEXITCODE'))
    Assert ($psBuild -match 'NativeHello' -and $psBuild -match 'Signing') 'PowerShell package build failed.'

    $invalid=Join-Path $output 'invalid-package'
    New-Item -ItemType Directory -Path (Join-Path $invalid 'DEBIAN') -Force | Out-Null
    [IO.File]::WriteAllText((Join-Path $invalid 'DEBIAN\control'),"Package: invalid`n",$utf8)
    $invalidOut=Join-Path $output 'invalid.deb'
    $failure=Run-Native 'expected-package-failure' $project $helper @('pack-deb','-b',$invalid,$invalidOut) 1
    Assert ($failure -match 'missing required field' -and -not (Test-Path -LiteralPath $invalidOut)) 'Invalid package was not rejected cleanly.'

    $null=Run-Native 'interrupt-probe-build' $project $integrationGo @('build','-o',(Join-Path $output 'InterruptProbe.exe'),(Join-Path $project 'tools\InterruptProbe.go'))
    $interrupt=Run-Native 'interrupt' $project (Join-Path $output 'InterruptProbe.exe') @($make,(Join-Path $output 'interrupt')) | ConvertFrom-Json
    Assert ($interrupt.exitCode -eq 130 -and $interrupt.descendantsStopped -ge 2 -and -not $interrupt.completed) 'Ctrl+C did not terminate the process tree.'

    $report=[ordered]@{recordedUtc=[DateTime]::UtcNow.ToString('o');runtime=$runtime;checks=$checks;status='passed';scope='Windows host build/package validation; no device execution'}
    [IO.File]::WriteAllText((Join-Path $output 'results.json'),($report | ConvertTo-Json -Depth 10),$utf8)
    Write-Host "Integration passed: $output"
} catch {
    [IO.File]::WriteAllText((Join-Path $output 'results.json'),(@{status='failed';error=$_.Exception.Message;checks=$checks} | ConvertTo-Json -Depth 10),$utf8)
    throw
} finally { $env:THEOSMAKE_HOME=$originalHome; $env:PATH=$originalPath; $env:THEOSMAKE_SETTINGS=$originalSettings }
