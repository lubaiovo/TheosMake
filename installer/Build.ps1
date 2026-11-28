[CmdletBinding()]
param(
    [string]$Payload,
    [string]$OutputDirectory,
    [string]$GoExecutable,
    [string]$PythonExecutable,
    [string]$WindresExecutable
)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
if(-not $Payload){$Payload=Join-Path $root '.work/installer-v0.1.0/payload.zip'}
if(-not $OutputDirectory){$OutputDirectory=Join-Path $root 'dist/installer-v0.1.0/release'}
if(-not $GoExecutable){$GoExecutable=(Get-Command go -ErrorAction Stop).Source}
if(-not $PythonExecutable){$PythonExecutable=(Get-Command python -ErrorAction Stop).Source}
if(-not $WindresExecutable){$WindresExecutable=(Get-Command windres -ErrorAction Stop).Source}
foreach($file in @($Payload,$GoExecutable,$PythonExecutable,$WindresExecutable)){if(-not(Test-Path -LiteralPath $file -PathType Leaf)){throw "Missing build input: $file"}}
$Payload=[IO.Path]::GetFullPath($Payload)
$OutputDirectory=[IO.Path]::GetFullPath($OutputDirectory)
New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$build=Join-Path $root '.work/installer-v0.1.0/build'
New-Item -ItemType Directory -Path $build -Force | Out-Null
& $PythonExecutable (Join-Path $PSScriptRoot 'tools/pack.py') --icon (Join-Path $build 'setup.ico')
if($LASTEXITCODE){throw 'Icon generation failed'}
$manifest=(Join-Path $PSScriptRoot 'installer.manifest').Replace('\','/')
$icon=(Join-Path $build 'setup.ico').Replace('\','/')
$rc=@"
#pragma code_page(65001)
1 24 "$manifest"
1 ICON "$icon"
1 VERSIONINFO
FILEVERSION 0,1,0,0
PRODUCTVERSION 0,1,4,0
FILEOS 0x40004
FILETYPE 1
BEGIN
 BLOCK "StringFileInfo"
 BEGIN
  BLOCK "040904b0"
  BEGIN
   VALUE "CompanyName", "TheosMake Project\0"
   VALUE "FileDescription", "TheosMake native offline installer\0"
   VALUE "FileVersion", "0.1.0\0"
   VALUE "ProductName", "TheosMake\0"
   VALUE "ProductVersion", "0.1.4-dev\0"
   VALUE "OriginalFilename", "TheosMake-Setup.exe\0"
  END
 END
 BLOCK "VarFileInfo"
 BEGIN
  VALUE "Translation", 0x409, 1200
 END
END
"@
[IO.File]::WriteAllText((Join-Path $build 'setup.rc'),$rc,[Text.UTF8Encoding]::new($false))
& $WindresExecutable -i (Join-Path $build 'setup.rc') -o (Join-Path $PSScriptRoot 'resource_windows_amd64.syso') -O coff
if($LASTEXITCODE){throw 'Resource compilation failed'}
$previousMax=$env:GOMAXPROCS
$env:GOMAXPROCS='4'
Push-Location $PSScriptRoot
try {
    & $GoExecutable fmt ./...
    if($LASTEXITCODE){throw 'Formatting failed'}
    & $GoExecutable test ./...
    if($LASTEXITCODE){throw 'Tests failed'}
    & $GoExecutable vet ./...
    if($LASTEXITCODE){throw 'Vet failed'}
    & $GoExecutable build -buildvcs=false -trimpath -ldflags '-s -w -H windowsgui' -o (Join-Path $build 'setup-stub.exe') .
    if($LASTEXITCODE){throw 'GUI build failed'}
    & $GoExecutable build -buildvcs=false -trimpath -ldflags '-s -w' -o (Join-Path $build 'setup-console-stub.exe') .
    if($LASTEXITCODE){throw 'Console build failed'}
} finally {Pop-Location;$env:GOMAXPROCS=$previousMax}
& $PythonExecutable (Join-Path $PSScriptRoot 'tools/pack.py') --stub (Join-Path $build 'setup-stub.exe') --payload $Payload --output (Join-Path $OutputDirectory 'TheosMake-Setup-0.1.4.exe')
if($LASTEXITCODE){throw 'Offline EXE packaging failed'}
& $PythonExecutable (Join-Path $PSScriptRoot 'tools/pack.py') --stub (Join-Path $build 'setup-console-stub.exe') --payload $Payload --output (Join-Path $build 'setup-console.exe')
if($LASTEXITCODE){throw 'Test EXE packaging failed'}
