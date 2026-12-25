[CmdletBinding()]
param(
    [string]$RuntimeSource,
    [string]$Destination=(Join-Path $env:LOCALAPPDATA 'TheosMake'),
    [string]$SdkPath,
    [switch]$NoEnvironment,
    [switch]$NoDesktopShortcut=$true,
    [string]$DesktopDirectory,
    # The manager owns its extracted temporary runtime and lets it be moved
    # into place; without this switch the source is copied and left unchanged.
    [switch]$MoveSource
)
$ErrorActionPreference='Stop'
if (-not $RuntimeSource) { $RuntimeSource=Join-Path $PSScriptRoot 'runtime' }
& (Join-Path $PSScriptRoot 'tools\Test-Prerequisites.ps1')
function Restore-Environment([string]$Name,$Value) {
    if ($null -eq $Value) { [Environment]::SetEnvironmentVariable($Name,[NullString]::Value,'User') }
    else { [Environment]::SetEnvironmentVariable($Name,[string]$Value,'User') }
}
# The user Path is normally REG_EXPAND_SZ with entries such as
# %USERPROFILE%\AppData\Local\Microsoft\WindowsApps. [Environment]::GetEnvironmentVariable
# returns it expanded, and writing that back hard-codes every variable, so the
# raw value and its registry type are read and written directly.
function Get-UserPathRaw {
    $key=[Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment',$false)
    if($null -eq $key){return [pscustomobject]@{Value=$null;Kind=$null}}
    try {
        $value=$key.GetValue('Path',$null,[Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        $kind=if($null -ne $value){$key.GetValueKind('Path')}else{$null}
        return [pscustomobject]@{Value=$value;Kind=$kind}
    } finally {$key.Dispose()}
}
function Set-UserPathRaw($Value,$Kind) {
    $key=[Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Environment')
    try {
        if($null -eq $Value){$key.DeleteValue('Path',$false);return}
        if($Kind -ne [Microsoft.Win32.RegistryValueKind]::String){$Kind=[Microsoft.Win32.RegistryValueKind]::ExpandString}
        $key.SetValue('Path',[string]$Value,$Kind)
    } finally {$key.Dispose()}
}
function Get-UserPathWithShimFirst($Raw,[string]$Shim) {
    # Compare expanded forms so an existing %VAR%-based spelling of the shim is
    # also recognised, but keep every other entry exactly as written.
    $entries=@(([string]$Raw.Value) -split ';' | Where-Object { $_ -and [Environment]::ExpandEnvironmentVariables($_).TrimEnd('\') -ine $Shim })
    return (@($Shim)+$entries) -join ';'
}
function Move-RuntimeSource([string]$Source,[string]$Target) {
    # A rename needs one volume and no open handles. Antivirus scanners often
    # hold freshly extracted programs for a moment, so retry before copying.
    if([IO.Path]::GetPathRoot($Source) -ine [IO.Path]::GetPathRoot($Target)){return $false}
    if((Get-Item -LiteralPath $Source).Attributes -band [IO.FileAttributes]::ReparsePoint){return $false}
    for($attempt=0;$attempt -lt 10;$attempt++){
        try {[IO.Directory]::Move($Source,$Target);return $true}
        catch [IO.IOException],[UnauthorizedAccessException] {Start-Sleep -Milliseconds 300}
    }
    return $false
}
function Send-EnvironmentChange {
    if(-not ('TheosMake.EnvironmentNotification' -as [type])){
        Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; namespace TheosMake { public static class EnvironmentNotification { [DllImport("user32.dll",CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageTimeout(IntPtr h,uint m,IntPtr w,string l,uint f,uint t,out IntPtr r); } }'
    }
    $notification=[IntPtr]::Zero
    [TheosMake.EnvironmentNotification]::SendMessageTimeout([IntPtr]0xffff,0x1a,[IntPtr]::Zero,'Environment',2,3000,[ref]$notification)|Out-Null
}
function Get-InstallSettingsShortcutPlan([string]$PrimaryPath,[string]$NewVersion) {
    $plan=[pscustomobject]@{Path=$PrimaryPath;PreviousBytes=$null;ReusesExisting=$false;WriteAttempted=$false}
    if(-not(Test-Path -LiteralPath $PrimaryPath)){return $plan}
    try {
        if(-not(Test-Path -LiteralPath $PrimaryPath -PathType Leaf) -or ((Get-Item -LiteralPath $PrimaryPath).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Existing shortcut is not a regular file.'}
        $before=[IO.File]::ReadAllBytes($PrimaryPath)
        $shell=New-Object -ComObject WScript.Shell
        try {
            $link=$shell.CreateShortcut($PrimaryPath)
            try {$target=$link.TargetPath;$arguments=$link.Arguments}
            finally {[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)}
        } finally {[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)}
        if($arguments -or -not [IO.Path]::IsPathRooted($target) -or (Split-Path $target -Leaf) -ine 'theosmake-settings.exe'){throw 'Existing shortcut is not an owned settings entry.'}
        $target=[IO.Path]::GetFullPath($target)
        $shim=Split-Path $target -Parent
        $oldRoot=Split-Path $shim -Parent
        if((Split-Path $shim -Leaf) -ine 'shims' -or $oldRoot -eq [IO.Path]::GetPathRoot($oldRoot).TrimEnd('\')){throw 'Existing target has an unexpected layout.'}
        $ownerPath=Join-Path $oldRoot '.theosmake-install.json'
        $identityPath=Join-Path $oldRoot '.theosmake-runtime.json'
        foreach($path in @($oldRoot,$shim,$target,$ownerPath,$identityPath)){
            if(-not(Test-Path -LiteralPath $path) -or ((Get-Item -LiteralPath $path).Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'Existing installation ownership is unavailable.'}
        }
        $owner=[IO.File]::ReadAllText($ownerPath,[Text.Encoding]::UTF8)|ConvertFrom-Json
        $identity=[IO.File]::ReadAllText($identityPath,[Text.Encoding]::UTF8)|ConvertFrom-Json
        if($owner.schema -ne 1 -or $owner.destination -ine $oldRoot -or $owner.desktopShortcut -ine $PrimaryPath -or $owner.desktopShortcutTarget -ine $target -or $identity.backend -cne 'win32'){throw 'Existing installation does not own this shortcut.'}
        if([string]$identity.version -notmatch '^(\d+\.\d+\.\d+)(?:-[A-Za-z0-9.-]+)?$'){throw 'Old version is invalid.'}
        $oldVersion=[version]$Matches[1]
        if($NewVersion -notmatch '^(\d+\.\d+\.\d+)(?:-[A-Za-z0-9.-]+)?$' -or $oldVersion -ge [version]$Matches[1]){throw 'Existing shortcut does not belong to an older release.'}
        if([Convert]::ToBase64String([IO.File]::ReadAllBytes($PrimaryPath)) -cne [Convert]::ToBase64String($before)){throw 'Existing shortcut changed during ownership inspection.'}
        $plan.PreviousBytes=$before
        $plan.ReusesExisting=$true
        return $plan
    } catch {
        # A matching filename alone never grants permission to replace a link.
    }
    do {$plan.Path=Join-Path (Split-Path $PrimaryPath -Parent) ('TheosMake '+$NewVersion+' '+[Guid]::NewGuid().ToString('N').Substring(0,8)+'.lnk')}
    while(Test-Path -LiteralPath $plan.Path)
    return $plan
}
function Save-InstallSettingsShortcut($Plan,[string]$Target,[string]$WorkingDirectory) {
    if($Plan.ReusesExisting){
        if(-not(Test-Path -LiteralPath $Plan.Path -PathType Leaf) -or [Convert]::ToBase64String([IO.File]::ReadAllBytes($Plan.Path)) -cne [Convert]::ToBase64String($Plan.PreviousBytes)){throw 'Owned settings shortcut changed before installation; refusing to overwrite it.'}
    } elseif(Test-Path -LiteralPath $Plan.Path){throw 'Settings shortcut destination appeared during installation; refusing to overwrite it.'}
    $shell=New-Object -ComObject WScript.Shell
    try {
        $link=$shell.CreateShortcut($Plan.Path)
        try {
            $link.TargetPath=$Target
            $link.Arguments=''
            $link.WorkingDirectory=$WorkingDirectory
            $link.IconLocation=$Target+',0'
            $link.Description='TheosMake build settings'
            $Plan.WriteAttempted=$true
            $link.Save()
        } finally {[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)}
    } finally {[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)}
}
function Restore-InstallSettingsShortcut($Plan) {
    if($null -eq $Plan -or -not $Plan.WriteAttempted){return}
    if($Plan.ReusesExisting){[IO.File]::WriteAllBytes($Plan.Path,$Plan.PreviousBytes)}
    elseif(Test-Path -LiteralPath $Plan.Path -PathType Leaf){Remove-Item -LiteralPath $Plan.Path -Force}
    $Plan.WriteAttempted=$false
}
function Register-ExistingInstallation([string]$Root,[string]$Version,[string]$DesiredShortcut,[bool]$ManageEnvironment) {
    # Re-register a healthy identical release without replacing runtime files,
    # settings, SDKs, or the previous-version uninstall fallback.
    $ownerPath=Join-Path $Root '.theosmake-install.json'
    if((Get-Item -LiteralPath $ownerPath).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'Existing ownership marker cannot be a reparse point.'}
    $before=[IO.File]::ReadAllBytes($ownerPath)
    $owner=[Text.Encoding]::UTF8.GetString($before).TrimStart([char]0xfeff)|ConvertFrom-Json
    if($owner.schema -ne 1 -or $owner.destination -ine $Root){throw 'Existing ownership marker does not match installation.'}
    if(-not $ManageEnvironment -and -not $DesiredShortcut){return}
    $userPath=Get-UserPathRaw
    $userTheos=[Environment]::GetEnvironmentVariable('THEOS','User')
    $userHome=[Environment]::GetEnvironmentVariable('THEOSMAKE_HOME','User')
    $processPath=$env:PATH
    $processTheos=$env:THEOS
    $processHome=$env:THEOSMAKE_HOME
    $plan=$null
    $environmentAttempted=$false
    $markerAttempted=$false
    try {
        if($DesiredShortcut){
            # Same-version links are reused only when the install marker owns
            # them and the actual target and arguments still match.
            $candidateShortcut=$DesiredShortcut
            if($owner.desktopShortcut -and
               (Split-Path $owner.desktopShortcut -Parent) -ieq (Split-Path $DesiredShortcut -Parent) -and
               [IO.Path]::GetExtension($owner.desktopShortcut) -ieq '.lnk'){
                $candidateShortcut=$owner.desktopShortcut
            }
            if($owner.desktopShortcut -ieq $candidateShortcut -and
               $owner.desktopShortcutTarget -ieq (Join-Path $Root 'shims/theosmake-settings.exe') -and
               (Test-Path -LiteralPath $candidateShortcut -PathType Leaf) -and
               -not ((Get-Item -LiteralPath $candidateShortcut).Attributes -band [IO.FileAttributes]::ReparsePoint)){
                $linkBytes=[IO.File]::ReadAllBytes($candidateShortcut)
                $shell=New-Object -ComObject WScript.Shell
                try {
                    $link=$shell.CreateShortcut($candidateShortcut)
                    try {$owned=($link.TargetPath -ieq $owner.desktopShortcutTarget -and -not $link.Arguments)}
                    finally {[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)}
                } finally {[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)}
                if($owned){$plan=[pscustomobject]@{Path=$candidateShortcut;PreviousBytes=$linkBytes;ReusesExisting=$true;WriteAttempted=$false}}
            }
            if($null -eq $plan){$plan=Get-InstallSettingsShortcutPlan $DesiredShortcut $Version}
            $target=Join-Path $Root 'shims/theosmake-settings.exe'
            Save-InstallSettingsShortcut $plan $target $Root
            $owner | Add-Member -NotePropertyName desktopShortcut -NotePropertyValue $plan.Path -Force
            $owner | Add-Member -NotePropertyName desktopShortcutTarget -NotePropertyValue $target -Force
        }
        if($ManageEnvironment){
            if(-not $owner.environmentManaged){
                # A previously private install may now become the default.
                # Never record the installation itself as its uninstall fallback.
                $previousHome=if($userHome -ieq $Root){$null}else{$userHome}
                $previousTheos=if($userTheos -ieq (Join-Path $Root 'theos').Replace('\','/')){$null}else{$userTheos}
                $owner | Add-Member -NotePropertyName previousHome -NotePropertyValue $previousHome -Force
                $owner | Add-Member -NotePropertyName previousTheos -NotePropertyValue $previousTheos -Force
            }
            $environmentAttempted=$true
            $shim=Join-Path $Root 'shims'
            Set-UserPathRaw (Get-UserPathWithShimFirst $userPath $shim) $userPath.Kind
            [Environment]::SetEnvironmentVariable('THEOSMAKE_HOME',$Root,'User')
            [Environment]::SetEnvironmentVariable('THEOS',(Join-Path $Root 'theos').Replace('\','/'),'User')
            $env:PATH=$shim+';'+$env:PATH
            $env:THEOSMAKE_HOME=$Root
            $env:THEOS=(Join-Path $Root 'theos').Replace('\','/')
            $owner | Add-Member -NotePropertyName environmentManaged -NotePropertyValue $true -Force
        }
        if([Convert]::ToBase64String([IO.File]::ReadAllBytes($ownerPath)) -cne [Convert]::ToBase64String($before)){throw 'Installation ownership changed while registering.'}
        $markerAttempted=$true
        [IO.File]::WriteAllText($ownerPath,($owner|ConvertTo-Json -Depth 8),[Text.UTF8Encoding]::new($false))
        if($ManageEnvironment){Send-EnvironmentChange}
        Write-Host "Registered existing TheosMake: $Root"
        if($plan){Write-Host "Desktop settings: $($plan.Path)"}
    } catch {
        $registrationFailure=$_
        if($markerAttempted){
            try {
                if([Convert]::ToBase64String([IO.File]::ReadAllBytes($ownerPath)) -cne [Convert]::ToBase64String($before)){
                    [IO.File]::WriteAllBytes($ownerPath,$before)
                }
            } catch {Write-Warning ('Could not restore ownership marker: '+$_.Exception.Message)}
        }
        try {Restore-InstallSettingsShortcut $plan}
        catch {Write-Warning ('Could not restore settings shortcut: '+$_.Exception.Message)}
        if($environmentAttempted){
            try {Set-UserPathRaw $userPath.Value $userPath.Kind} catch {Write-Warning ('Could not restore PATH: '+$_.Exception.Message)}
            try {Restore-Environment 'THEOS' $userTheos} catch {Write-Warning ('Could not restore THEOS: '+$_.Exception.Message)}
            try {Restore-Environment 'THEOSMAKE_HOME' $userHome} catch {Write-Warning ('Could not restore THEOSMAKE_HOME: '+$_.Exception.Message)}
            $env:PATH=$processPath
            $env:THEOS=$processTheos
            $env:THEOSMAKE_HOME=$processHome
            try {Send-EnvironmentChange} catch {Write-Warning ('Could not broadcast the restored environment: '+$_.Exception.Message)}
        }
        throw $registrationFailure
    }
}
$utf8=[Text.UTF8Encoding]::new($false)
$shortcutPath=$null
$shortcutPlan=$null
$shortcutTarget=$null
if (-not $NoDesktopShortcut) {
    $desktop=if($DesktopDirectory){[IO.Path]::GetFullPath($DesktopDirectory)}else{[Environment]::GetFolderPath('DesktopDirectory')}
    if (-not $desktop -or -not (Test-Path -LiteralPath $desktop -PathType Container)) { throw 'Desktop directory does not exist. Use -DesktopDirectory or -NoDesktopShortcut.' }
    # Use ASCII in the PowerShell source to support Windows PowerShell 5.1.
    $shortcutPath=Join-Path $desktop ('TheosMake '+[char]0x8bbe+[char]0x7f6e+'.lnk')
}
$destinationPath=[IO.Path]::GetFullPath($Destination).TrimEnd('\')
if ([Environment]::Is64BitProcess -ne $true) { throw 'Use 64-bit PowerShell for the x64 runtime.' }
if ($destinationPath -eq [IO.Path]::GetPathRoot($destinationPath).TrimEnd('\') -or $destinationPath -match '\s') { throw 'Choose a non-root installation directory without spaces (upstream Theos limitation).' }
if (-not (Test-Path -LiteralPath (Join-Path $RuntimeSource '.theosmake-runtime.json'))) {
    if (-not $SdkPath) { throw 'Supply -SdkPath with a Windows-ready iPhoneOS SDK to prepare the runtime, or supply -RuntimeSource.' }
    & (Join-Path $PSScriptRoot 'tools\Bootstrap.ps1') -SdkPath $SdkPath -RuntimeDirectory $RuntimeSource
    if (-not $?) { throw 'Bootstrap failed.' }
}
$sourcePath=(Resolve-Path -LiteralPath $RuntimeSource).Path.TrimEnd('\')
$sourceRuntimeInfo=[IO.File]::ReadAllText((Join-Path $sourcePath '.theosmake-runtime.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json
if (-not (Test-Path -LiteralPath (Join-Path $sourcePath 'shims/theosmake-settings.exe') -PathType Leaf)) { throw 'Runtime is missing the native settings program.' }
$sdkToCopy=$null
$availableSdks=@(Get-ChildItem -Path (Join-Path $sourcePath 'theos\sdks\iPhoneOS*.sdk\SDKSettings.plist') -ErrorAction SilentlyContinue)
if ($SdkPath) {
    $sdkToCopy=(Resolve-Path -LiteralPath $SdkPath).Path
    if ((Split-Path $sdkToCopy -Leaf) -notmatch '^iPhoneOS[0-9.]+\.sdk$' -or -not (Test-Path -LiteralPath (Join-Path $sdkToCopy 'SDKSettings.plist'))) { throw 'Supply a Windows-ready iPhoneOS<version>.sdk directory with SDKSettings.plist.' }
} elseif (-not $availableSdks.Count) {
    throw 'This runtime does not contain an Apple SDK. Supply -SdkPath with your own Windows-ready iPhoneOS<version>.sdk directory.'
}
if ($sourcePath -eq $destinationPath -or $sourcePath.StartsWith($destinationPath+'\',[StringComparison]::OrdinalIgnoreCase) -or $destinationPath.StartsWith($sourcePath+'\',[StringComparison]::OrdinalIgnoreCase)) { throw 'Source and destination must be separate, non-overlapping directories.' }
if (Test-Path -LiteralPath $destinationPath) {
    if ((Get-Item -LiteralPath $destinationPath).Attributes -band [IO.FileAttributes]::ReparsePoint) { throw 'Installation destination cannot be a reparse point.' }
    if (-not (Test-Path -LiteralPath (Join-Path $destinationPath '.theosmake-install.json'))) { throw 'Destination exists and is not managed by this installer.' }
    $existingRuntimeInfo=[IO.File]::ReadAllText((Join-Path $destinationPath '.theosmake-runtime.json'),[Text.Encoding]::UTF8) | ConvertFrom-Json
    if($existingRuntimeInfo.version -cne $sourceRuntimeInfo.version) {
        throw "Destination contains TheosMake $($existingRuntimeInfo.version); this package is $($sourceRuntimeInfo.version). Choose a new -Destination to keep the old version, or uninstall it before upgrading. No files were replaced."
    }
    & (Join-Path $destinationPath 'shims\theosmake.exe') doctor
    if ($LASTEXITCODE -ne 0) { throw 'Existing install failed doctor. Uninstall it before reinstalling.' }
    Register-ExistingInstallation $destinationPath $sourceRuntimeInfo.version $shortcutPath (-not $NoEnvironment)
    Write-Host "Already installed: $destinationPath"
    return
}
$parent=Split-Path $destinationPath -Parent
New-Item -ItemType Directory -Path $parent -Force | Out-Null
$stage=$destinationPath+'.install-'+[Guid]::NewGuid().ToString('N')
$originalUserPath=Get-UserPathRaw
$originalUserTheos=[Environment]::GetEnvironmentVariable('THEOS','User')
$originalUserHome=[Environment]::GetEnvironmentVariable('THEOSMAKE_HOME','User')
$originalProcessPath=$env:PATH
$originalProcessTheos=$env:THEOS
$originalProcessHome=$env:THEOSMAKE_HOME
$environmentStarted=$false
$destinationMoved=$false
if ($shortcutPath -and (Test-Path -LiteralPath $shortcutPath)) {
    $shortcutPlan=Get-InstallSettingsShortcutPlan $shortcutPath $sourceRuntimeInfo.version
    $shortcutPath=$shortcutPlan.Path
} elseif($shortcutPath) {
    $shortcutPlan=Get-InstallSettingsShortcutPlan $shortcutPath $sourceRuntimeInfo.version
}
try {
    if (-not ($MoveSource -and (Move-RuntimeSource $sourcePath $stage))) {
        New-Item -ItemType Directory -Path $stage -Force | Out-Null
        & robocopy.exe $sourcePath $stage /E /MT:8 /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw 'Runtime copy failed.' }
    }
    foreach($directory in @('home','tmp')) {
        New-Item -ItemType Directory -Path (Join-Path $stage $directory) -Force | Out-Null
    }
    Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'Uninstall.ps1') -Destination (Join-Path $stage 'Uninstall.ps1') -Force
    if ($sdkToCopy) {
        & robocopy.exe $sdkToCopy (Join-Path $stage ('theos\sdks\'+(Split-Path $sdkToCopy -Leaf))) /E /NFL /NDL /NJH /NJS /NP | Out-Null
        if ($LASTEXITCODE -ge 8) { throw 'Copying the supplied SDK failed.' }
    }
    $oldHome=$env:THEOSMAKE_HOME
    try {
        $env:THEOSMAKE_HOME=$stage
        # One pass over the installed files covers both a damaged source and a
        # failed copy, before any other bundled program is started.
        if (Test-Path -LiteralPath (Join-Path $stage 'runtime-manifest.json')) {
            & (Join-Path $stage 'shims\theosmake.exe') verify-runtime
            if ($LASTEXITCODE -ne 0) { throw 'The runtime is incomplete or modified; checksum verification failed.' }
        }
        & (Join-Path $stage 'shims\theosmake.exe') doctor
        if ($LASTEXITCODE -ne 0) { throw 'Installation failed its runtime check.' }
    } finally { $env:THEOSMAKE_HOME=$oldHome }
    $shortcutTarget=Join-Path $destinationPath 'shims/theosmake-settings.exe'
    $state=[ordered]@{schema=1;destination=$destinationPath;installedUtc=[DateTime]::UtcNow.ToString('o');environmentManaged=(-not $NoEnvironment);previousTheos=[Environment]::GetEnvironmentVariable('THEOS','User');previousHome=[Environment]::GetEnvironmentVariable('THEOSMAKE_HOME','User');desktopShortcut=$shortcutPath;desktopShortcutTarget=$shortcutTarget}
    [IO.File]::WriteAllText((Join-Path $stage '.theosmake-install.json'),($state | ConvertTo-Json),$utf8)
    Move-Item -LiteralPath $stage -Destination $destinationPath
    $destinationMoved=$true
    if ($shortcutPath) {
        Save-InstallSettingsShortcut $shortcutPlan $shortcutTarget $destinationPath
    }
    if (-not $NoEnvironment) {
        $environmentStarted=$true
        $shim=Join-Path $destinationPath 'shims'
        $oldPath=Get-UserPathRaw
        Set-UserPathRaw (Get-UserPathWithShimFirst $oldPath $shim) $oldPath.Kind
        [Environment]::SetEnvironmentVariable('THEOSMAKE_HOME',$destinationPath,'User')
        [Environment]::SetEnvironmentVariable('THEOS',(Join-Path $destinationPath 'theos').Replace('\','/'),'User')
        $env:PATH=$shim+';'+$env:PATH
        $env:THEOSMAKE_HOME=$destinationPath
        $env:THEOS=(Join-Path $destinationPath 'theos').Replace('\','/')
        Send-EnvironmentChange
    }
    Write-Host "Installed TheosMake: $destinationPath"
    Write-Host 'Open a new terminal, then cd to a Theos project and run make.'
    if ($shortcutPath) { Write-Host "Desktop settings: $shortcutPath" }
} catch {
    try { Restore-InstallSettingsShortcut $shortcutPlan }
    catch { Write-Warning ('Could not restore the settings shortcut during rollback: '+$_.Exception.Message) }
    if ($environmentStarted) {
        Set-UserPathRaw $originalUserPath.Value $originalUserPath.Kind
        Restore-Environment 'THEOS' $originalUserTheos
        Restore-Environment 'THEOSMAKE_HOME' $originalUserHome
        $env:PATH=$originalProcessPath
        $env:THEOS=$originalProcessTheos
        $env:THEOSMAKE_HOME=$originalProcessHome
        try { Send-EnvironmentChange } catch { Write-Warning ('Could not broadcast the restored environment: '+$_.Exception.Message) }
    }
    if (Test-Path -LiteralPath $stage) {
        $checked=[IO.Path]::GetFullPath($stage)
        if ((Split-Path $checked -Parent) -ne $parent -or -not (Split-Path $checked -Leaf).StartsWith((Split-Path $destinationPath -Leaf)+'.install-')) { throw 'Unexpected staging path; refusing cleanup.' }
        $deletePath=if($checked.StartsWith('\\?\')){$checked}elseif($checked.StartsWith('\\')){'\\?\UNC\'+$checked.Substring(2)}else{'\\?\'+$checked}
        Remove-Item -LiteralPath $deletePath -Recurse -Force
    }
    if ($destinationMoved -and (Test-Path -LiteralPath $destinationPath)) {
        $checked=[IO.Path]::GetFullPath($destinationPath).TrimEnd('\')
        $ownedMarker=Join-Path $checked '.theosmake-install.json'
        if ($checked -ine $destinationPath -or (Split-Path $checked -Parent) -ine $parent -or $checked -eq [IO.Path]::GetPathRoot($checked).TrimEnd('\') -or ((Get-Item -LiteralPath $checked).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw 'Unexpected installed path; refusing rollback cleanup.' }
        $ownedState=[IO.File]::ReadAllText($ownedMarker,[Text.Encoding]::UTF8) | ConvertFrom-Json
        if ($ownedState.destination -ine $checked -or $ownedState.installedUtc -cne $state.installedUtc) { throw 'Installation marker changed; refusing rollback cleanup.' }
        # Only this newly created, marker-checked destination is removed.
        $deletePath=if($checked.StartsWith('\\?\')){$checked}elseif($checked.StartsWith('\\')){'\\?\UNC\'+$checked.Substring(2)}else{'\\?\'+$checked}
        Remove-Item -LiteralPath $deletePath -Recurse -Force
    }
    throw
}
