[CmdletBinding()]
param([string]$Destination,[switch]$KeepFiles)
$ErrorActionPreference='Stop'
if (-not $Destination) { $Destination=$PSScriptRoot }
function Restore-Environment([string]$Name,$Value,[string]$Scope) {
    if ($null -eq $Value) { [Environment]::SetEnvironmentVariable($Name,[NullString]::Value,$Scope) }
    else { [Environment]::SetEnvironmentVariable($Name,[string]$Value,$Scope) }
}
$root=[IO.Path]::GetFullPath($Destination).TrimEnd('\')
$marker=Join-Path $root '.theosmake-install.json'
if (-not (Test-Path -LiteralPath $marker -PathType Leaf)) { throw 'No TheosMake install marker found; refusing to remove this directory.' }
$state=[IO.File]::ReadAllText($marker,[Text.Encoding]::UTF8) | ConvertFrom-Json
if ($state.destination -ine $root -or $root -eq [IO.Path]::GetPathRoot($root).TrimEnd('\')) { throw 'Install marker does not match destination; refusing to remove files.' }
if ((Get-Item -LiteralPath $root).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Installation cannot be a reparse point.' }
try {
if ($state.PSObject.Properties['desktopShortcut'] -and $state.desktopShortcut -and (Test-Path -LiteralPath $state.desktopShortcut -PathType Leaf)) {
    $expectedTarget=Join-Path $root 'shims/theosmake-settings.exe'
    if ($state.PSObject.Properties['desktopShortcutTarget'] -and $state.desktopShortcutTarget -ieq $expectedTarget -and [IO.Path]::GetExtension($state.desktopShortcut) -ieq '.lnk') {
        $shell=New-Object -ComObject WScript.Shell
        try {
            $shortcut=$shell.CreateShortcut($state.desktopShortcut)
            try {
                if ($shortcut.TargetPath -ieq $expectedTarget) { Remove-Item -LiteralPath $state.desktopShortcut -Force }
                else { Write-Warning 'Settings shortcut was changed; leaving it in place.' }
            } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shortcut) }
        } finally { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell) }
    }
}
} catch { Write-Warning ('Could not remove the settings shortcut: '+$_.Exception.Message) }
# The previous version may have been removed since; never point back to it.
foreach ($name in @('previousHome','previousTheos')) {
    if ($state.PSObject.Properties[$name] -and $state.$name -and -not (Test-Path -LiteralPath $state.$name -PathType Container)) { $state.$name=$null }
}
if ($state.environmentManaged) {
    $shim=Join-Path $root 'shims'
    # Read and write the raw REG_EXPAND_SZ value: the expanded form returned by
    # [Environment]::GetEnvironmentVariable would hard-code %USERPROFILE% and similar entries.
    $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        $path=$key.GetValue('Path',$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        if ($null -ne $path) {
            $kind=$key.GetValueKind('Path')
            if ($kind -ne [Microsoft.Win32.RegistryValueKind]::String) { $kind=[Microsoft.Win32.RegistryValueKind]::ExpandString }
            $entries=@(([string]$path) -split ';' | Where-Object { $_ -and [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') -ine $shim })
            $key.SetValue('Path',($entries -join ';'),$kind)
        }
    } finally { $key.Dispose() }
    if (-not ('TheosMake.EnvironmentNotification' -as [type])) {
        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; namespace TheosMake { public static class EnvironmentNotification { [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageTimeout(IntPtr h,uint m,IntPtr w,string l,uint f,uint t,out IntPtr r); } }'
    }
    $notification=[IntPtr]::Zero
    [TheosMake.EnvironmentNotification]::SendMessageTimeout([IntPtr]0xffff,0x1a,[IntPtr]::Zero,'Environment',2,3000,[ref]$notification) | Out-Null
    if ([Environment]::GetEnvironmentVariable('THEOSMAKE_HOME','User') -ieq $root) { Restore-Environment 'THEOSMAKE_HOME' $state.previousHome 'User' }
    if ([Environment]::GetEnvironmentVariable('THEOS','User') -ieq (Join-Path $root 'theos').Replace('\','/')) { Restore-Environment 'THEOS' $state.previousTheos 'User' }
    $env:PATH=(@($env:PATH -split ';' | Where-Object { $_ -and $_.TrimEnd('\') -ine $shim }) -join ';')
    if ($env:THEOSMAKE_HOME -ieq $root) { $env:THEOSMAKE_HOME=$state.previousHome }
    if ($env:THEOS -ieq (Join-Path $root 'theos').Replace('\','/')) { $env:THEOS=$state.previousTheos }
}
if (-not $KeepFiles) {
    # The absolute target was validated against its own install marker above.
    if ((Get-Item -LiteralPath $root).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Refusing to remove an installation directory that is a reparse point.' }
    Set-Location -LiteralPath (Split-Path $root -Parent)
    # Windows PowerShell 5.1 otherwise fails on deep SDK header paths.
    # The normal absolute root and ownership marker were checked above.
    $deleteRoot=if($root.StartsWith('\\?\')){$root}elseif($root.StartsWith('\\')){'\\?\UNC\'+$root.Substring(2)}else{'\\?\'+$root}
    Remove-Item -LiteralPath $deleteRoot -Recurse -Force
}
Write-Host "Uninstalled TheosMake environment: $root"
