[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PayloadDirectory,
    [Parameter(Mandatory=$true)][string]$Destination,
    [string]$SevenZip='C:\Program Files\7-Zip\7z.exe',
    [string[]]$Packages=@('bld','rtl','cli')
)
$ErrorActionPreference='Stop'
$payload=(Resolve-Path -LiteralPath $PayloadDirectory).Path
$destinationRoot=[IO.Path]::GetFullPath($Destination)
New-Item -ItemType Directory -Force -Path $destinationRoot | Out-Null
$installer=New-Object -ComObject WindowsInstaller.Installer
foreach($package in $Packages) {
    $database=$installer.OpenDatabase((Join-Path $payload "$package.msi"),0)
    $directories=@{}
    $view=$database.OpenView('SELECT `Directory`,`Directory_Parent`,`DefaultDir` FROM `Directory`')
    $view.Execute()
    while($record=$view.Fetch()) {
        $directories[$record.StringData(1)]=@{Parent=$record.StringData(2);Name=($record.StringData(3).Split(':')[0].Split('|')[-1])}
    }
    $view.Close()
    function Resolve-Directory([string]$Id,[int]$Depth=0) {
        if($Id -eq 'INSTALLROOT') { return $destinationRoot }
        if($Id -eq 'RUNTIMEDIR_amd64') { return Join-Path $destinationRoot 'Runtimes\6.1.2\usr\bin' }
        if($Depth -gt 30 -or -not $directories.ContainsKey($Id)) { throw "Unresolved MSI directory: $Id" }
        $entry=$directories[$Id]
        $parent=Resolve-Directory $entry.Parent ($Depth+1)
        if($entry.Name -eq '.') {return $parent}
        return Join-Path $parent $entry.Name
    }
    $components=@{}
    $view=$database.OpenView('SELECT `Component`,`Directory_` FROM `Component`')
    $view.Execute()
    while($record=$view.Fetch()) { $components[$record.StringData(1)]=$record.StringData(2) }
    $view.Close()
    $extracted=Join-Path $payload "$package-extracted"
    New-Item -ItemType Directory -Force -Path $extracted | Out-Null
    & $SevenZip x (Join-Path $payload "$package.cab") "-o$extracted" -y | Out-Null
    if($LASTEXITCODE -ne 0) {throw "Extracting $package failed"}
    $view=$database.OpenView('SELECT `File`,`FileName`,`Component_`,`FileSize` FROM `File`')
    $view.Execute()
    $count=0
    while($record=$view.Fetch()) {
        $source=Join-Path $extracted $record.StringData(1)
        $directory=Resolve-Directory $components[$record.StringData(3)]
        $target=[IO.Path]::GetFullPath((Join-Path $directory $record.StringData(2).Split('|')[-1]))
        if(-not $target.StartsWith($destinationRoot+'\',[StringComparison]::OrdinalIgnoreCase)) {throw 'MSI path escapes destination'}
        if((Get-Item -LiteralPath $source).Length -ne $record.IntegerData(4)) {throw "File size mismatch: $source"}
        New-Item -ItemType Directory -Force -Path $directory | Out-Null
        Copy-Item -LiteralPath $source -Destination $target -Force
        $count++
    }
    $view.Close()
    Write-Host "Extracted $package ($count files)"
}
