[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
$ErrorActionPreference='Stop'
$project=Split-Path $PSScriptRoot -Parent
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$licenses=Join-Path $root 'licenses'
New-Item -ItemType Directory -Path $licenses -Force | Out-Null
Copy-Item -Path (Join-Path $project 'third_party\licenses\*') -Destination $licenses -Force
$native=Join-Path $project '.work\w64devkit\w64devkit'
Copy-Item -LiteralPath (Join-Path $native 'COPYING.MinGW-w64-runtime.txt') -Destination $licenses -Force
$provenance=Join-Path $licenses 'w64devkit-build'
New-Item -ItemType Directory -Path $provenance -Force | Out-Null
Copy-Item -LiteralPath (Join-Path $native 'Dockerfile'),(Join-Path $native 'VERSION.txt'),(Join-Path $native 'README.md') -Destination $provenance -Force
foreach($name in @('make','busybox')) {
    Copy-Item -LiteralPath (Join-Path $native ('src\'+$name)) -Destination $provenance -Recurse -Force
}
Copy-Item -LiteralPath (Join-Path $native 'src\busybox.config') -Destination $provenance -Force
foreach($file in Get-ChildItem -LiteralPath (Join-Path $root 'theos') -Recurse -File | Where-Object {$_.Name -match '^(LICENSE|COPYING)(\..*)?$'}) {
    $relative=$file.FullName.Substring((Join-Path $root 'theos').Length+1)
    $destination=Join-Path $licenses ('theos\'+$relative)
    New-Item -ItemType Directory -Path (Split-Path $destination -Parent) -Force | Out-Null
    Copy-Item -LiteralPath $file.FullName -Destination $destination -Force
}
Add-Type -AssemblyName System.IO.Compression.FileSystem
$zip=[IO.Compression.ZipFile]::OpenRead((Join-Path $project '.cache\strawberry-perl.zip'))
try {
    foreach($entry in $zip.Entries) {
        if (-not $entry.FullName.StartsWith('licenses/') -or $entry.FullName.EndsWith('/')) { continue }
        $destination=[IO.Path]::GetFullPath((Join-Path $licenses ('strawberry-perl\'+$entry.FullName.Substring(9))))
        if (-not $destination.StartsWith($licenses+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'Unsafe license archive path.' }
        New-Item -ItemType Directory -Path (Split-Path $destination -Parent) -Force | Out-Null
        [IO.Compression.ZipFileExtensions]::ExtractToFile($entry,$destination,$true)
    }
} finally { $zip.Dispose() }
$go=Join-Path $project '.work\tooling\go\bin\go.exe'
Copy-Item -LiteralPath (Join-Path $project '.work\tooling\go\LICENSE') -Destination (Join-Path $licenses 'Go.txt') -Force
$modCache=& $go env GOMODCACHE
Copy-Item -LiteralPath (Join-Path $modCache 'howett.net\plist@v1.0.1\LICENSE') -Destination (Join-Path $licenses 'howett.net-plist.txt') -Force
Copy-Item -LiteralPath (Join-Path $project 'dependencies.lock.json') -Destination $licenses -Force
$adapter=Join-Path $licenses 'theosmake-make-adapter'
New-Item -ItemType Directory -Path $adapter -Force | Out-Null
Copy-Item -Path (Join-Path $project 'native\make\*') -Destination $adapter -Force
Copy-Item -LiteralPath (Join-Path $project 'tools\Build-NativeMake.ps1') -Destination (Join-Path $licenses 'theosmake-make-adapter\Build-NativeMake.ps1') -Force
Copy-Item -LiteralPath (Join-Path $project 'third_party\NOTICE.md') -Destination $licenses -Force
Write-Host 'Collected component licenses and build provenance.'
