[CmdletBinding()]
param()
$ErrorActionPreference='Stop'
if (-not [Environment]::Is64BitProcess) { throw 'Run 64-bit PowerShell on x64 Windows.' }
if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { throw 'This experimental runtime is validated only on x64 Windows.' }
if (-not ('TheosMake.PrerequisiteLoader' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace TheosMake {
    public static class PrerequisiteLoader {
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        public static extern IntPtr LoadLibraryExW(string path, IntPtr file, uint flags);
        [DllImport("kernel32.dll")] public static extern bool FreeLibrary(IntPtr module);
    }
}
'@
}
$missing=@()
foreach ($name in @('msvcp140.dll','vcruntime140.dll','vcruntime140_1.dll')) {
    $path=Join-Path ([Environment]::SystemDirectory) $name
    # Absolute System32 paths avoid accidentally finding a development copy.
    $module=[TheosMake.PrerequisiteLoader]::LoadLibraryExW($path,[IntPtr]::Zero,0x800)
    if ($module -eq [IntPtr]::Zero) { $missing+=$name }
    else { [TheosMake.PrerequisiteLoader]::FreeLibrary($module) | Out-Null }
}
if ($missing.Count) {
    throw ('Missing Microsoft Visual C++ v14 x64 runtime: '+($missing -join ', ')+'. Install the official Microsoft redistributable, then rerun: https://aka.ms/vc14/vc_redist.x64.exe')
}
Write-Host '[OK] Windows x64 and Microsoft Visual C++ v14 runtime'
