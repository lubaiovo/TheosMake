[CmdletBinding()]
param([string]$Destination,[switch]$DownloadOnly)
$ErrorActionPreference='Stop'
[Net.ServicePointManager]::SecurityProtocol=[Net.SecurityProtocolType]::Tls12
$root=Split-Path $PSScriptRoot -Parent
$release=Get-Content -LiteralPath (Join-Path $root 'release.lock.json') -Raw|ConvertFrom-Json
if($release.schema -ne 1 -or $release.repository -cne 'lubaiovo/TheosMake' -or
   $release.tag -notmatch '^v\d+\.\d+\.\d+$' -or $release.asset -notmatch '^TheosMake-Setup-[0-9.]+\.exe$' -or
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
        Write-Host 'Downloading TheosMake...'
        $ProgressPreference='SilentlyContinue'
        Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $part
        if(-not(Test-ReleaseFile $part)){throw 'Release SHA-256 or size mismatch.'}
        Move-Item -LiteralPath $part -Destination $exe -Force
    } finally {if(Test-Path -LiteralPath $part){Remove-Item -LiteralPath $part -Force}}
}
function Invoke-Setup([string[]]$Arguments){
    $result=Join-Path $cache ('result-'+[Guid]::NewGuid().ToString('N')+'.json')
    $process=Start-Process -FilePath $exe -ArgumentList (@($Arguments)+@('--result',('"'+$result+'"'))) -WindowStyle Hidden -Wait -PassThru
    if($process.ExitCode -ne 0 -or -not(Test-Path -LiteralPath $result)){throw ('Setup failed. Logs: '+$env:LOCALAPPDATA+'\TheosMakeSetup\logs')}
    $state=Get-Content -LiteralPath $result -Raw|ConvertFrom-Json
    if(-not $state.success){throw $state.error}
    return $state
}
Invoke-Setup @('--verify-package')|Out-Null
Write-Host 'SHA-256 and offline package verified.'
if($DownloadOnly){Write-Host ('Installer: '+$exe);return}
$detected=Invoke-Setup @('--detect')
if($detected.detection.status -eq 'ready'){
    Write-Host ('Already installed: '+$detected.detection.destination)
    return
}
$arguments=@('--install','--no-desktop-shortcut')
if(-not $Destination -and $detected.detection.status -eq 'registration'){$Destination=$detected.detection.destination}
if($Destination){
    if($Destination.Contains('"')){throw 'Invalid destination.'}
    $arguments+=@('--destination',('"'+$Destination+'"'))
}
Write-Host 'Installing TheosMake...'
Invoke-Setup $arguments|Out-Null
Write-Host 'Installed. Open a new CMD or PowerShell, cd to your project, and run make.'
