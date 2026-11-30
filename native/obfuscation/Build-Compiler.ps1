# SPDX-License-Identifier: LicenseRef-Hikari-AGPL-3.0-Exceptions
# Integration code is supplied under the Hikari terms in licenses/HIKARI.md.
[CmdletBinding()]
param(
 [string]$SourceDirectory="$PSScriptRoot/llvm-project",
 [string]$BuildDirectory="$PSScriptRoot/build",
 [string]$CmakeExecutable='cmake',
 [string]$NinjaExecutable='ninja',
 [string]$PythonExecutable='python',
 [string]$MsvcDirectory='',
 [string]$WindowsSdkPackages='',
 [string]$WindowsSdkVersion='10.0.26100.0',
 [ValidateRange(1,64)][int]$Jobs=8,
 [switch]$ConfigureOnly
)
$ErrorActionPreference='Stop'
function Forward([string]$Path){$Path.Replace('\','/')}
$src=Forward ([IO.Path]::GetFullPath($SourceDirectory))
$build=Forward ([IO.Path]::GetFullPath($BuildDirectory))
foreach($path in @("$src/llvm/CMakeLists.txt","$src/clang/lib/CodeGen/TheosObfuscation/TheosOLLVM.cpp","$src/clang/lib/CodeGen/TheosObfuscation/TheosHikari.cpp")){
 if(-not(Test-Path -LiteralPath $path)){throw "Missing prepared compiler source: $path"}
}
$saved=@{}
foreach($k in @('PATH','INCLUDE','LIB','CL','_CL_','LINK','_LINK_')){$saved[$k]=[Environment]::GetEnvironmentVariable($k,'Process')}
try {
 foreach($k in @('CL','_CL_','LINK','_LINK_')){[Environment]::SetEnvironmentVariable($k,$null,'Process')}
 $extra=@()
 if($MsvcDirectory){
  $cl=Join-Path $MsvcDirectory 'bin/Hostx64/x64/cl.exe'
  if(-not(Test-Path -LiteralPath $cl)){throw 'MSVC x64 compiler not found'}
  $env:PATH="$MsvcDirectory/bin/Hostx64/x64;"+$env:PATH
  $extra+=@(('-DCMAKE_C_COMPILER='+(Forward $cl)),('-DCMAKE_CXX_COMPILER='+(Forward $cl)))
 }
 if($WindowsSdkPackages){
  if(-not $MsvcDirectory){throw 'WindowsSdkPackages requires MsvcDirectory for its include/lib setup'}
  $sdk=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp/c'
  $sdkLib=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp.x64/c'
  $env:PATH="$sdk/bin/$WindowsSdkVersion/x64;"+$env:PATH
  $env:INCLUDE="$MsvcDirectory/include;$sdk/Include/$WindowsSdkVersion/ucrt;$sdk/Include/$WindowsSdkVersion/shared;$sdk/Include/$WindowsSdkVersion/um;$sdk/Include/$WindowsSdkVersion/winrt"
  $env:LIB="$MsvcDirectory/lib/x64;$sdkLib/um/x64;$sdkLib/ucrt/x64"
  $extra+=@(('-DCMAKE_RC_COMPILER='+(Forward "$sdk/bin/$WindowsSdkVersion/x64/rc.exe")),('-DCMAKE_MT='+(Forward "$sdk/bin/$WindowsSdkVersion/x64/mt.exe")))
 }
 $args=@('-S',"$src/llvm",'-B',$build,'-G','Ninja',('-DCMAKE_MAKE_PROGRAM='+(Forward $NinjaExecutable)),'-DCMAKE_BUILD_TYPE=Release',
  '-DCMAKE_C_FLAGS=/utf-8','-DCMAKE_CXX_FLAGS=/utf-8',('-DPython3_EXECUTABLE='+(Forward $PythonExecutable)),'-DLLVM_ENABLE_PROJECTS=clang',
  '-DLLVM_TARGETS_TO_BUILD=AArch64;X86','-DLLVM_INCLUDE_TESTS=OFF','-DLLVM_INCLUDE_EXAMPLES=OFF',
  '-DLLVM_INCLUDE_BENCHMARKS=OFF','-DLLVM_INCLUDE_DOCS=OFF','-DLLVM_ENABLE_ASSERTIONS=OFF','-DLLVM_ENABLE_EH=OFF','-DLLVM_ENABLE_RTTI=OFF',
  '-DLLVM_ENABLE_ZLIB=OFF','-DLLVM_ENABLE_ZSTD=OFF','-DLLVM_ENABLE_LIBXML2=OFF','-DLLVM_ENABLE_TERMINFO=OFF',
  "-DLLVM_PARALLEL_COMPILE_JOBS=$Jobs",'-DLLVM_PARALLEL_LINK_JOBS=1','-DCLANG_ENABLE_ARCMT=OFF',
  '-DCLANG_ENABLE_STATIC_ANALYZER=OFF','-DCLANG_BUILD_EXAMPLES=OFF')+$extra
 & $CmakeExecutable @args
 if($LASTEXITCODE){throw 'CMake configuration failed'}
 if(-not $ConfigureOnly){
  & $CmakeExecutable --build $build --target clang --parallel $Jobs
  if($LASTEXITCODE){throw 'Compiler build failed'}
 }
} finally {foreach($k in $saved.Keys){[Environment]::SetEnvironmentVariable($k,$saved[$k],'Process')}}
