[CmdletBinding()]
param([string]$Output=(Join-Path (Split-Path $PSScriptRoot -Parent) 'build\gnumake.exe'))
$ErrorActionPreference='Stop'
$project=Split-Path $PSScriptRoot -Parent
$archive=Join-Path $project '.cache\make-4.4.1.tar.gz'
$expected='dd16fb1d67bfab79a72f5e8390735c49e3e8e70b4945a15ab1f81ddb78658fb3'
if (-not (Test-Path -LiteralPath $archive) -or (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $expected) { throw 'Verified GNU Make 4.4.1 source archive is required in .cache.' }
$native=Join-Path $project '.work\w64devkit\w64devkit'
$gcc=Join-Path $native 'bin\gcc.exe'
$work=Join-Path $project ('.work\make-build-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work -Force | Out-Null
& tar.exe -xzf $archive -C $work
if ($LASTEXITCODE -ne 0) { throw 'GNU Make extraction failed.' }
$source=Join-Path $work 'make-4.4.1'
$utf8=[Text.UTF8Encoding]::new($false)
Push-Location $source
try {
    foreach($patch in @('force-slow.patch','shell-space.patch')) {
        & git apply (Join-Path $native ('src\make\'+$patch))
        if ($LASTEXITCODE -ne 0) { throw "GNU Make patch failed: $patch" }
    }
    Copy-Item -LiteralPath (Join-Path $project 'native\make\dirent.h') -Destination 'src\w32\include\dirent.h' -Force
    Copy-Item -LiteralPath (Join-Path $project 'native\make\dirent.c') -Destination 'src\w32\compat\dirent.c' -Force
    New-Item -ItemType Directory -Path 'native-build\src','native-build\lib' -Force | Out-Null
    Copy-Item -LiteralPath 'src\config.h.W32' -Destination 'native-build\src\config.h'
    Copy-Item -LiteralPath 'lib\glob.in.h' -Destination 'native-build\lib\glob.h'
    Copy-Item -LiteralPath 'lib\fnmatch.in.h' -Destination 'native-build\lib\fnmatch.h'
    $units=@(Get-Content build_w32.bat | ForEach-Object { if ($_ -match '^call :Compile ([^ ]+)') { $Matches[1].Replace('\','/') } })
    $units+='src/w32/compat/dirent'
    $objects=@()
    foreach($unit in $units) {
        $object='native-build/'+$unit+'.o'
        New-Item -ItemType Directory -Path (Split-Path $object -Parent) -Force | Out-Null
        # Make needs no extended SIMD intrinsics. Pinned GCC ICEs parsing its
        # unused AVX-512 headers; retain the separately included SSE2 baseline.
        & $gcc -mcrtdll=ucrt -mthreads -std=gnu17 -O2 -D_X86INTRIN_H_INCLUDED -Wno-attributes -fmax-errors=5 -DHAVE_CONFIG_H -Inative-build/src -Isrc -Inative-build/lib -Ilib -Isrc/w32/include -c ($unit+'.c') -o $object
        if ($LASTEXITCODE -ne 0) { throw "GNU Make compilation failed: $unit" }
        $objects+=$object
    }
    $response=Join-Path $source 'native-build\link.rsp'
    [IO.File]::WriteAllText($response,($objects -join "`n")+"`n-lkernel32`n-luser32`n-ladvapi32`n",$utf8)
    $result=Join-Path $source 'native-build\gnumake.exe'
    & $gcc -mcrtdll=ucrt -mthreads -s -o $result ('@'+$response)
    if ($LASTEXITCODE -ne 0) { throw 'GNU Make link failed.' }
    & (Join-Path $PSScriptRoot 'Set-Utf8Manifest.ps1') -Executable $result
    $outputPath=[IO.Path]::GetFullPath($Output)
    New-Item -ItemType Directory -Path (Split-Path $outputPath -Parent) -Force | Out-Null
    Copy-Item -LiteralPath $result -Destination $outputPath -Force
    Write-Host "Built UTF-8 native GNU Make: $outputPath"
} finally { Pop-Location }
