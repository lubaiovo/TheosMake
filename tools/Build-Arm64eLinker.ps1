[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$WorkDirectory,
 [Parameter(Mandatory=$true)][string]$NativeToolsDirectory,
 [Parameter(Mandatory=$true)][string]$WindowsSdkPackages,
 [Parameter(Mandatory=$true)][string]$PythonExecutable,
 [string]$MsvcDirectory='C:\Program Files\Microsoft Visual Studio\18\Community\VC\Tools\MSVC\14.52.37025',
 [ValidateRange(1,64)][int]$Jobs=8,
 [switch]$ConfigureOnly
)
$ErrorActionPreference='Stop'
$NativeToolsDirectory=(Resolve-Path -LiteralPath $NativeToolsDirectory).Path
$WindowsSdkPackages=(Resolve-Path -LiteralPath $WindowsSdkPackages).Path
$cpuBuildRoot=[IO.Path]::GetFullPath($WorkDirectory)
$cpuSource=Join-Path $cpuBuildRoot 'src/llvm'
$cpuBuild=Join-Path $cpuBuildRoot 'build-native'
$cpuCompiler=Join-Path $MsvcDirectory 'bin/Hostx64/x64/cl.exe'
$cpuSdk=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp/c'
$cpuSdkLib=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp.x64/c'
foreach($path in @($cpuSource,$cpuCompiler,$cpuSdk,$cpuSdkLib,$PythonExecutable,(Join-Path $NativeToolsDirectory 'cmake.exe'),(Join-Path $NativeToolsDirectory 'ninja.exe'))){if(-not(Test-Path -LiteralPath $path)){throw "Missing CPU compiler build input: $path"}}
$cpuLog=Join-Path $cpuBuildRoot ('logs/'+[DateTime]::UtcNow.ToString('yyyyMMdd-HHmmss'))
if(Test-Path -LiteralPath $cpuLog){throw 'Existing compiler build logs refused'}
New-Item -ItemType Directory -Path $cpuLog | Out-Null
$savedEnvironment=@{}
foreach($key in @('PATH','INCLUDE','LIB','NINJA_STATUS','VSLANG','CL','_CL_','LINK','_LINK_')){$savedEnvironment[$key]=[Environment]::GetEnvironmentVariable($key,'Process')}
$savedEncoding=[Console]::OutputEncoding
function Forward([string]$Path){$Path.Replace('\','/')}
try {
 [Console]::OutputEncoding=[Text.UTF8Encoding]::new($false)
 $env:PATH="$MsvcDirectory\bin\Hostx64\x64;$cpuSdk\bin\10.0.26100.0\x64;"+$env:PATH
 $env:INCLUDE="$MsvcDirectory\include;$cpuSdk\Include\10.0.26100.0\ucrt;$cpuSdk\Include\10.0.26100.0\shared;$cpuSdk\Include\10.0.26100.0\um;$cpuSdk\Include\10.0.26100.0\winrt"
 $env:LIB="$MsvcDirectory\lib\x64;$cpuSdkLib\um\x64;$cpuSdkLib\ucrt\x64"
 $env:NINJA_STATUS='[%f/%t %es] '
 $env:VSLANG='1033'
 foreach($key in @('CL','_CL_','LINK','_LINK_')){[Environment]::SetEnvironmentVariable($key,$null,'Process')}
 $cpuArguments=@('-S',(Forward $cpuSource),'-B',(Forward $cpuBuild),'-G','Ninja',
  ('-DCMAKE_MAKE_PROGRAM='+(Forward (Join-Path $NativeToolsDirectory 'ninja.exe'))),
  ('-DCMAKE_C_COMPILER='+(Forward $cpuCompiler)),('-DCMAKE_CXX_COMPILER='+(Forward $cpuCompiler)),
  ('-DCMAKE_RC_COMPILER='+(Forward (Join-Path $cpuSdk 'bin/10.0.26100.0/x64/rc.exe'))),
  ('-DCMAKE_MT='+(Forward (Join-Path $cpuSdk 'bin/10.0.26100.0/x64/mt.exe'))),
  '-DCMAKE_BUILD_TYPE=Release','-DCMAKE_C_FLAGS=/utf-8','-DCMAKE_CXX_FLAGS=/utf-8',
  '-DLLVM_ENABLE_PROJECTS=lld','-DLLVM_TARGETS_TO_BUILD=AArch64;X86',
  '-DLLVM_INCLUDE_TESTS=OFF','-DLLVM_INCLUDE_EXAMPLES=OFF','-DLLVM_INCLUDE_BENCHMARKS=OFF',
  '-DLLVM_INCLUDE_DOCS=OFF','-DLLVM_ENABLE_ASSERTIONS=OFF','-DLLVM_ENABLE_ZLIB=OFF',
  '-DLLVM_ENABLE_ZSTD=OFF','-DLLVM_ENABLE_LIBXML2=OFF','-DLLVM_ENABLE_TERMINFO=OFF',
  ('-DLLVM_PARALLEL_COMPILE_JOBS='+$Jobs),'-DLLVM_PARALLEL_LINK_JOBS=1',
  '-DCLANG_ENABLE_ARCMT=OFF','-DCLANG_ENABLE_STATIC_ANALYZER=OFF','-DCLANG_BUILD_EXAMPLES=OFF',
  '-DCMAKE_EXE_LINKER_FLAGS_RELEASE=/INCREMENTAL:NO',
  ('-DPython3_EXECUTABLE='+(Forward $PythonExecutable)),'-DCMAKE_POLICY_VERSION_MINIMUM=3.5')
 & (Join-Path $NativeToolsDirectory 'cmake.exe') @cpuArguments *> (Join-Path $cpuLog 'configure.log')
 if($LASTEXITCODE){Get-Content (Join-Path $cpuLog 'configure.log') -Tail 30;throw 'CPU compiler configure failed'}
 # VSLANG cannot select a language pack which is not installed. Detect the
 # actual /showIncludes prefix, including its spaces, before using Ninja.
 & (Join-Path $PSScriptRoot 'Fix-MsvcDepsPrefix.ps1') -Compiler $cpuCompiler -BuildDirectory $cpuBuild
 $cpuBuildRecord=[ordered]@{schema=1;source=$cpuSource;build=$cpuBuild;compiler=$cpuCompiler;compilerSHA256=(Get-FileHash -LiteralPath $cpuCompiler).Hash;arguments=$cpuArguments;jobs=$Jobs;configureLog=(Join-Path $cpuLog 'configure.log');buildLog=(Join-Path $cpuLog 'build.log');status='configured-not-built';gpuHooks=$false}
 if(-not $ConfigureOnly){
  & (Join-Path $NativeToolsDirectory 'cmake.exe') --build $cpuBuild --target lld --parallel $Jobs *> (Join-Path $cpuLog 'build.log')
  if($LASTEXITCODE){Get-Content (Join-Path $cpuLog 'build.log') -Tail 40;throw 'CPU compiler build failed'}
  $cpuExe=Join-Path $cpuBuild 'bin/lld.exe'
  $cpuBuildRecord.status='built'
  $cpuBuildRecord.executable=$cpuExe
  $cpuBuildRecord.executableSHA256=(Get-FileHash -LiteralPath $cpuExe).Hash
  $cpuBuildRecord.bytes=(Get-Item -LiteralPath $cpuExe).Length
 }
 [IO.File]::WriteAllText((Join-Path $cpuLog 'build-record.json'),($cpuBuildRecord|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
 [pscustomobject]$cpuBuildRecord|ConvertTo-Json -Depth 8
} finally {
 [Console]::OutputEncoding=$savedEncoding
 foreach($key in $savedEnvironment.Keys){[Environment]::SetEnvironmentVariable($key,$savedEnvironment[$key],'Process')}
}
