[CmdletBinding()]
param(
    [string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'),
    [string]$GoExecutable
)
$ErrorActionPreference='Stop'
$RuntimeDirectory=[IO.Path]::GetFullPath($RuntimeDirectory)
$project=Split-Path $PSScriptRoot -Parent
$go=if($GoExecutable){(Resolve-Path -LiteralPath $GoExecutable).Path}else{Join-Path $project '.work\tooling\go\bin\go.exe'}
if (-not (Test-Path -LiteralPath $go)) { $go=(Get-Command go -ErrorAction Stop).Source }
Push-Location $project
try {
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
        foreach ($name in @('theosmake','make','nic','rsync','dpkg-deb','fakeroot','ld','clang','clang++','install.exec','install.copyFile')) {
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
