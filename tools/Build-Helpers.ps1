[CmdletBinding()]
param(
    [string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'),
    [string]$GoExecutable,
    [string]$WindresExecutable
)
$ErrorActionPreference='Stop'
$RuntimeDirectory=[IO.Path]::GetFullPath($RuntimeDirectory)
$project=Split-Path $PSScriptRoot -Parent
$go=if($GoExecutable){(Resolve-Path -LiteralPath $GoExecutable).Path}else{Join-Path $project '..\..\.work\toolchain\go1.27.4\go\bin\go.exe'}
if (-not (Test-Path -LiteralPath $go)) { $go=(Get-Command go -ErrorAction Stop).Source }
if($WindresExecutable){$WindresExecutable=(Resolve-Path -LiteralPath $WindresExecutable).Path}
Push-Location $project
try {
    New-Item -ItemType Directory -Path build -Force | Out-Null
    $windres=if($WindresExecutable){(Resolve-Path -LiteralPath $WindresExecutable).Path}else{Join-Path $project '.work/w64devkit/w64devkit/bin/windres.exe'}
    if(-not(Test-Path -LiteralPath $windres)){$windres=(Get-Command windres -ErrorAction Stop).Source}
    $manifest=(Join-Path $project 'assets/utf8.manifest').Replace('\','/')
    [IO.File]::WriteAllText((Join-Path $project 'build/theosmake.rc'),('1 24 "'+$manifest+'"'),[Text.UTF8Encoding]::new($false))
    & $windres -i (Join-Path $project 'build/theosmake.rc') -o (Join-Path $project 'cmd/theosmake/resource_windows_amd64.syso') -O coff
    if($LASTEXITCODE){throw 'Native UTF-8 resource build failed.'}
    & $go fmt ./cmd/theosmake
    if ($LASTEXITCODE) { throw 'Go formatting failed.' }
    & $go test ./cmd/theosmake
    if ($LASTEXITCODE) { throw 'Native helper tests failed.' }
    & $go vet ./cmd/theosmake
    if ($LASTEXITCODE) { throw 'Go vet failed.' }
    New-Item -ItemType Directory -Path build -Force | Out-Null
    & $go build -trimpath -ldflags '-s -w' -o build/theosmake.exe ./cmd/theosmake
    if ($LASTEXITCODE) { throw 'Native helper build failed.' }
    & $go build -trimpath -ldflags '-s -w -H windowsgui' -o build/theosmake-settings.exe ./cmd/theosmake
    if ($LASTEXITCODE) { throw 'Native settings build failed.' }
    if (Test-Path -LiteralPath $RuntimeDirectory) {
        foreach ($name in @('theosmake','make','nic','rsync','dpkg-deb','fakeroot','ld','clang','clang++','install.exec','install.copyFile','swiftc','generate-output-file-map','parse-swiftc-output')) {
            Copy-Item -LiteralPath build\theosmake.exe -Destination (Join-Path $RuntimeDirectory "bin\$name.exe") -Force
        }
        New-Item -ItemType Directory -Path (Join-Path $RuntimeDirectory 'shims') -Force | Out-Null
        foreach ($name in @('theosmake','make','nic')) {
            Copy-Item -LiteralPath build\theosmake.exe -Destination (Join-Path $RuntimeDirectory "shims\$name.exe") -Force
        }
        foreach ($directory in @('bin','shims')) {
            Copy-Item -LiteralPath build\theosmake-settings.exe -Destination (Join-Path $RuntimeDirectory "$directory\theosmake-settings.exe") -Force
        }
    }
} finally { Pop-Location }
