[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$ToolRuntimeDirectory,
    [Parameter(Mandatory=$true)][string]$OutputDirectory
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$tools=(Resolve-Path -LiteralPath $ToolRuntimeDirectory).Path
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if(Test-Path -LiteralPath $output){throw 'Use a new private Substrate test directory.'}
if($output -eq [IO.Path]::GetPathRoot($output).TrimEnd('\') -or $output.StartsWith($tools+'\',[StringComparison]::OrdinalIgnoreCase)){throw 'Substrate fixture must be outside the input tool runtime.'}
$project=Split-Path $PSScriptRoot -Parent
$source=Join-Path $project 'native/substrate-stubs'
$lock=Get-Content -LiteralPath (Join-Path $source 'source.lock.json') -Raw|ConvertFrom-Json
$symbols=@($lock.symbols)
$compiler=Join-Path $tools 'toolchain/windows/iphone/bin/clang.exe'
$linker=Join-Path $tools 'toolchain/windows/iphone/bin/ld64.lld.real.exe'
$helper=Join-Path $tools 'shims/theosmake.exe'
$nm=Join-Path $tools 'toolchain/windows/iphone/bin/nm.exe'
foreach($file in @($compiler,$linker,$helper,$nm)){if(-not(Test-Path -LiteralPath $file -PathType Leaf)){throw ('Required native test tool missing: '+$file)}}
$utf8=[Text.UTF8Encoding]::new($false)
$rows=[Collections.Generic.List[object]]::new()
$guards=[Collections.Generic.List[object]]::new()
$packages=[Collections.Generic.List[object]]::new()
$commands=[Collections.Generic.List[object]]::new()
$started=[DateTime]::UtcNow.ToString('o')
New-Item -ItemType Directory -Path $output | Out-Null
$fixture=Join-Path $output 'runtime'
foreach($relative in @('theos/vendor/lib/CydiaSubstrate.framework','theos/vendor/lib/iphone/rootless/CydiaSubstrate.framework')){New-Item -ItemType Directory -Path (Join-Path $fixture $relative) -Force|Out-Null}
New-Item -ItemType Directory -Path (Join-Path $fixture 'theos/makefiles/master') -Force|Out-Null
Copy-Item -LiteralPath (Join-Path $tools 'theos/makefiles/master/rules.mk') -Destination (Join-Path $fixture 'theos/makefiles/master/rules.mk')
[IO.File]::WriteAllText((Join-Path $fixture '.theosmake-runtime.json'),'{"version":"0.1.4-dev","backend":"win32"}',$utf8)
function Invoke-SubstrateTool([string]$Name,[string]$Executable,[string[]]$Arguments,[switch]$ExpectFailure){
    $info=[Diagnostics.ProcessStartInfo]::new()
    $info.FileName=$Executable;$info.WorkingDirectory=$output;$info.UseShellExecute=$false;$info.CreateNoWindow=$true
    $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
    foreach($key in @($info.Environment.Keys)){
        if($key -like 'THEOSMAKE_*' -or $key -in @('CL','_CL_','LINK','_LINK_','CCC_OVERRIDE_OPTIONS','CPATH','C_INCLUDE_PATH','CPLUS_INCLUDE_PATH','OBJC_INCLUDE_PATH','LIBRARY_PATH','CLANG_CONFIG_FILE_SYSTEM_DIR','CLANG_CONFIG_FILE_USER_DIR')){$info.Environment.Remove($key)|Out-Null}
    }
    foreach($argument in $Arguments){$info.ArgumentList.Add($argument)}
    $process=[Diagnostics.Process]::new();$process.StartInfo=$info
    try{
        if(-not $process.Start()){throw 'Could not start native Substrate probe.'}
        $outTask=$process.StandardOutput.ReadToEndAsync();$errTask=$process.StandardError.ReadToEndAsync()
        if(-not $process.WaitForExit(60000)){$process.Kill($true);throw 'Native Substrate probe exceeded 60 seconds.'}
        $stdout=$outTask.GetAwaiter().GetResult();$stderr=$errTask.GetAwaiter().GetResult();$exit=$process.ExitCode
    }finally{$process.Dispose()}
    [IO.File]::WriteAllText((Join-Path $output ($Name+'.stdout.log')),$stdout,$utf8)
    [IO.File]::WriteAllText((Join-Path $output ($Name+'.stderr.log')),$stderr,$utf8)
    $commands.Add([ordered]@{name=$Name;executable=$Executable;executableSHA256=(Get-FileHash -LiteralPath $Executable).Hash;arguments=$Arguments;exitCode=$exit;stdout=$stdout;stderr=$stderr})
    if($ExpectFailure){if($exit -eq 0){throw ('Expected unresolved-symbol rejection: '+$Name)}}elseif($exit -ne 0){throw ('Native probe failed '+$Name+': '+$stderr)}
    return [pscustomobject]@{stdout=$stdout;stderr=$stderr;exitCode=$exit}
}
try{
    # Start with the exact old known placeholder to exercise safe removal.
    foreach($relative in @('theos/vendor/lib/CydiaSubstrate.framework/CydiaSubstrate','theos/vendor/lib/iphone/rootless/CydiaSubstrate.framework/CydiaSubstrate')){
        $old=Join-Path $tools $relative
        if(Test-Path -LiteralPath $old){Copy-Item -LiteralPath $old -Destination (Join-Path $fixture $relative)}
    }
    & (Join-Path $PSScriptRoot 'Repair-SubstrateSdk.ps1') -RuntimeDirectory $fixture
    $first=@(Get-ChildItem -LiteralPath $fixture -Recurse -File |ForEach-Object {[pscustomobject]@{path=$_.FullName.Substring($fixture.Length+1);sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}})
    & (Join-Path $PSScriptRoot 'Repair-SubstrateSdk.ps1') -RuntimeDirectory $fixture
    $second=@(Get-ChildItem -LiteralPath $fixture -Recurse -File |ForEach-Object {[pscustomobject]@{path=$_.FullName.Substring($fixture.Length+1);sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}})
    if(($first|ConvertTo-Json -Depth 4) -cne ($second|ConvertTo-Json -Depth 4)){throw 'Substrate repair is not idempotent.'}
    $masterBody=[IO.File]::ReadAllText((Join-Path $fixture 'theos/makefiles/master/rules.mk'))
    if($masterBody -notmatch [regex]::Escape('$(call __exists,$(THEOS_VENDOR_LIBRARY_PATH)/CydiaSubstrate.framework/CydiaSubstrate.tbd)')){throw 'Master vendor preflight still requires a placeholder binary.'}
    foreach($guard in @('installed','older-version','unknown-binary')){
        $guardRoot=Join-Path $output ('guard-'+$guard)
        New-Item -ItemType Directory -Path $guardRoot|Out-Null
        $guardMarker=Join-Path $guardRoot '.theosmake-runtime.json'
        [IO.File]::WriteAllText($guardMarker,$(if($guard -eq 'older-version'){'{"version":"0.1.2-dev"}'}else{'{"version":"0.1.4-dev"}'}),$utf8)
        if($guard -eq 'installed'){[IO.File]::WriteAllText((Join-Path $guardRoot '.theosmake-install.json'),'{}',$utf8)}
        if($guard -eq 'unknown-binary'){
            foreach($relative in @('theos/vendor/lib/CydiaSubstrate.framework','theos/vendor/lib/iphone/rootless/CydiaSubstrate.framework','theos/makefiles/master')){New-Item -ItemType Directory -Path (Join-Path $guardRoot $relative) -Force|Out-Null}
            Copy-Item -LiteralPath (Join-Path $tools 'theos/makefiles/master/rules.mk') -Destination (Join-Path $guardRoot 'theos/makefiles/master/rules.mk')
            [IO.File]::WriteAllText((Join-Path $guardRoot 'theos/vendor/lib/CydiaSubstrate.framework/CydiaSubstrate'),'unknown user implementation',$utf8)
        }
        $guardBefore=@(Get-ChildItem -LiteralPath $guardRoot -Recurse -Force -File|ForEach-Object {[ordered]@{path=$_.FullName.Substring($guardRoot.Length+1);sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}})|ConvertTo-Json -Depth 4
        $rejected=$false
        try{& (Join-Path $PSScriptRoot 'Repair-SubstrateSdk.ps1') -RuntimeDirectory $guardRoot}catch{$rejected=$true}
        $guardAfter=@(Get-ChildItem -LiteralPath $guardRoot -Recurse -Force -File|ForEach-Object {[ordered]@{path=$_.FullName.Substring($guardRoot.Length+1);sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}})|ConvertTo-Json -Depth 4
        if(-not $rejected -or $guardBefore -cne $guardAfter){throw ('Repair guard failed or modified rejected fixture: '+$guard)}
        $guards.Add([ordered]@{case=$guard;rejected=$true;filesUnchanged=$true})
    }
    $declarations=@($symbols|ForEach-Object {'extern void '+$_.Substring(1)+'(void);'})
    $references=@($symbols|ForEach-Object {'    (void *)&'+$_.Substring(1)+','})
    $probe=($declarations+@('__attribute__((used,visibility("default"))) void *theosmake_all_substrate_api[] = {')+$references+@('};','')) -join "`n"
    $input=Join-Path $output 'all-eleven.c';[IO.File]::WriteAllText($input,$probe,$utf8)
    $object=Join-Path $output 'all-eleven.o'
    Invoke-SubstrateTool 'compile-all-eleven' $compiler @('-target','arm64-apple-ios14.0','-ffreestanding','-fno-stack-protector','-O2','-c',$input,'-o',$object)|Out-Null
    $undefined=Invoke-SubstrateTool 'object-undefined' $nm @('-u',$object)
    foreach($symbol in $symbols){if($undefined.stdout -notmatch ('(?m)\b'+[regex]::Escape($symbol)+'\s*$')){throw ('Probe failed to reference '+$symbol)}}
    $negative=Join-Path $output 'undeclared.c'
    [IO.File]::WriteAllText($negative,'extern void TheosMakeMissingSubstrateAPI(void); void (*theosmake_undeclared_api)(void) = TheosMakeMissingSubstrateAPI;'+"`n",$utf8)
    $negativeObject=Join-Path $output 'undeclared.o'
    Invoke-SubstrateTool 'compile-undeclared' $compiler @('-target','arm64-apple-ios14.0','-ffreestanding','-fno-stack-protector','-O2','-c',$negative,'-o',$negativeObject)|Out-Null
    foreach($scheme in @('rootful','rootless')){
        $library=Join-Path $fixture $(if($scheme -eq 'rootful'){'theos/vendor/lib'}else{'theos/vendor/lib/iphone/rootless'})
        $expectedName=if($scheme -eq 'rootful'){'/Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate'}else{'@rpath/CydiaSubstrate.framework/CydiaSubstrate'}
        foreach($entry in @('framework','library')){
            $name=$scheme+'-'+$entry
            $target=Join-Path $output ($name+'.dylib')
            $lookup=if($entry -eq 'framework'){@(('-F'+$library),'-framework','CydiaSubstrate')}else{@(('-L'+$library),'-lsubstrate')}
            $arguments=@('-flavor','darwin','-dylib','-arch','arm64','-platform_version','ios','14.0','16.5','-undefined','error','-install_name',('@rpath/'+$name+'.dylib'),'-o',$target,$object)+$lookup
            if($scheme -eq 'rootless'){$arguments+=@('-rpath','/var/jb/Library/Frameworks','-rpath','@loader_path/.jbroot/Library/Frameworks')}
            Invoke-SubstrateTool ($name+'-link') $linker $arguments|Out-Null
            $inspection=Invoke-SubstrateTool ($name+'-inspect') $helper @('inspect-macho',$target)
            $macho=$inspection.stdout|ConvertFrom-Json
            if($macho.architectures.Count -ne 1 -or $macho.architectures[0].cpu -cne 'CpuArm64' -or @($macho.architectures[0].libraries|Where-Object {$_ -ceq $expectedName}).Count -ne 1){throw ('Wrong linked install-name: '+$name)}
            $imports=Invoke-SubstrateTool ($name+'-imports') $nm @('-u',$target)
            $defined=Invoke-SubstrateTool ($name+'-definitions') $nm @('--defined-only',$target)
            foreach($symbol in $symbols){
                if($imports.stdout -notmatch ('(?m)\b'+[regex]::Escape($symbol)+'\s*$')){throw ('Linked dylib did not retain external import '+$symbol)}
                if($defined.stdout -match ('(?m)\b'+[regex]::Escape($symbol)+'\s*$')){throw ('Link declaration became an implementation: '+$symbol)}
            }
            $failureArgs=@('-flavor','darwin','-dylib','-arch','arm64','-platform_version','ios','14.0','16.5','-undefined','error','-o',(Join-Path $output ($name+'-must-fail.dylib')),$negativeObject)+$lookup
            $failure=Invoke-SubstrateTool ($name+'-reject-undeclared') $linker $failureArgs -ExpectFailure
            if($failure.stderr -notmatch 'TheosMakeMissingSubstrateAPI'){throw 'Negative link failed for an unrelated reason.'}
            $rows.Add([ordered]@{scheme=$scheme;lookup=$entry;allElevenLinked=$true;allElevenRemainUndefinedImports=$true;definesNoSubstrateImplementation=$true;expectedDependency=$expectedName;negativeUndeclaredSymbolRejected=$true;outputSHA256=(Get-FileHash -LiteralPath $target).Hash;inspection=$macho})
            Write-Host ('[Substrate] '+$name+': all 11 imports linked; missing API rejected')
        }
    }
    $stubFiles=@(Get-ChildItem -LiteralPath $fixture -Recurse -File -Filter '*.tbd')
    if($stubFiles.Count -ne 4 -or @(Get-ChildItem -LiteralPath $fixture -Recurse -File|Where-Object {$_.Name -ceq 'CydiaSubstrate'}).Count -ne 0){throw 'Expected exactly four text stubs and no framework executable.'}
    foreach($scheme in @('rootful','rootless')){
        $staging=Join-Path $output ('stage-'+$scheme)
        $relative=if($scheme -eq 'rootful'){'usr/lib/SubstrateContract.dylib'}else{'var/jb/usr/lib/SubstrateContract.dylib'}
        New-Item -ItemType Directory -Path (Join-Path $staging 'DEBIAN'),(Split-Path (Join-Path $staging $relative) -Parent) -Force|Out-Null
        $control=@('Package: dev.theosmake.test.substrate-contract','Version: 0.1.4','Architecture: iphoneos-arm64','Name: Substrate link declaration test','Description: Isolated probe; no hook runtime is bundled','Maintainer: TheosMake','','') -join "`n"
        [IO.File]::WriteAllText((Join-Path $staging 'DEBIAN/control'),$control,$utf8)
        Copy-Item -LiteralPath (Join-Path $output ($scheme+'-framework.dylib')) -Destination (Join-Path $staging $relative)
        $deb=Join-Path $output ($scheme+'.deb')
        Invoke-SubstrateTool ($scheme+'-pack') $helper @('pack-deb','-b',$staging,$deb)|Out-Null
        $inspection=Invoke-SubstrateTool ($scheme+'-inspect-deb') $helper @('inspect-deb',$deb)
        $parsed=$inspection.stdout|ConvertFrom-Json
        $entries=@($parsed.entries.'data.tar.gz')
        $files=@($entries|Where-Object {$_.type -eq 48})
        if($files.Count -ne 1 -or $files[0].name -cne ('./'+$relative) -or @($entries|Where-Object {$_.name -match 'CydiaSubstrate|libsubstrate|\.tbd$'}).Count -ne 0){throw 'Test package contains a Substrate link declaration or unexpected payload.'}
        $packages.Add([ordered]@{scheme=$scheme;payload=@($files|ForEach-Object {$_.name});noSubstrateStubBundled=$true;debSHA256=(Get-FileHash -LiteralPath $deb).Hash;inspection=$parsed})
    }
    $evidence=[ordered]@{schema=1;status='passed';startedUTC=$started;completedUTC=[DateTime]::UtcNow.ToString('o');scope='Pinned all-eleven Substrate APIs; native arm64 links, rootful/rootless framework/-lsubstrate; packages contain only the probe dylib, no device hook runtime';toolRuntime=$tools;privateFixture=$fixture;checks=$rows.ToArray();idempotent=$true;masterPreflightUsesTextStub=$true;repairGuards=$guards.ToArray();packages=$packages.ToArray();stubFiles=@($stubFiles|ForEach-Object {[ordered]@{path=$_.FullName;bytes=$_.Length;sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}});commands=$commands.ToArray();repairScriptSHA256=(Get-FileHash -LiteralPath (Join-Path $PSScriptRoot 'Repair-SubstrateSdk.ps1')).Hash;testScriptSHA256=(Get-FileHash -LiteralPath $PSCommandPath).Hash;sourceLockSHA256=(Get-FileHash -LiteralPath (Join-Path $source 'source.lock.json')).Hash}
    [IO.File]::WriteAllText((Join-Path $output 'results.json'),($evidence|ConvertTo-Json -Depth 15),$utf8)
}catch{
    [IO.File]::WriteAllText((Join-Path $output 'failure.json'),([ordered]@{schema=1;status='failed';error=$_.Exception.Message;checks=$rows.ToArray();commands=$commands.ToArray()}|ConvertTo-Json -Depth 15),$utf8)
    throw
}
