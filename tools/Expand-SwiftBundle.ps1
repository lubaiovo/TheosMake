[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Bundle,
    [Parameter(Mandatory=$true)][string]$Destination,
    [string]$SevenZip='C:\Program Files\7-Zip\7z.exe'
)
$ErrorActionPreference='Stop'
$lock=Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\native\swift-support\toolchain.lock.json') -Raw | ConvertFrom-Json
$bundlePath=(Resolve-Path -LiteralPath $Bundle).Path
if((Get-Item -LiteralPath $bundlePath).Length -ne $lock.size -or (Get-FileHash -LiteralPath $bundlePath -Algorithm SHA256).Hash -ine $lock.sha256){throw 'Swift bundle does not match toolchain.lock.json'}
$root=[IO.Path]::GetFullPath($Destination)
New-Item -ItemType Directory -Force -Path $root | Out-Null
$cab=Join-Path $root 'payload.cab'
$input=[IO.File]::OpenRead($bundlePath)
$output=[IO.File]::Create($cab)
try {
    [void]$input.Seek([long]$lock.payloadContainer.offset,[IO.SeekOrigin]::Begin)
    $remaining=[long]$lock.payloadContainer.size
    $buffer=New-Object byte[] (1024*1024)
    while($remaining -gt 0){
        $n=$input.Read($buffer,0,[int][Math]::Min($buffer.Length,$remaining))
        if($n -eq 0){throw 'Truncated Swift container'}
        $output.Write($buffer,0,$n)
        $remaining-=$n
    }
} finally {$input.Dispose();$output.Dispose()}
if((Get-FileHash -LiteralPath $cab -Algorithm SHA512).Hash -ine $lock.payloadContainer.sha512){throw 'Swift container hash mismatch'}
$payload=Join-Path $root 'payload'
& $SevenZip x $cab "-o$payload" -y | Out-Null
if($LASTEXITCODE -ne 0){throw 'Swift bundle extraction failed'}
# WiX Burn's pinned payload names, verified by the container digest above.
foreach($item in @(@('a0','rtl.msi'),@('a1','bld.msi'),@('a2','cli.msi'),@('a8','rtl.cab'),@('a9','bld.cab'),@('a10','cli.cab'))){
    Copy-Item -LiteralPath (Join-Path $payload $item[0]) -Destination (Join-Path $payload $item[1]) -Force
}
& (Join-Path $PSScriptRoot 'Expand-SwiftMsi.ps1') -PayloadDirectory $payload -Destination (Join-Path $root 'sdk') -SevenZip $SevenZip
Write-Host "Extracted Swift SDK: $(Join-Path $root 'sdk')"
