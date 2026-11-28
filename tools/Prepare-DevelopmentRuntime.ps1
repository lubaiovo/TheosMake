[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$SdkPath,
    [string]$RuntimeDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'),
    [string]$TheosSource = (Join-Path (Split-Path $PSScriptRoot -Parent) '.work\source\theos'),
    [string]$NativeToolsDirectory = (Join-Path (Split-Path $PSScriptRoot -Parent) '.work\w64devkit\w64devkit\bin'),
    [string]$ToolchainArchive = (Join-Path (Split-Path $PSScriptRoot -Parent) '.cache\theos-windows-toolchain-v1.0.0.tar.gz'),
    [string]$PerlArchive = (Join-Path (Split-Path $PSScriptRoot -Parent) '.cache\strawberry-perl.zip')
)
$ErrorActionPreference='Stop'
$projectRoot=Split-Path $PSScriptRoot -Parent
$source=(Resolve-Path -LiteralPath $TheosSource).Path
$sdk=(Resolve-Path -LiteralPath $SdkPath).Path
$root=[IO.Path]::GetFullPath($RuntimeDirectory)
if (Test-Path -LiteralPath $root) { throw 'Choose a new runtime directory. Preparation never overlays an existing runtime.' }
if ($root -match '\s') { throw 'The current upstream Theos integration requires an installation path without whitespace.' }
if (-not (Test-Path -LiteralPath (Join-Path $sdk 'SDKSettings.plist'))) { throw 'SDKSettings.plist is missing.' }
$commit=& git -C $source rev-parse HEAD
if ($LASTEXITCODE -ne 0 -or $commit -ne '8167f59de02fd32cf45b16bfcb1330dfa5c9974c') { throw 'Unexpected Theos source revision.' }
$go=Join-Path $projectRoot '.work\tooling\go\bin\go.exe'
New-Item -ItemType Directory -Path (Join-Path $projectRoot 'build') -Force | Out-Null
Push-Location $projectRoot
try { & $go build -trimpath -ldflags '-s -w' -o (Join-Path $projectRoot 'build\theosmake.exe') ./cmd/theosmake; $buildExit=$LASTEXITCODE } finally { Pop-Location }
if ($buildExit -ne 0) { throw 'Native helper compilation failed.' }
Push-Location $projectRoot
try { & $go build -trimpath -ldflags '-s -w -H windowsgui' -o (Join-Path $projectRoot 'build\theosmake-settings.exe') ./cmd/theosmake; $buildExit=$LASTEXITCODE } finally { Pop-Location }
if ($buildExit -ne 0) { throw 'Native settings compilation failed.' }
foreach ($name in @('bin','shims','libexec','theos','home','tmp','licenses')) { New-Item -ItemType Directory -Path (Join-Path $root $name) -Force | Out-Null }
foreach ($name in @('theosmake','make','nic','rsync','dpkg-deb','fakeroot','ld','clang','clang++','install.exec','install.copyFile')) { Copy-Item -LiteralPath (Join-Path $projectRoot 'build\theosmake.exe') -Destination (Join-Path $root "bin\$name.exe") -Force }
foreach ($name in @('theosmake','make','nic')) { Copy-Item -LiteralPath (Join-Path $projectRoot 'build\theosmake.exe') -Destination (Join-Path $root "shims\$name.exe") -Force }
foreach ($directory in @('bin','shims')) { Copy-Item -LiteralPath (Join-Path $projectRoot 'build\theosmake-settings.exe') -Destination (Join-Path $root "$directory\theosmake-settings.exe") -Force }
& (Join-Path $PSScriptRoot 'Build-NativeMake.ps1') -Output (Join-Path $root 'libexec\gnumake.exe')
Copy-Item -LiteralPath (Join-Path $NativeToolsDirectory 'busybox.exe') -Destination (Join-Path $root 'bin\sh.exe') -Force
Copy-Item -LiteralPath (Join-Path $NativeToolsDirectory 'busybox.exe') -Destination (Join-Path $root 'bin\busybox.exe') -Force

# This copies source trees only. Existing Git checkouts and user profiles are untouched.
& robocopy.exe $source (Join-Path $root 'theos') /E /XD .git /XF .git /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw 'Copying Theos failed.' }

