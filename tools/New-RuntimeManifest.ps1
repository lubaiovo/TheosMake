[CmdletBinding()]
param([string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'))
$ErrorActionPreference='Stop'
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
$files=@(Get-ChildItem -LiteralPath $root -Recurse -File -Force | Where-Object {
    $relative=$_.FullName.Substring($root.Length+1).Replace('\','/')
    $relative -ne 'runtime-manifest.json' -and $relative -ne '.theosmake-install.json' -and
    $relative -notlike 'home/*' -and $relative -notlike 'tmp/*' -and $relative -notlike 'theos/.theos/*'
} | Sort-Object FullName | ForEach-Object {
    [ordered]@{path=$_.FullName.Substring($root.Length+1).Replace('\','/');size=$_.Length;sha256=(Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant()}
})
$json=[ordered]@{schema=1;files=$files} | ConvertTo-Json -Depth 5
[IO.File]::WriteAllText((Join-Path $root 'runtime-manifest.json'),$json,[Text.UTF8Encoding]::new($false))
Write-Host "Recorded $($files.Count) runtime files."
