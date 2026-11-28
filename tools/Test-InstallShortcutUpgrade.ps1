[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$InstallerDirectory,[Parameter(Mandatory=$true)][string]$OutputDirectory)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$installer=(Resolve-Path -LiteralPath $InstallerDirectory).Path
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if(Test-Path -LiteralPath $output){throw 'Use a new private shortcut audit directory.'}
if($output -eq [IO.Path]::GetPathRoot($output).TrimEnd('\')){throw 'Do not use a drive root for the fixture.'}
New-Item -ItemType Directory -Path $output|Out-Null
$utf8=[Text.UTF8Encoding]::new($false)
$checks=[Collections.Generic.List[string]]::new()
function Assert-Shortcut([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message};$checks.Add($Message);Write-Host ('[OK] '+$Message)}
function Read-ShortcutTarget([string]$Path){
    $shell=New-Object -ComObject WScript.Shell
    try{$link=$shell.CreateShortcut($Path);try{return $link.TargetPath}finally{[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)}}finally{[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)}
}
function Write-FixtureLink([string]$Path,[string]$Target,[string]$Arguments=''){
    $shell=New-Object -ComObject WScript.Shell
    try{
        $link=$shell.CreateShortcut($Path)
        try{$link.TargetPath=$Target;$link.Arguments=$Arguments;$link.Description='Original private fixture description';$link.Save()}
        finally{[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)}
    }finally{[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)}
}
function Byte-Identity([string]$Path){return [Convert]::ToBase64String([IO.File]::ReadAllBytes($Path))}
$beforeUser=@{};foreach($name in @('Path','THEOS','THEOSMAKE_HOME')){$beforeUser[$name]=[Environment]::GetEnvironmentVariable($name,'User')}
try{
    $tokens=$null;$parseErrors=$null
    $installFile=Join-Path $installer 'Install.ps1'
    $ast=[Management.Automation.Language.Parser]::ParseFile($installFile,[ref]$tokens,[ref]$parseErrors)
    if($parseErrors.Count){throw 'Installer has PowerShell parse errors.'}
    $runtimeSource=@($ast.ParamBlock.Parameters|Where-Object {$_.Name.VariablePath.UserPath -eq 'RuntimeSource'})
    Assert-Shortcut ($runtimeSource.Count -eq 1 -and $null -eq $runtimeSource[0].DefaultValue) 'RuntimeSource default remains inside the installer body for Windows PowerShell compatibility'
    $functionNames=@('Get-InstallSettingsShortcutPlan','Save-InstallSettingsShortcut','Restore-InstallSettingsShortcut')
    foreach($name in $functionNames){
        $functions=@($ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst]},$true)|Where-Object {$_.Name -ceq $name})
        if($functions.Count -ne 1){throw ('Expected one production installer function: '+$name)}
        . ([scriptblock]::Create($functions[0].Extent.Text))
    }
    $desktop=Join-Path $output 'desktop'
    $old=Join-Path $output 'old-install'
    $new=Join-Path $output 'new-install'
    New-Item -ItemType Directory -Path $desktop,(Join-Path $old 'shims'),(Join-Path $new 'shims') -Force|Out-Null
    $primary=Join-Path $desktop ('TheosMake '+[char]0x8bbe+[char]0x7f6e+'.lnk')
    $oldTarget=Join-Path $old 'shims/theosmake-settings.exe'
    $newTarget=Join-Path $new 'shims/theosmake-settings.exe'
    [IO.File]::WriteAllText($oldTarget,'private fixture only; never executed',$utf8)
    [IO.File]::WriteAllText($newTarget,'private fixture only; never executed',$utf8)
    $ownerPath=Join-Path $old '.theosmake-install.json'
    $identityPath=Join-Path $old '.theosmake-runtime.json'
    $owner=[ordered]@{schema=1;destination=$old;installedUtc=[DateTime]::UtcNow.ToString('o');environmentManaged=$false;desktopShortcut=$primary;desktopShortcutTarget=$oldTarget}
    $identity=[ordered]@{version='0.1.2-dev';backend='win32'}
    function Write-FixtureOwnership {
        [IO.File]::WriteAllText($ownerPath,($owner|ConvertTo-Json),$utf8)
        [IO.File]::WriteAllText($identityPath,($identity|ConvertTo-Json),$utf8)
    }
    Write-FixtureOwnership
    $plan=Get-InstallSettingsShortcutPlan $primary '0.1.4-dev'
    Assert-Shortcut ($plan.Path -ceq $primary -and -not $plan.ReusesExisting) 'Absent primary shortcut uses the main entry'
    Save-InstallSettingsShortcut $plan $newTarget $new
    Assert-Shortcut ((Read-ShortcutTarget $primary) -ieq $newTarget) 'Native COM creates the new settings entry'
    Restore-InstallSettingsShortcut $plan
    Assert-Shortcut (-not(Test-Path -LiteralPath $primary)) 'Failed fresh installation removes only its new shortcut'

    Write-FixtureLink $primary $oldTarget
    $original=Byte-Identity $primary
    $plan=Get-InstallSettingsShortcutPlan $primary '0.1.4-dev'
    Assert-Shortcut ($plan.Path -ceq $primary -and $plan.ReusesExisting -and [Convert]::ToBase64String($plan.PreviousBytes) -ceq $original) 'Matching old install marker grants reuse and retains exact original bytes'
    Save-InstallSettingsShortcut $plan $newTarget $new
    Assert-Shortcut ((Read-ShortcutTarget $primary) -ieq $newTarget -and @(Get-ChildItem -LiteralPath $desktop -Filter '*.lnk').Count -eq 1) 'Upgrade changes the main entry without creating a duplicate desktop shortcut'
    & (Join-Path $installer 'Uninstall.ps1') -Destination $old -KeepFiles
    Assert-Shortcut ((Test-Path -LiteralPath $primary) -and (Read-ShortcutTarget $primary) -ieq $newTarget) 'Old uninstaller target check preserves the entry that now points to the new version'
    try{throw 'Simulated later installation failure'}catch{Restore-InstallSettingsShortcut $plan}
    Assert-Shortcut ((Byte-Identity $primary) -ceq $original -and (Read-ShortcutTarget $primary) -ieq $oldTarget) 'Later installation failure restores the original shortcut byte for byte'

    $owner.desktopShortcut=Join-Path $desktop 'different-owned-entry.lnk'
    Write-FixtureOwnership
    $plan=Get-InstallSettingsShortcutPlan $primary '0.1.4-dev'
    Assert-Shortcut (-not $plan.ReusesExisting -and $plan.Path -cne $primary) 'A user-created link to an old settings EXE is preserved when its marker does not own that entry'
    Save-InstallSettingsShortcut $plan $newTarget $new
    Restore-InstallSettingsShortcut $plan
    Assert-Shortcut ((Byte-Identity $primary) -ceq $original -and -not(Test-Path -LiteralPath $plan.Path)) 'Unique-name fallback and rollback preserve the user link'
    $owner.desktopShortcut=$primary
    Write-FixtureOwnership
    Write-FixtureLink $primary $oldTarget '--user-custom-option'
    $custom=Byte-Identity $primary
    $plan=Get-InstallSettingsShortcutPlan $primary '0.1.4-dev'
    Assert-Shortcut (-not $plan.ReusesExisting -and (Byte-Identity $primary) -ceq $custom) 'Custom shortcut arguments prevent replacement'
    Write-FixtureLink $primary $oldTarget
    $original=Byte-Identity $primary

    [IO.File]::WriteAllText($ownerPath,'{broken',$utf8)
    $plan=Get-InstallSettingsShortcutPlan $primary '0.1.4-dev'
    Assert-Shortcut (-not $plan.ReusesExisting -and (Byte-Identity $primary) -ceq $original) 'Damaged installation metadata cannot authorize replacement'
    Write-FixtureOwnership
    $identity.version='0.1.4-dev';Write-FixtureOwnership
    $plan=Get-InstallSettingsShortcutPlan $primary '0.1.4-dev'
    Assert-Shortcut (-not $plan.ReusesExisting) 'Same-version shortcut is preserved as an independent existing entry'
    $identity.version='0.2.0-dev';Write-FixtureOwnership
    $plan=Get-InstallSettingsShortcutPlan $primary '0.1.4-dev'
    Assert-Shortcut (-not $plan.ReusesExisting) 'A newer installation is never replaced by shortcut downgrade'
    $identity.version='0.1.2-dev';Write-FixtureOwnership

    $plan=Get-InstallSettingsShortcutPlan $primary '0.1.4-dev'
    Write-FixtureLink $primary $newTarget
    $changed=Byte-Identity $primary
    $rejected=$false
    try{Save-InstallSettingsShortcut $plan $newTarget $new}catch{$rejected=$true}
    Restore-InstallSettingsShortcut $plan
    Assert-Shortcut ($rejected -and -not $plan.WriteAttempted -and (Byte-Identity $primary) -ceq $changed) 'A shortcut changed after ownership inspection is not overwritten or rolled back'
    [IO.File]::WriteAllText($primary,'user file that is not a valid shortcut',$utf8)
    $invalid=Byte-Identity $primary
    $plan=Get-InstallSettingsShortcutPlan $primary '0.1.4-dev'
    Assert-Shortcut (-not $plan.ReusesExisting -and $plan.Path -cne $primary -and (Byte-Identity $primary) -ceq $invalid) 'Invalid existing link data uses a unique name without modification'
    [IO.File]::WriteAllText($plan.Path,'concurrent user file',$utf8)
    $collision=Byte-Identity $plan.Path
    $rejected=$false
    try{Save-InstallSettingsShortcut $plan $newTarget $new}catch{$rejected=$true}
    Restore-InstallSettingsShortcut $plan
    Assert-Shortcut ($rejected -and (Byte-Identity $plan.Path) -ceq $collision) 'A unique-name collision is rejected without deleting the appeared file'
    foreach($name in $beforeUser.Keys){Assert-Shortcut ([Environment]::GetEnvironmentVariable($name,'User') -ceq $beforeUser[$name]) ('No user environment change: '+$name)}
    $report=[ordered]@{schema=1;status='passed';recordedUTC=[DateTime]::UtcNow.ToString('o');powerShellVersion=$PSVersionTable.PSVersion.ToString();installer=$installer;installSHA256=(Get-FileHash -LiteralPath $installFile).Hash;uninstallSHA256=(Get-FileHash -LiteralPath (Join-Path $installer 'Uninstall.ps1')).Hash;checks=$checks.ToArray();scope='Only production shortcut functions extracted from installer AST plus old uninstaller -KeepFiles against private fake markers. No runtime installation, real desktop shortcut, executable launch or user environment modification.'}
    [IO.File]::WriteAllText((Join-Path $output 'results.json'),($report|ConvertTo-Json -Depth 7),$utf8)
}catch{
    [IO.File]::WriteAllText((Join-Path $output 'failure.json'),([ordered]@{status='failed';error=$_.Exception.Message;powerShellVersion=$PSVersionTable.PSVersion.ToString();checks=$checks.ToArray()}|ConvertTo-Json -Depth 6),$utf8)
    throw
}
