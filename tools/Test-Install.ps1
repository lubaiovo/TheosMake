[CmdletBinding()]
param(
    [string]$RuntimeDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) 'runtime'),
    [string]$SdkPath,
    [string]$InstallerDirectory=(Split-Path $PSScriptRoot -Parent)
)
$ErrorActionPreference='Stop'
$project=Split-Path $PSScriptRoot -Parent
$runtime=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$testRoot=Join-Path $project ('.work\install-test-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot | Out-Null
$privateDesktop=Join-Path $testRoot 'desktop'
New-Item -ItemType Directory -Path $privateDesktop | Out-Null
$destination=Join-Path $testRoot 'installed'
$names=@('Path','THEOS','THEOSMAKE_HOME')
$before=@{};$processBefore=@{}
foreach($name in $names){$before[$name]=[Environment]::GetEnvironmentVariable($name,'User');$processBefore[$name]=[Environment]::GetEnvironmentVariable($name,'Process')}
# Snapshot the raw user Path (unexpanded %VAR% entries and registry type);
# restoring the expanded string would itself hard-code every variable.
function Get-RawUserPath {
    $key=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment',$false)
    try {
        $value=$key.GetValue('Path',$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        [pscustomobject]@{Value=$value;Kind=$(if($null -ne $value){$key.GetValueKind('Path')}else{$null})}
    } finally {$key.Dispose()}
}
$rawPathBefore=Get-RawUserPath
$results=[Collections.Generic.List[string]]::new()
function Check([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message};$results.Add($Message);Write-Host "[OK] $Message"}
try {
    $installArgs=@{RuntimeSource=$runtime;Destination=$destination;DesktopDirectory=$privateDesktop}
    if ($SdkPath) { $installArgs.SdkPath=$SdkPath }
    & (Join-Path $InstallerDirectory 'Install.ps1') @installArgs
    Check (Test-Path -LiteralPath (Join-Path $destination '.theosmake-install.json')) 'Install writes ownership marker'
    Check ([Environment]::GetEnvironmentVariable('THEOSMAKE_HOME','User') -eq $destination) 'User environment points to install'
    $entries=[Environment]::GetEnvironmentVariable('Path','User') -split ';'
    Check (@($entries|Where-Object {$_ -eq (Join-Path $destination 'shims')}).Count -eq 1) 'Public PATH entry is unique'
    & (Join-Path $InstallerDirectory 'Install.ps1') @installArgs
    $entries=[Environment]::GetEnvironmentVariable('Path','User') -split ';'
    Check (@($entries|Where-Object {$_ -eq (Join-Path $destination 'shims')}).Count -eq 1) 'Repeated install is idempotent'
    $report=(& (Join-Path $destination 'shims\theosmake.exe') doctor --json) | ConvertFrom-Json
    Check ($LASTEXITCODE -eq 0 -and $report.home -eq $destination) 'Relocated runtime resolves itself'
    $fixture=Join-Path $testRoot 'hello-tweak'
    & robocopy.exe (Join-Path $project 'examples\hello-tweak') $fixture /E /XD .theos packages /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) { throw 'Cannot copy installed-build fixture.' }
    Push-Location $fixture
    try {
        & $env:ComSpec /d /c 'make package FINALPACKAGE=1 COLOR=0 -j4'
        Check ($LASTEXITCODE -eq 0) 'Installed PATH builds a real package from CMD'
    } finally { Pop-Location }
    & (Join-Path $InstallerDirectory 'Uninstall.ps1') -Destination $destination
    Check (-not (Test-Path -LiteralPath $destination)) 'Uninstall removes only its managed install'
    foreach($name in @('THEOS','THEOSMAKE_HOME')) { Check ([Environment]::GetEnvironmentVariable($name,'User') -eq $before[$name]) "Uninstall restores $name" }
    $expectedPath=(@($before['Path'] -split ';'|Where-Object {$_}) -join ';')
    Check ([Environment]::GetEnvironmentVariable('Path','User') -eq $expectedPath) 'Uninstall preserves prior PATH entries'
    $rawPathAfter=Get-RawUserPath
    $expectedRaw=(@(([string]$rawPathBefore.Value) -split ';'|Where-Object {$_}) -join ';')
    Check ($rawPathAfter.Value -ceq $expectedRaw) 'Install and uninstall keep unexpanded %VAR% PATH entries'
    Check ($null -eq $rawPathBefore.Kind -or $rawPathAfter.Kind -eq $rawPathBefore.Kind) 'Install and uninstall keep the PATH registry type'
    [IO.File]::WriteAllText((Join-Path $testRoot 'results.json'),(@{status='passed';checks=$results;recordedUtc=[DateTime]::UtcNow.ToString('o')}|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
} finally {
    # Preserve the user's exact starting environment even if a test assertion failed.
    foreach($name in $names){
        if($name -eq 'Path'){
            $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
            try {
                if($null -eq $rawPathBefore.Value){$key.DeleteValue('Path',$false)}
                else{$key.SetValue('Path',[string]$rawPathBefore.Value,$rawPathBefore.Kind)}
            } finally {$key.Dispose()}
        }
        elseif($null -eq $before[$name]){[Environment]::SetEnvironmentVariable($name,[NullString]::Value,'User')}else{[Environment]::SetEnvironmentVariable($name,[string]$before[$name],'User')}
        if($null -eq $processBefore[$name]){[Environment]::SetEnvironmentVariable($name,[NullString]::Value,'Process')}else{[Environment]::SetEnvironmentVariable($name,[string]$processBefore[$name],'Process')}
    }
    Set-Location -LiteralPath $project
}
Write-Host "Install lifecycle passed: $testRoot"
