[CmdletBinding()]
param([string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'))
$ErrorActionPreference='Stop'
$project=Split-Path $PSScriptRoot -Parent
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$root=Join-Path $project ('.work\path-test-'+[Guid]::NewGuid().ToString('N'))
$fixture=Join-Path $root 'project with spaces'
$utf8=[Text.UTF8Encoding]::new($false)
# Construct names independently of the calling PowerShell's script encoding.
$label=-join @([char]0x4e2d,[char]0x6587,[char]0x6d4b,[char]0x8bd5)
$sourceName=(-join @([char]0x5e2e,[char]0x52a9,[char]0x51fd,[char]0x6570))+'.c'
New-Item -ItemType Directory -Path $fixture -Force | Out-Null
& robocopy.exe (Join-Path $project 'examples\hello-tweak') $fixture /E /XD .theos packages /NFL /NDL /NJH /NJS /NP | Out-Null
if($LASTEXITCODE -ge 8){throw 'Fixture copy failed.'}
Move-Item -LiteralPath (Join-Path $fixture 'Helpers.c') -Destination (Join-Path $fixture $sourceName)
Move-Item -LiteralPath (Join-Path $fixture 'NativeHello.plist') -Destination (Join-Path $fixture ($label+'.plist'))
$makefile=Join-Path $fixture 'Makefile'
$body=[IO.File]::ReadAllText($makefile).Replace('NativeHello',$label).Replace('Helpers.c',$sourceName)
[IO.File]::WriteAllText($makefile,$body,$utf8)
# A name longer than the legacy 260-byte dirent buffer must still enumerate.
[IO.File]::WriteAllText((Join-Path $fixture ((-join (@([char]0x4e2d)*120))+'.txt')),'entry',$utf8)
$make=Join-Path $runtime 'shims\make.exe'
$private=Join-Path $root 'private'
foreach($name in @('home','temp','library')){New-Item -ItemType Directory -Path (Join-Path $private $name) -Force | Out-Null}
# Isolate from the user's saved compiler choice (for example Hikari) so the
# standard object directory checked below is the one actually built.
$originalSettings=$env:THEOSMAKE_SETTINGS
$env:THEOSMAKE_SETTINGS=Join-Path $private 'missing-settings.json'
$privateOptions=@(('HOME='+(Join-Path $private 'home').Replace('\','/')),('TMPDIR='+(Join-Path $private 'temp').Replace('\','/')),('THEOS_LIBRARY_PATH='+(Join-Path $private 'library').Replace('\','/')))
try {
    Push-Location $fixture
    try {
        $log=@(& $make package FINALPACKAGE=1 COLOR=0 -j4 @privateOptions 2>&1 | ForEach-Object {$_.ToString()})
        if($LASTEXITCODE -ne 0){throw ($log -join "`n")}
    } finally {Pop-Location}
    [IO.File]::WriteAllText((Join-Path $root 'build.log'),($log -join "`n"),$utf8)
    $binary=Join-Path $fixture ('.theos\obj\theosmake-standard\'+$label+'.dylib')
    $macho=(& (Join-Path $runtime 'shims\theosmake.exe') inspect-macho $binary) | ConvertFrom-Json
    if($LASTEXITCODE -ne 0 -or -not $macho.architectures[0].signature.pageHashesValid){throw 'Unicode binary signature check failed.'}
    $log=@(& $make -C $fixture package FINALPACKAGE=1 COLOR=0 -j4 @privateOptions 2>&1 | ForEach-Object {$_.ToString()})
    if($LASTEXITCODE -ne 0 -or ($log -join "`n") -match 'Compiling |Preprocessing |Linking '){throw 'Space-path no-op build failed.'}
    [IO.File]::WriteAllText((Join-Path $root 'noop.log'),($log -join "`n"),$utf8)
    $result=[ordered]@{status='passed';fixture=$fixture;unicodeDirectoryEntry=$true;longUtf8Name=$true;unicodeSource=$sourceName;unicodeBinary=$label;spacePathBuild=$true;directoryArgument=$true;noOp=$true;signature=$true}
    [IO.File]::WriteAllText((Join-Path $root 'results.json'),($result|ConvertTo-Json),$utf8)
} finally { $env:THEOSMAKE_SETTINGS=$originalSettings }
Write-Host "Path regression passed: $root"