# Git records symbolic links even when Windows checked them out as plain text.
$links=@{}
$repositories=@('','vendor/dm.pl','vendor/include','vendor/lib','vendor/logos','vendor/nic','vendor/orion','vendor/orion/fishhook','vendor/swift-support','vendor/templates')
foreach ($repo in $repositories) {
    $repoRoot=if ($repo) { Join-Path $source $repo } else { $source }
    $index=& git -c core.quotePath=false -C $repoRoot ls-files --stage
    if ($LASTEXITCODE -ne 0) { throw "Cannot read Git index: $repo" }
    foreach ($line in $index) {
        if ($line -match '^120000 ([a-f0-9]+) 0\t(.+)$') {
            $blob=$Matches[1];$relative=$Matches[2]
            $target=(& git -C $repoRoot cat-file -p $blob) -join "`n"
            if ($LASTEXITCODE -ne 0) { throw 'Cannot read symbolic-link blob.' }
            $links[[IO.Path]::GetFullPath((Join-Path $repoRoot $relative))]=$target.Trim()
        }
    }
}
function Resolve-SourceLink([string]$Path,[int]$Depth=0) {
    if ($Depth -gt 48) { throw "Symbolic-link cycle at $Path" }
    $absolute=[IO.Path]::GetFullPath($Path)
    if (-not $absolute.StartsWith($source+'\',[StringComparison]::OrdinalIgnoreCase) -and $absolute -ne $source) { throw "Link escapes Theos source: $absolute" }
    $relative=$absolute.Substring($source.Length).TrimStart('\','/')
    $parts=$relative -split '[\\/]';$prefix=$source
    for ($i=0;$i -lt $parts.Count;$i++) {
        $prefix=Join-Path $prefix $parts[$i]
        if ($links.ContainsKey($prefix)) {
            $replacement=[IO.Path]::GetFullPath((Join-Path (Split-Path $prefix -Parent) $links[$prefix]))
            for ($j=$i+1;$j -lt $parts.Count;$j++) { $replacement=Join-Path $replacement $parts[$j] }
            return Resolve-SourceLink $replacement ($Depth+1)
        }
    }
    return $absolute
}
function Copy-ResolvedSource([string]$From,[string]$To,[int]$Depth=0) {
    if ($Depth -gt 80) { throw 'Directory-link recursion exceeds limit.' }
    $resolved=Resolve-SourceLink $From
    if (Test-Path -LiteralPath $resolved -PathType Container) {
        New-Item -ItemType Directory -Path $To -Force | Out-Null
        foreach ($child in Get-ChildItem -LiteralPath $resolved -Force) { Copy-ResolvedSource $child.FullName (Join-Path $To $child.Name) ($Depth+1) }
    } else {
        if (-not (Test-Path -LiteralPath $resolved -PathType Leaf)) { throw "Unresolved source link: $From -> $resolved" }
        New-Item -ItemType Directory -Path (Split-Path $To -Parent) -Force | Out-Null
        Copy-Item -LiteralPath $resolved -Destination $To -Force
    }
}
foreach ($link in @($links.Keys)) {
    $relative=$link.Substring($source.Length).TrimStart('\')
    $destination=Join-Path (Join-Path $root 'theos') $relative
    if ($links[$link] -match '@@[A-Z_]+@@') {
        # These are NIC template placeholders, not links in the installed host.
        [IO.File]::WriteAllText($destination,$links[$link],[Text.UTF8Encoding]::new($false))
        continue
    }
    if (Test-Path -LiteralPath $destination -PathType Leaf) { Remove-Item -LiteralPath $destination -Force }
    Copy-ResolvedSource $link $destination
}

# Perl FindBin must point to the original module directory, not the copied link.
$utf8=[Text.UTF8Encoding]::new($false)
foreach ($name in @('logos.pl','logify.pl','dm.pl','nic.pl','nicify.pl','denicify.pl')) {
    $original=Join-Path $source ('bin\'+$name)
    if ($links.ContainsKey($original)) {
        $target=$links[$original] -replace '\\','/'
        $wrapper=@'
#!/usr/bin/env perl
use strict;
use FindBin;
my $status = system {$^X} $^X, "$FindBin::Bin/__TARGET__", @ARGV;
die "Cannot execute Theos Perl tool: $!" if $status == -1;
exit($status >> 8);
'@
        [IO.File]::WriteAllText((Join-Path $root "theos\bin\$name"),$wrapper.Replace('__TARGET__',$target)+"`n",$utf8)
    }
}

Write-Host 'Extracting Windows LLVM tools...'
& tar.exe -xzf $ToolchainArchive -C $root
if ($LASTEXITCODE -ne 0) { throw 'Toolchain extraction failed.' }
foreach ($name in @('ldid.exe','libcrypto-3-x64.dll','libssl-3-x64.dll')) { Copy-Item -LiteralPath (Join-Path $root "tools-bin\$name") -Destination (Join-Path $root "bin\$name") -Force }
$unusedTools=[IO.Path]::GetFullPath((Join-Path $root 'tools-bin'))
if ($unusedTools -ne (Join-Path $root 'tools-bin') -or -not $unusedTools.StartsWith($root+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid tool cleanup path.' }
# The upstream asset contains an MSYS make and Unix tool placeholders. They are
# not part of this runtime; only the three native signing files above are used.
Remove-Item -LiteralPath $unusedTools -Recurse -Force
# Keep the official Substrate declarations; the maintenance patch converts them
# to TAPI v4 without introducing an executable placeholder framework.

Write-Host 'Extracting native Strawberry Perl...'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip=[IO.Compression.ZipFile]::OpenRead((Resolve-Path -LiteralPath $PerlArchive).Path)
try {
    foreach ($entry in $zip.Entries) {
        if ($entry.FullName.EndsWith('/')) { continue }
        if ($entry.FullName -like 'perl/*') { $relative=$entry.FullName }
        elseif ($entry.FullName -like 'c/bin/*.dll') { $relative='perl/bin/'+$entry.Name }
        else { continue }
        $destination=[IO.Path]::GetFullPath((Join-Path (Join-Path $root 'perl') $relative))
        if (-not $destination.StartsWith((Join-Path $root 'perl')+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe Perl archive path.' }
        New-Item -ItemType Directory -Path (Split-Path $destination) -Force | Out-Null
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$destination,$true)
    }
} finally { $zip.Dispose() }

Write-Host 'Copying the user-supplied SDK...'
$sdkName=Split-Path $sdk -Leaf
if ($sdkName -notmatch '^iPhoneOS[0-9.]+\.sdk$') { throw 'SDK directory name must be iPhoneOS<version>.sdk.' }
& robocopy.exe $sdk (Join-Path $root "theos\sdks\$sdkName") /E /NFL /NDL /NJH /NJS /NP | Out-Null
if ($LASTEXITCODE -ge 8) { throw 'Copying SDK failed.' }

& (Join-Path $PSScriptRoot 'Patch-Theos.ps1') -RuntimeDirectory $root
if (-not $?) { throw 'Applying native Theos adaptations failed.' }
& (Join-Path $PSScriptRoot 'Repair-SubstrateSdk.ps1') -RuntimeDirectory $root
[IO.File]::WriteAllText((Join-Path $root '.theosmake-runtime.json'),(@{version='0.1.4-dev';cpuCompilerProfile='pending-production-compiler';maintenanceProfile='native-nic-substrate-zip';nicScheduling='single-allowed-processor-before-resume-v1';theosCommit=$commit;sdk=$sdkName;backend='win32';prepared=(Get-Date).ToUniversalTime().ToString('o')} | ConvertTo-Json),$utf8)
& (Join-Path $PSScriptRoot 'Install-NativeZip.ps1') -RuntimeDirectory $root -NativeToolsDirectory $NativeToolsDirectory
foreach ($activation in @('Activate.cmd','Activate.ps1')) { Copy-Item -LiteralPath (Join-Path $projectRoot ('assets/'+$activation)) -Destination (Join-Path $root $activation) -Force }
Copy-Item -LiteralPath (Join-Path $source 'LICENSE.md') -Destination (Join-Path $root 'licenses\Theos-GPL-3.txt') -Force
& (Join-Path $PSScriptRoot 'Collect-Licenses.ps1') -RuntimeDirectory $root
Write-Host "Prepared runtime: $root"
