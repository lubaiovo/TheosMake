[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$Installation,
    [string]$Workspace
)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../..'))
if(-not $Workspace){$Workspace=Join-Path $root '.work/installer-v0.1.0/verification'}
New-Item -ItemType Directory -Path $Workspace -Force | Out-Null
$previousPath=$env:PATH
$previousHome=$env:THEOSMAKE_HOME
$previousTheos=$env:THEOS
$results=[ordered]@{installation=$Installation;projects=@();success=$false}
$before=Get-Content -LiteralPath (Join-Path $Workspace 'environment-before.json') -Raw | ConvertFrom-Json
try {
    $env:PATH=(Join-Path $Installation 'shims')+';'+$env:PATH
    $env:THEOSMAKE_HOME=$Installation
    $env:THEOS=(Join-Path $Installation 'theos').Replace('\','/')
    foreach($sample in @('hello-tool','hello-tweak','hello-application')){
        $project=Join-Path $Workspace ('中文 项目/'+$sample)
        if(Test-Path -LiteralPath $project){throw "Test project already exists: $project"}
        New-Item -ItemType Directory -Path $project -Force | Out-Null
        Get-ChildItem -LiteralPath (Join-Path $root "examples/$sample") -Force | Copy-Item -Destination $project -Recurse
        $log=Join-Path $Workspace ($sample+'-build.log')
        Push-Location $project
        try {
            & $env:ComSpec /d /c 'make -j4 package "ARCHS=arm64 arm64e" "TARGET=iphone:clang:16.5:14.0"' *> $log
            if($LASTEXITCODE){throw "$sample build failed; see $log"}
            $packages=@(Get-ChildItem -Path (Join-Path $project 'packages/*') -File)
            if(-not $packages.Count){throw "$sample produced no packages"}
            $results.projects+=@{name=$sample;path=$project;packages=@($packages|ForEach-Object{@{name=$_.Name;bytes=$_.Length;sha256=(Get-FileHash -LiteralPath $_.FullName).Hash}});log=$log}
        } finally {Pop-Location}
    }
    $results.userEnvironmentUnchanged=(
        $before.path -ceq [Environment]::GetEnvironmentVariable('Path','User') -and
        $before.home -ceq [Environment]::GetEnvironmentVariable('THEOSMAKE_HOME','User') -and
        $before.theos -ceq [Environment]::GetEnvironmentVariable('THEOS','User'))
    if(-not $results.userEnvironmentUnchanged){throw 'User environment changed during isolated validation'}
    $results.success=$true
} finally {
    $env:PATH=$previousPath
    $env:THEOSMAKE_HOME=$previousHome
    $env:THEOS=$previousTheos
    $results|ConvertTo-Json -Depth 8|Set-Content -LiteralPath (Join-Path $Workspace 'build-results.json') -Encoding utf8
}
$results|ConvertTo-Json -Depth 8
