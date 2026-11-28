[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$InstallerDirectory,[Parameter(Mandatory=$true)][string]$OutputDirectory,[string]$SdkPath)
$ErrorActionPreference='Stop'
$installer=(Resolve-Path -LiteralPath $InstallerDirectory).Path
$output=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if(Test-Path -LiteralPath $output){throw 'Choose a new isolated installation test directory'}
if($output -eq [IO.Path]::GetPathRoot($output).TrimEnd('\')){throw 'Do not test at a drive root'}
New-Item -ItemType Directory -Path $output | Out-Null
$desktop=Join-Path $output 'desktop'
New-Item -ItemType Directory -Path $desktop | Out-Null
$destination=Join-Path $output 'installed'
$utf8=[Text.UTF8Encoding]::new($false)
$before=@{};foreach($name in @('Path','THEOS','THEOSMAKE_HOME')){$before[$name]=[Environment]::GetEnvironmentVariable($name,'User')}
$checks=[Collections.Generic.List[string]]::new()
function Assert-Install([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message};$checks.Add($Message);Write-Host ('[OK] '+$Message)}
function Read-LinkTarget([string]$Path){
 $shell=New-Object -ComObject WScript.Shell
 try{$link=$shell.CreateShortcut($Path);try{return $link.TargetPath}finally{[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)}}finally{[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($shell)}
}
try{
 $argsInstall=@{RuntimeSource=(Join-Path $installer 'runtime');Destination=$destination;NoEnvironment=$true;DesktopDirectory=$desktop}
 if($SdkPath){$argsInstall.SdkPath=$SdkPath}
 & (Join-Path $installer 'Install.ps1') @argsInstall
 $state=[IO.File]::ReadAllText((Join-Path $destination '.theosmake-install.json'),[Text.Encoding]::UTF8)|ConvertFrom-Json
 Assert-Install (-not $state.environmentManaged) 'Isolated installation does not manage user environment'
 Assert-Install ((Split-Path $state.desktopShortcut -Parent) -ieq $desktop -and (Test-Path -LiteralPath $state.desktopShortcut)) 'Installer creates a desktop settings shortcut'
 Assert-Install ((Read-LinkTarget $state.desktopShortcut) -ieq (Join-Path $destination 'shims/theosmake-settings.exe')) 'Shortcut targets the installed native settings EXE'
 & (Join-Path $destination 'shims/theosmake.exe') verify-runtime
 Assert-Install ($LASTEXITCODE -eq 0) 'Installed runtime passes checksum verification'
 & (Join-Path $installer 'Install.ps1') @argsInstall
 Assert-Install (@(Get-ChildItem -LiteralPath $desktop -Filter '*.lnk').Count -eq 1) 'Repeated install keeps exactly one owned shortcut'
 $fixture=Join-Path $output 'project'
 & robocopy.exe (Join-Path $installer 'examples/hello-tweak') $fixture /E /XD .theos packages /R:0 /W:0 /NFL /NDL /NJH /NJS /NP | Out-Null
 if($LASTEXITCODE -ge 8){throw 'Could not copy installed-build fixture'}
 $makeArgs=@('package','FINALPACKAGE=1','COLOR=0','-j2',('HOME='+$output.Replace('\','/')+'/home'),('TMPDIR='+$output.Replace('\','/')+'/temp'),('THEOS_LIBRARY_PATH='+$output.Replace('\','/')+'/library'))
 foreach($name in @('home','temp','library')){New-Item -ItemType Directory -Path (Join-Path $output $name) -Force|Out-Null}
 Push-Location $fixture
 try{$log=@(& (Join-Path $destination 'shims/make.exe') @makeArgs 2>&1|ForEach-Object {$_.ToString()});$code=$LASTEXITCODE}finally{Pop-Location}
 [IO.File]::WriteAllText((Join-Path $output 'installed-build.log'),($log -join "`n"),$utf8)
 Assert-Install ($code -eq 0 -and @(Get-ChildItem -LiteralPath (Join-Path $fixture 'packages') -Filter '*.deb').Count -eq 1) 'Installed runtime compiles and packages a real tweak'
 & (Join-Path $destination 'Uninstall.ps1') -Destination $destination
 Assert-Install (-not(Test-Path -LiteralPath $destination) -and -not(Test-Path -LiteralPath $state.desktopShortcut)) 'Installed uninstaller removes its directory and owned shortcut'
 foreach($name in $before.Keys){Assert-Install ([Environment]::GetEnvironmentVariable($name,'User') -ceq $before[$name]) ('User environment unchanged: '+$name)}
 [IO.File]::WriteAllText((Join-Path $output 'results.json'),([ordered]@{status='passed';installer=$installer;checks=$checks.ToArray();desktop=$desktop;scope='New directory, private desktop, NoEnvironment; original installation untouched.'}|ConvertTo-Json -Depth 6),$utf8)
}catch{
 [IO.File]::WriteAllText((Join-Path $output 'results.json'),([ordered]@{status='failed';error=$_.Exception.Message;checks=$checks.ToArray()}|ConvertTo-Json -Depth 6),$utf8)
 throw
}
