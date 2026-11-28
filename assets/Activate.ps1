$env:THEOSMAKE_HOME=$PSScriptRoot
$env:THEOS=(Join-Path $PSScriptRoot 'theos').Replace('\','/')
$shim=Join-Path $PSScriptRoot 'shims'
$env:PATH=$shim+';'+(@($env:PATH -split ';'|Where-Object {$_ -and $_.TrimEnd('\') -ine $shim}) -join ';')
Write-Host ('TheosMake environment: '+$PSScriptRoot)
