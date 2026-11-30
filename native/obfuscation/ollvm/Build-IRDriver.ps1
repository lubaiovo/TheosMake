[CmdletBinding()]
param(
 [string]$BaseDirectory="$PSScriptRoot/../../../.work/llvm-cpu-arm64e",
 [string]$OutputDirectory="$PSScriptRoot/../../../.work/obfuscation/ollvm/rebuilt-driver",
 [string]$MsvcDirectory='C:/Program Files/Microsoft Visual Studio/18/Community/VC/Tools/MSVC/14.52.37025',
 [string]$WindowsSdkPackages="$PSScriptRoot/../../../.work/llvm-gpu/sdk-packages"
)
$ErrorActionPreference='Stop'
$base=[IO.Path]::GetFullPath($BaseDirectory)
$out=[IO.Path]::GetFullPath($OutputDirectory)
$sdk=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp/c'
$sdkLib=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp.x64/c'
$cl=Join-Path $MsvcDirectory 'bin/Hostx64/x64/cl.exe'
$link=Join-Path $MsvcDirectory 'bin/Hostx64/x64/link.exe'
foreach($p in @($cl,$link,"$base/src/llvm/include/llvm/Passes/PassBuilder.h","$base/build/include/llvm/Config/llvm-config.h","$sdk/Include/10.0.26100.0/ucrt/assert.h")){
 if(-not(Test-Path -LiteralPath $p)){throw "Missing build input: $p"}
}
New-Item -ItemType Directory -Force -Path $out | Out-Null
$saved=@{}
foreach($k in @('PATH','INCLUDE','LIB','CL','_CL_','LINK','_LINK_')){$saved[$k]=[Environment]::GetEnvironmentVariable($k,'Process')}
try {
 $env:PATH="$MsvcDirectory/bin/Hostx64/x64;"+$env:PATH
 $env:INCLUDE="$MsvcDirectory/include;$sdk/Include/10.0.26100.0/ucrt;$sdk/Include/10.0.26100.0/shared;$sdk/Include/10.0.26100.0/um"
 $env:LIB="$MsvcDirectory/lib/x64;$sdkLib/um/x64;$sdkLib/ucrt/x64"
 foreach($k in @('CL','_CL_','LINK','_LINK_')){[Environment]::SetEnvironmentVariable($k,$null,'Process')}
 $flags=@('/nologo','/c','/std:c++17','/MD','/O2','/DNDEBUG','/D_HAS_EXCEPTIONS=0','/EHs-c-','/GR-','/utf-8','/bigobj','/Zc:preprocessor','/Zc:__cplusplus','/wd4624','/wd4244',"/I$base/src/llvm/include","/I$base/build/include")
 $objects=@()
 foreach($stem in @('TheosOLLVM','IRDriver')){
  $object="$out/$stem.obj"
  $objects+=$object
  & $cl @flags "$PSScriptRoot/$stem.cpp" "/Fo$object" *> "$out/$stem-compile.log"
  if($LASTEXITCODE){Get-Content "$out/$stem-compile.log" -Tail 30;throw "Compilation failed: $stem"}
 }
 $libs=@(Get-ChildItem "$base/build/lib" -Filter 'LLVM*.lib' | ForEach-Object FullName)
 if(-not $libs.Count){throw 'Missing existing LLVM static libraries'}
 $args=@('/nologo',"/out:$out/ollvm-ir.exe")+$objects+$libs+@('psapi.lib','shell32.lib','ole32.lib','uuid.lib','advapi32.lib','ws2_32.lib')
 [IO.File]::WriteAllText("$out/link.rsp",(($args | ForEach-Object {'"'+$_+'"'}) -join "`n"),[Text.Encoding]::Unicode)
 & $link "@$out/link.rsp" *> "$out/link.log"
 if($LASTEXITCODE){Get-Content "$out/link.log" -Tail 40;throw 'IR driver link failed'}
 [ordered]@{compiler="$out/ollvm-ir.exe";sha256=(Get-FileHash "$out/ollvm-ir.exe").Hash;sourceSHA256=(Get-FileHash "$PSScriptRoot/TheosOLLVM.cpp").Hash;base=$base;method='Two isolated C++ objects plus unmodified existing LLVM19 libraries'} | ConvertTo-Json | Set-Content "$out/build-record.json" -Encoding utf8
 Get-Content "$out/build-record.json"
} finally {foreach($k in $saved.Keys){[Environment]::SetEnvironmentVariable($k,$saved[$k],'Process')}}
