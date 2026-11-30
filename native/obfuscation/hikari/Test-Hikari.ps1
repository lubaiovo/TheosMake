[CmdletBinding()]
param(
 [string]$Compiler="$PSScriptRoot/../../../.work/obfuscation/compiler/bin/clang.exe",
 [string]$Runtime="$env:LOCALAPPDATA/TheosMake-0.1.4",
 [string]$OutputDirectory="$PSScriptRoot/../../../.work/obfuscation/hikari/verification",
 [string]$MsvcDirectory='C:/Program Files/Microsoft Visual Studio/18/Community/VC/Tools/MSVC/14.52.37025',
 [string]$WindowsSdkPackages="$PSScriptRoot/../../../.work/llvm-gpu/sdk-packages"
)
$ErrorActionPreference='Stop'
$compilerPath=(Resolve-Path -LiteralPath $Compiler).Path
$outputPath=[IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Force -Path $outputPath | Out-Null
$resource=Join-Path $Runtime 'toolchain/windows/iphone/lib/clang/19'
$iosSdk=Join-Path $Runtime 'theos/sdks/iPhoneOS16.5.sdk'
$sdk=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp/c'
$sdkLib=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp.x64/c'
$saved=@{}
foreach($key in @('PATH','INCLUDE','LIB','CL','_CL_','LINK','_LINK_')) {
 $saved[$key]=[Environment]::GetEnvironmentVariable($key,'Process')
}
$results=[Collections.Generic.List[object]]::new()
function Compile([string[]]$Arguments,[string]$Log) {
 & $compilerPath @Arguments *> $Log
 if($LASTEXITCODE){throw "Compiler failed; see $Log"}
}
try {
 $env:PATH="$MsvcDirectory/bin/Hostx64/x64;$sdk/bin/10.0.26100.0/x64;"+$env:PATH
 $env:INCLUDE="$MsvcDirectory/include;$sdk/Include/10.0.26100.0/ucrt;$sdk/Include/10.0.26100.0/shared;$sdk/Include/10.0.26100.0/um"
 $env:LIB="$MsvcDirectory/lib/x64;$sdkLib/um/x64;$sdkLib/ucrt/x64"
 foreach($key in @('CL','_CL_','LINK','_LINK_')){[Environment]::SetEnvironmentVariable($key,$null,'Process')}
 foreach($optimization in 0,2) {
  foreach($mode in 'standard','hikari','all') {
   $extra=@()
   if($mode -eq 'hikari'){$extra=@('-mllvm','-hikari','-mllvm','-hikari-stats','-mllvm','-fw_prob=100')}
   if($mode -eq 'all'){$extra=@('-mllvm','-enable-allobf','-mllvm','-hikari-stats','-mllvm','-fw_prob=100')}
   $exe=Join-Path $outputPath "native-$mode-O$optimization.exe"
   $log=Join-Path $outputPath "native-$mode-O$optimization.log"
   $arguments=@('-target','x86_64-pc-windows-msvc',"-O$optimization",'-resource-dir',$resource,
                 '-Wno-ignored-attributes',"$PSScriptRoot/Test-Hikari.c",'-o',$exe)+$extra
   Compile $arguments $log
   $text=(& $exe | Out-String).Trim()
   if($LASTEXITCODE -or $text -ne 'failures=0 checksum=71815704'){throw "Host semantic failure: $mode O$optimization : $text"}
   $ascii=[Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($exe))
   $plaintext=$ascii.Contains('HIKARI_THREAD_SAFE_STATIC_STRING_0') -or $ascii.Contains('HIKARI_THREAD_SAFE_STATIC_STRING_1')
   if($mode -ne 'standard' -and $plaintext){throw "Encrypted string remained plaintext: $mode O$optimization"}
   $results.Add([ordered]@{kind='native';mode=$mode;optimization=$optimization;output=$text;testPlaintextPresent=$plaintext;compilerLog=(Get-Content -LiteralPath $log -Raw);executableSHA256=(Get-FileHash -LiteralPath $exe).Hash})
   $ehExe=Join-Path $outputPath "eh-$mode-O$optimization.exe"
   $ehLog=Join-Path $outputPath "eh-$mode-O$optimization.log"
   $ehArguments=@('-target','x86_64-pc-windows-msvc',"-O$optimization",'-resource-dir',$resource,
                  '-std=c++17','-fexceptions','-fcxx-exceptions',"$PSScriptRoot/Test-Hikari-EH.cpp",'-o',$ehExe)+$extra
   Compile $ehArguments $ehLog
   $ehText=(& $ehExe | Out-String).Trim()
   if($LASTEXITCODE -or $ehText -ne 'caught=100 destroyed=200'){throw "C++ exception/unwind failure: $mode O$optimization : $ehText"}
   $results.Add([ordered]@{kind='native-cxx-unwind';mode=$mode;optimization=$optimization;output=$ehText;compilerLog=(Get-Content -LiteralPath $ehLog -Raw);executableSHA256=(Get-FileHash -LiteralPath $ehExe).Hash})
  }
 }
 foreach($architecture in 'arm64','arm64e') {
  foreach($optimization in 0,2) {
   $stem=Join-Path $outputPath "ios-$architecture-O$optimization"
   $common=@('-target',"$architecture-apple-ios14.0", "-O$optimization",'-resource-dir',$resource,
             '-isysroot',$iosSdk,'-fobjc-arc','-std=c++17','-fexceptions','-fcxx-exceptions',
             "$PSScriptRoot/Test-Hikari-ios.mm",'-mllvm','-enable-allobf','-mllvm','-fw_prob=100','-mllvm','-hikari-stats')
   Compile ($common+@('-S','-emit-llvm','-o',"$stem.ll")) "$stem-ir.log"
   Compile ($common+@('-c','-o',"$stem.o")) "$stem-object.log"
   $ir=[IO.File]::ReadAllText("$stem.ll")
   if($ir.Contains('THEOS_HIKARI_IOS_CSTRING_ONE') -or $ir.Contains('THEOS_HIKARI_IOS_CSTRING_ZERO')){throw "iOS C string remained plaintext: $architecture O$optimization"}
   if(-not $ir.Contains('THEOS_HIKARI_OBJC_METADATA_MUST_BE_INTACT')){throw 'ObjC string metadata unexpectedly changed'}
   if(-not $ir.Contains('cmpxchg')){throw 'Lazy string decoder is absent'}
   if($architecture -eq 'arm64e' -and (-not $ir.Contains('llvm.ptrauth') -or -not $ir.Contains('ptrauth.abi-version'))){throw 'arm64e authentication IR is absent'}
   $results.Add([ordered]@{kind='ios-object';architecture=$architecture;optimization=$optimization;objectSHA256=(Get-FileHash -LiteralPath "$stem.o").Hash;compilerLog=(Get-Content -LiteralPath "$stem-object.log" -Raw);pointerAuthenticationIRPreserved=($architecture -eq 'arm64e')})
  }
 }
 $record=[ordered]@{schema=1;compilerSHA256=(Get-FileHash -LiteralPath $compilerPath).Hash;hikariSourceSHA256=(Get-FileHash -LiteralPath "$PSScriptRoot/TheosHikari.cpp").Hash;results=$results.ToArray();scope='Native Windows semantics plus iOS IR/object validation; no iPhone execution assertion'}
 $record|ConvertTo-Json -Depth 8|Set-Content -LiteralPath "$outputPath/results.json" -Encoding utf8
 $record|ConvertTo-Json -Depth 8
} finally {
 foreach($key in $saved.Keys){[Environment]::SetEnvironmentVariable($key,$saved[$key],'Process')}
}
