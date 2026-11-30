[CmdletBinding()]
param(
 [string]$BaseDirectory="$PSScriptRoot/../../.work/llvm-cpu-arm64e",
 [string]$OutputDirectory="$PSScriptRoot/../../.work/obfuscation/compiler",
 [string]$MsvcDirectory='C:/Program Files/Microsoft Visual Studio/18/Community/VC/Tools/MSVC/14.52.37025',
 [string]$WindowsSdkPackages="$PSScriptRoot/../../.work/llvm-gpu/sdk-packages"
)
$ErrorActionPreference='Stop'
$base=[IO.Path]::GetFullPath($BaseDirectory)
$out=[IO.Path]::GetFullPath($OutputDirectory)
$build=Join-Path $base 'build'
$sdk=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp/c'
$sdkLib=Join-Path $WindowsSdkPackages 'microsoft.windows.sdk.cpp.x64/c'
$cl=Join-Path $MsvcDirectory 'bin/Hostx64/x64/cl.exe'
$link=Join-Path $MsvcDirectory 'bin/Hostx64/x64/link.exe'
foreach($p in @($cl,$link,"$build/build.ninja","$base/src/clang/lib/CodeGen/BackendUtil.cpp")){if(-not(Test-Path -LiteralPath $p)){throw "Missing build input: $p"}}
New-Item -ItemType Directory -Force -Path "$out/obj","$out/bin","$out/logs" | Out-Null
$ninja=[IO.File]::ReadAllLines("$build/build.ninja")
function Edge([string]$prefix) {
 $start=-1
 for($i=0;$i -lt $ninja.Length;$i++){if($ninja[$i].StartsWith($prefix)){$start=$i;break}}
 if($start -lt 0){throw "Ninja edge not found: $prefix"}
 $result=@{edge=$ninja[$start]}
 for($i=$start+1;$i -lt $ninja.Length -and $ninja[$i].StartsWith(' ');$i++){
  if($ninja[$i] -match '^\s+(\w+) = (.*)$'){$result[$Matches[1]]=$Matches[2]}
 }
 return $result
}
$compile=Edge 'build tools\clang\lib\CodeGen\CMakeFiles\obj.clangCodeGen.dir\BackendUtil.cpp.obj:'
$exe=Edge 'build bin\clang.exe:'
$original=[IO.File]::ReadAllText("$base/src/clang/lib/CodeGen/BackendUtil.cpp")
$needle='  PassBuilder PB(TM.get(), PTO, PGOOpt, &PIC);'
if(($original.Split(@($needle),[StringSplitOptions]::None)).Count -ne 2){throw 'BackendUtil registration anchor changed'}
$patched=$original.Replace('using namespace clang;',"namespace llvm { void registerTheosOLLVM(PassBuilder &); void registerTheosHikari(PassBuilder &); }`nusing namespace clang;")
$patched=$patched.Replace($needle,$needle+"`n  registerTheosOLLVM(PB);`n  registerTheosHikari(PB);")
[IO.File]::WriteAllText("$out/BackendUtil.cpp",$patched,[Text.UTF8Encoding]::new($false))
$sources=@("$out/BackendUtil.cpp","$PSScriptRoot/ollvm/TheosOLLVM.cpp","$PSScriptRoot/hikari/TheosHikari.cpp")
$saved=@{}
foreach($k in @('PATH','INCLUDE','LIB','CL','_CL_','LINK','_LINK_')){$saved[$k]=[Environment]::GetEnvironmentVariable($k,'Process')}
try {
 $env:PATH="$MsvcDirectory/bin/Hostx64/x64;$sdk/bin/10.0.26100.0/x64;"+$env:PATH
 $env:INCLUDE="$MsvcDirectory/include;$sdk/Include/10.0.26100.0/ucrt;$sdk/Include/10.0.26100.0/shared;$sdk/Include/10.0.26100.0/um;$sdk/Include/10.0.26100.0/winrt"
 $env:LIB="$MsvcDirectory/lib/x64;$sdkLib/um/x64;$sdkLib/ucrt/x64"
 foreach($k in @('CL','_CL_','LINK','_LINK_')){[Environment]::SetEnvironmentVariable($k,$null,'Process')}
 $objects=@()
 foreach($source in $sources){
  if(-not(Test-Path -LiteralPath $source)){throw "Missing pass source: $source"}
  $stem=[IO.Path]::GetFileNameWithoutExtension($source)
  $object="$out/obj/$stem.obj"
  $objects+=$object
  $args=@('/nologo','/c')+@(($compile.DEFINES+' '+$compile.FLAGS+' '+$compile.INCLUDES) -split ' ' | Where-Object {$_})+@($source,"/Fo$object","/Fd$out/obj/$stem.pdb")
  Write-Output "Compiling $stem"
  & $cl @args *> "$out/logs/$stem.log"
  if($LASTEXITCODE){Get-Content "$out/logs/$stem.log" -Tail 60;throw "Compile failed: $stem"}
 }
 # Link the replacement object before the unmodified archive. The original
 # BackendUtil archive member is not extracted because its symbols are satisfied.
 # All other LLVM/Clang objects, including the arm64e PAC backport, are reused.
 $driverPart=($exe.edge -split ': CXX_EXECUTABLE_LINKER__clang_Release ',2)[1]
 $driverPart=($driverPart -split ' \| ',2)[0]
 $drivers=@($driverPart -split ' ' | Where-Object {$_} | ForEach-Object {Join-Path $build $_})
 $libs=@($exe.LINK_LIBRARIES -split ' ' | Where-Object {$_} | ForEach-Object {if($_.StartsWith('lib\')){Join-Path $build $_}else{$_}})
 $args=@('/nologo',"/OUT:$out/bin/clang.exe")+@($exe.LINK_FLAGS -split ' ' | Where-Object {$_})+$objects+$drivers+$libs
 $rsp=($args | ForEach-Object {'"'+$_+'"'}) -join "`n"
 [IO.File]::WriteAllText("$out/link.rsp",$rsp,[Text.Encoding]::Unicode)
 Write-Output 'Linking native Windows obfuscation compiler'
 & $link "@$out/link.rsp" *> "$out/logs/link.log"
 if($LASTEXITCODE){Get-Content "$out/logs/link.log" -Tail 80;throw 'Link failed'}
 $record=[ordered]@{schema=1;base=$base;baseCompilerSHA256=(Get-FileHash "$build/bin/clang.exe").Hash;backendSourceSHA256=(Get-FileHash "$base/src/clang/lib/CodeGen/BackendUtil.cpp").Hash;compiler="$out/bin/clang.exe";sha256=(Get-FileHash "$out/bin/clang.exe").Hash;inputs=@($sources | ForEach-Object {@{path=$_;sha256=(Get-FileHash $_).Hash}});method='Isolated BackendUtil and pass objects linked against unmodified LLVM19 CPU/PAC archives'}
 $record|ConvertTo-Json -Depth 6|Set-Content "$out/build-record.json" -Encoding utf8
 $record|ConvertTo-Json -Depth 6
} finally {foreach($k in $saved.Keys){[Environment]::SetEnvironmentVariable($k,$saved[$k],'Process')}}
