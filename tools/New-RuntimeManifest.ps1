[CmdletBinding()]
param([string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'))
$ErrorActionPreference='Stop'
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
function Get-FileRecords([string]$Base,[scriptblock]$Include) {
    @(Get-ChildItem -LiteralPath $Base -Recurse -File -Force | Where-Object {
        $relative=$_.FullName.Substring($Base.Length+1).Replace('\','/')
        & $Include $relative
    } | Sort-Object FullName | ForEach-Object {
        [ordered]@{path=$_.FullName.Substring($Base.Length+1).Replace('\','/');size=$_.Length;sha256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}
    })
}
$utf8=[Text.UTF8Encoding]::new($false)
# Swift is installed separately, so it carries its own list of files.
$swift=Join-Path $root 'toolchains\swift'
if(Test-Path -LiteralPath (Join-Path $swift 'toolchain') -PathType Container){
    $lock=[IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\native\swift-support\toolchain.lock.json')) | ConvertFrom-Json
    $files=Get-FileRecords $swift {param($path) $path -ne 'component.json'}
    [IO.File]::WriteAllText((Join-Path $swift 'component.json'),([ordered]@{schema=1;id='theosmake-swift';version=$lock.swiftVersion;files=$files} | ConvertTo-Json -Depth 5),$utf8)
    Write-Host "Recorded $($files.Count) Swift component files."
}
$files=Get-FileRecords $root {
    param($path)
    $path -ne 'runtime-manifest.json' -and $path -ne '.theosmake-install.json' -and
    $path -notlike 'home/*' -and $path -notlike 'tmp/*' -and $path -notlike 'theos/.theos/*' -and $path -notlike 'toolchains/swift/*'
}
[IO.File]::WriteAllText((Join-Path $root 'runtime-manifest.json'),([ordered]@{schema=1;files=$files} | ConvertTo-Json -Depth 5),$utf8)
Write-Host "Recorded $($files.Count) runtime files."
