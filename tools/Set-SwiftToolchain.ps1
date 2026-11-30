[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
    [Parameter(Mandatory=$true)][string]$SwiftSdkDirectory
)
$ErrorActionPreference='Stop'
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$sdk=(Resolve-Path -LiteralPath $SwiftSdkDirectory).Path
$compiler=Join-Path $sdk 'Toolchains\6.1.2+Asserts\usr'
$dlls=Join-Path $sdk 'Runtimes\6.1.2\usr'
foreach($file in @((Join-Path $compiler 'bin\swiftc.exe'),(Join-Path $compiler 'bin\SwiftDriver.dll'),(Join-Path $dlls 'bin\swiftCore.dll'))){
    if(-not (Test-Path -LiteralPath $file -PathType Leaf)){throw "Missing Swift input: $file"}
}
$target=Join-Path $runtime 'toolchains\swift'
New-Item -ItemType Directory -Force -Path $target | Out-Null
foreach($pair in @(@($compiler,(Join-Path $target 'toolchain')),@($dlls,(Join-Path $target 'runtime')))){
    & robocopy.exe $pair[0] $pair[1] /E /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
    if($LASTEXITCODE -ge 8){throw 'Swift toolchain copy failed'}
}
foreach($name in @('swift','swiftc','swift-frontend')){
    & (Join-Path $PSScriptRoot 'Set-Utf8Manifest.ps1') -Executable (Join-Path $target "toolchain\bin\$name.exe")
}
foreach($name in @('swiftc','generate-output-file-map','parse-swiftc-output')){
    Copy-Item -LiteralPath (Join-Path $runtime 'bin\theosmake.exe') -Destination (Join-Path $runtime "bin\$name.exe") -Force
}
& (Join-Path $PSScriptRoot 'Patch-SwiftRuntime.ps1') -RuntimeDirectory $runtime
$licenses=Join-Path $runtime 'licenses\swift'
New-Item -ItemType Directory -Force -Path $licenses | Out-Null
foreach($name in @('LICENSE-SWIFT.txt','README.md','toolchain.lock.json')){
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot "..\native\swift-support\$name") -Destination $licenses -Force
}
& (Join-Path $PSScriptRoot 'New-RuntimeManifest.ps1') -RuntimeDirectory $runtime
Write-Host "Swift 6.1.2 ready: $runtime"
