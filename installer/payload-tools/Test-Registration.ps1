[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$FixtureDirectory)
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath($FixtureDirectory)
if(Test-Path -LiteralPath $root){throw 'Choose a new isolated fixture directory.'}
$errors=$null
$tokens=$null
$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $PSScriptRoot 'Install.ps1'),[ref]$tokens,[ref]$errors)
if($errors.Count){throw ($errors|Out-String)}
foreach($function in $ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst]},$false)){
    . ([scriptblock]::Create($function.Extent.Text))
}
$runtime=Join-Path $root 'runtime'
$desktop=Join-Path $root 'desktop'
New-Item -ItemType Directory -Path (Join-Path $runtime 'shims'),$desktop -Force|Out-Null
$settings=Join-Path $runtime 'shims/theosmake-settings.exe'
[IO.File]::WriteAllText($settings,'fixture executable is never run')
$ownerPath=Join-Path $runtime '.theosmake-install.json'
$primary=Join-Path $desktop 'TheosMake Settings.lnk'
$utf8=[Text.UTF8Encoding]::new($false)
$state=[ordered]@{schema=1;destination=$runtime;environmentManaged=$true;previousHome='C:\PreviousTheos';previousTheos='C:/PreviousTheos/theos';desktopShortcut=$null;desktopShortcutTarget=$null;installedUtc='fixture'}
[IO.File]::WriteAllText($ownerPath,($state|ConvertTo-Json),$utf8)
$config=Join-Path $runtime 'user-config-fixture.json'
[IO.File]::WriteAllText($config,'{"jobs":7}', $utf8)
$oldConfig=[Convert]::ToBase64String([IO.File]::ReadAllBytes($config))
Register-ExistingInstallation $runtime '0.1.4-dev' $primary $false
Register-ExistingInstallation $runtime '0.1.4-dev' $primary $false
if(@(Get-ChildItem -LiteralPath $desktop -Filter '*.lnk').Count -ne 1){throw 'Repeated registration created duplicate shortcuts.'}
$after=[IO.File]::ReadAllText($ownerPath)|ConvertFrom-Json
if($after.previousHome -cne $state.previousHome -or $after.previousTheos -cne $state.previousTheos){throw 'Uninstall fallbacks changed.'}
if([Convert]::ToBase64String([IO.File]::ReadAllBytes($config)) -cne $oldConfig){throw 'User settings changed.'}
# Change the primary link to unrelated content. The installer must preserve it
# and reuse its recorded alternate link on the next registration.
$shell=New-Object -ComObject WScript.Shell
try {
    $link=$shell.CreateShortcut($primary)
    try {$link.TargetPath=Join-Path $env:SystemRoot 'notepad.exe';$link.Save()}
    finally {[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)}
} finally {[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)}
$unrelatedBytes=[Convert]::ToBase64String([IO.File]::ReadAllBytes($primary))
Register-ExistingInstallation $runtime '0.1.4-dev' $primary $false
Register-ExistingInstallation $runtime '0.1.4-dev' $primary $false
if(@(Get-ChildItem -LiteralPath $desktop -Filter '*.lnk').Count -ne 2){throw 'Alternate shortcut was not reused.'}
if([Convert]::ToBase64String([IO.File]::ReadAllBytes($primary)) -cne $unrelatedBytes){throw 'Unrelated shortcut changed.'}
$ownerBefore=[Convert]::ToBase64String([IO.File]::ReadAllBytes($ownerPath))
Register-ExistingInstallation $runtime '0.1.4-dev' $null $false
if([Convert]::ToBase64String([IO.File]::ReadAllBytes($ownerPath)) -cne $ownerBefore){throw 'NoEnvironment/NoDesktop registration changed ownership.'}
$failureDesktop=Join-Path $root 'failure-desktop'
New-Item -ItemType Directory -Path $failureDesktop|Out-Null
$failureLink=Join-Path $failureDesktop 'Failure Settings.lnk'
$oldAttributes=[IO.File]::GetAttributes($ownerPath)
$failed=$false
try {
    [IO.File]::SetAttributes($ownerPath,($oldAttributes -bor [IO.FileAttributes]::ReadOnly))
    try {Register-ExistingInstallation $runtime '0.1.4-dev' $failureLink $false}
    catch {$failed=$true}
} finally {[IO.File]::SetAttributes($ownerPath,$oldAttributes)}
if(-not $failed){throw 'Expected read-only marker registration failure did not occur.'}
if(Test-Path -LiteralPath $failureLink){throw 'Failed registration left new shortcut behind.'}
if([Convert]::ToBase64String([IO.File]::ReadAllBytes($ownerPath)) -cne $ownerBefore){throw 'Failed registration changed ownership.'}
$result=[ordered]@{status='passed';sameVersionReusesShortcut=$true;preservesFallbacks=$true;preservesSettings=$true;preservesUnrelatedShortcut=$true;reusesAlternateShortcut=$true;noRegistrationSwitchesNoOp=$true;readonlyOwnershipFailureRollsBackShortcut=$true;userEnvironmentModified=$false}
[IO.File]::WriteAllText((Join-Path $root 'results.json'),($result|ConvertTo-Json),$utf8)
$result|ConvertTo-Json
