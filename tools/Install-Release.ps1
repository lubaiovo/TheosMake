[CmdletBinding()]
param([string]$Destination,[switch]$DownloadOnly,[switch]$NoEnvironment)
$ErrorActionPreference='Stop'
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$root=Split-Path $PSScriptRoot -Parent
$release=Get-Content -LiteralPath (Join-Path $root 'release.lock.json') -Raw|ConvertFrom-Json
if($release.schema -ne 2 -or $release.repository -cne 'lubaiovo/TheosMake' -or
   $release.tag -notmatch '^v\d+\.\d+\.\d+$' -or $release.asset -notmatch '^TheosMake-Manager-[0-9.]+\.exe$' -or
   $release.runtimeVersion -notmatch '^\d+\.\d+\.\d+$' -or $release.bytes -le 0 -or
   $release.sha256 -notmatch '^[a-fA-F0-9]{64}$'){throw 'Invalid release metadata.'}
$cache=Join-Path $root '.cache/releases'
New-Item -ItemType Directory -Path $cache -Force|Out-Null
$exe=Join-Path $cache $release.asset
function Test-ReleaseFile([string]$File){
    if(-not(Test-Path -LiteralPath $File -PathType Leaf)){return $false}
    return (Get-Item -LiteralPath $File).Length -eq $release.bytes -and (Get-FileHash -LiteralPath $File -Algorithm SHA256).Hash -ieq $release.sha256
}
if(-not(Test-ReleaseFile $exe)){
    $part=$exe+'.'+[Guid]::NewGuid().ToString('N')+'.download'
    try{
        $url='https://github.com/'+$release.repository+'/releases/download/'+$release.tag+'/'+$release.asset
        Write-Host 'Downloading TheosMake manager...'
        $ProgressPreference='SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $part
        if(-not(Test-ReleaseFile $part)){throw 'Release SHA-256 or size mismatch.'}
        Move-Item -LiteralPath $part -Destination $exe -Force
    } finally {if(Test-Path -LiteralPath $part){Remove-Item -LiteralPath $part -Force}}
}
Write-Host 'Manager verified.'
if($DownloadOnly){Write-Host ('Manager: '+$exe);return}
function Invoke-Manager([string[]]$Arguments){
    $result=Join-Path $cache ('result-'+[Guid]::NewGuid().ToString('N')+'.json')
    $process=Start-Process -FilePath $exe -ArgumentList (@($Arguments)+@('--result',('"'+$result+'"'))) -WindowStyle Hidden -Wait -PassThru
    if(-not(Test-Path -LiteralPath $result)){throw ('Manager did not produce a result. Logs: '+$env:LOCALAPPDATA+'\TheosMakeSetup\logs')}
    $state=Get-Content -LiteralPath $result -Raw|ConvertFrom-Json
    if($process.ExitCode -ne 0 -or -not $state.success){throw ('Installation failed: '+$state.error)}
    return $state
}
$detected=Invoke-Manager @('--detect')
$detectedDestination=[string]$detected.detection.destination
$matchingDestination=(-not $Destination) -or ($Destination.TrimEnd('\','/') -ieq $detectedDestination.TrimEnd('\','/'))
if($detected.detection.status -eq 'ready' -and $matchingDestination -and ([version]($detected.detection.version -replace '-dev$','')) -ge ([version]$release.runtimeVersion)){
    Write-Host ('Already installed: '+$detected.detection.destination)
    return
}
# An upgrade carries the optional compilers and Swift over from the old version.
$mode=if($detected.detection.status -in @('ready','registration')){'--upgrade'}else{'--install'}
$arguments=@($mode,'--no-desktop-shortcut')
if(-not $Destination -and $detected.detection.status -eq 'registration' -and ($detected.detection.version -replace '-dev$','') -eq $release.runtimeVersion){$Destination=$detected.detection.destination}
if(-not $Destination){
    $base=$env:LOCALAPPDATA
    if(-not $base){$base=[Environment]::GetFolderPath('LocalApplicationData')}
    if($base -match '\s'){
        $filesystem=New-Object -ComObject Scripting.FileSystemObject
        try {$base=$filesystem.GetFolder($base).ShortPath}
        finally {[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($filesystem)}
    }
    $Destination=Join-Path $base ('TheosMake-'+$release.runtimeVersion)
}
if($Destination){
    if($Destination.Contains('"')){throw 'Invalid destination.'}
    $arguments+=@('--destination',('"'+$Destination+'"'))
}
if($NoEnvironment){$arguments+='--no-environment'}
Write-Host 'Installing TheosMake environment...'
Invoke-Manager $arguments|Out-Null
Write-Host 'Installed. Open a new CMD or PowerShell, cd to your project, and run make.'
