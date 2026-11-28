[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Executable,[string]$Manifest=(Join-Path (Split-Path $PSScriptRoot -Parent) 'assets\utf8.manifest'))
$ErrorActionPreference='Stop'
if (-not ('TheosMake.NativeResources' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace TheosMake {
  public static class NativeResources {
    [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)] public static extern IntPtr BeginUpdateResourceW(string file, bool deleteExisting);
    [DllImport("kernel32.dll", SetLastError=true)] public static extern bool UpdateResourceW(IntPtr handle, IntPtr type, IntPtr name, ushort language, byte[] data, uint count);
    [DllImport("kernel32.dll", SetLastError=true)] public static extern bool EndUpdateResourceW(IntPtr handle, bool discard);
  }
}
'@
}
$path=(Resolve-Path -LiteralPath $Executable).Path
$bytes=[IO.File]::ReadAllBytes((Resolve-Path -LiteralPath $Manifest).Path)
$handle=[TheosMake.NativeResources]::BeginUpdateResourceW($path,$false)
if ($handle -eq [IntPtr]::Zero) { throw 'Cannot open native executable resources.' }
$complete=$false
try {
    if (-not [TheosMake.NativeResources]::UpdateResourceW($handle,[IntPtr]24,[IntPtr]1,0,$bytes,[uint32]$bytes.Length)) { throw 'Cannot set the UTF-8 process manifest.' }
    if (-not [TheosMake.NativeResources]::EndUpdateResourceW($handle,$false)) { throw 'Cannot commit the UTF-8 process manifest.' }
    $complete=$true
} finally { if (-not $complete) { [TheosMake.NativeResources]::EndUpdateResourceW($handle,$true) | Out-Null } }
