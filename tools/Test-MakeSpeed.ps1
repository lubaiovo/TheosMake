[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$RuntimeDirectory)
# Compare the process-free makefile functions with the behaviour they replace.
$ErrorActionPreference='Stop'
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path
$make=Join-Path $root 'shims/make.exe';$helper=Join-Path $root 'bin/theosmake.exe'
$work=Join-Path ([IO.Path]::GetTempPath()) ('theosmake-speed-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work | Out-Null
$saved=$env:THEOSMAKE_SETTINGS;$env:THEOSMAKE_SETTINGS=Join-Path $work 'settings.json'
$cases=0
function Invoke-Probe([string]$Body,[string[]]$Arguments=@()) {
    [IO.File]::WriteAllText((Join-Path $work 'Makefile'),$Body.Replace("`r`n","`n"),[Text.UTF8Encoding]::new($false))
    $previous=$ErrorActionPreference;$ErrorActionPreference='Continue'
    try{$output=@(& $make -s -C $work @Arguments probe 2>&1 | ForEach-Object {[string]$_})}finally{$ErrorActionPreference=$previous}
    return $output
}
function Assert-Equal([string]$Label,[string]$Actual,[string]$Expected) {
    if($Actual -cne $Expected){throw "${Label}: got <$Actual>, expected <$Expected>"}
    $script:cases++
}
try {
    $probe="include `$(THEOS)/makefiles/common.mk`n"
    foreach($target in @('iphone:clang:latest:14.0','iphone:clang::14.0','iphone::14.0','iphone','iphone:16.5:14.0','iphone:latest:14.0:','iphone:clang:16.5:14.0')){
        $expected=((& $helper target-args $target) -replace 'export __THEOS_TARGET_ARG_','' -replace ' := ','=').TrimEnd(';')
        $body=$probe+"probe:`n`t@:`n`$(info R=`$(foreach i,0 1 2 3 4 5 6 7,`$(if `$(__THEOS_TARGET_ARG_`$(i)),`$(i)=`$(__THEOS_TARGET_ARG_`$(i)))))`n"
        $actual=(Invoke-Probe $body @("TARGET=$target") | Where-Object {$_ -like 'R=*'} | Select-Object -First 1).Substring(2) -replace '\s+',';'
        Assert-Equal "TARGET $target" $actual.Trim(';') $expected
    }
    $invalid=(Invoke-Probe ($probe+"probe:`n`t@:`n") @('TARGET=iphone:cl@ng:latest')) -join "`n"
    if($invalid -notmatch 'invalid TARGET field "cl@ng"'){throw "Invalid TARGET was not reported: $invalid"};$cases++
    foreach($schema in @(@('beta','DEFAULT BETA DEBUG','beta_debug'),@('Beta1 x','DEFAULT BETA1 X DEBUG','beta_x_debug'),@('-debug two','DEFAULT TWO','two'))){
        $output=Invoke-Probe ($probe+"`$(info S=`$(THEOS_SCHEMA)|`$(_THEOS_CLEANED_SCHEMA_SET))`nprobe:`n`t@:`n") @("SCHEMA=$($schema[0])")
        Assert-Equal "SCHEMA $($schema[0])" ($output | Where-Object {$_ -like 'S=*'} | Select-Object -First 1) ('S='+$schema[1]+'|'+$schema[2])
    }
    [IO.File]::WriteAllText((Join-Path $work 'data.txt'),'not a program')
    $tools=@(@('zip','1'),@('ldid','1'),@('perl','1'),@('echo','1'),@('no-such-tool.x','')),@('$(THEOSMAKE_HOME)/bin/dpkg-deb.exe','1'),@('$(SDKBINPATH)/dsymutil','1'),@('$(SDKBINPATH)/swiftc',''),@('$(CURDIR)/data.txt','')
    # Flatten the first group so every entry is a name/expected pair.
    $pairs=@();foreach($entry in $tools){if($entry[0] -is [array]){$pairs+=$entry}else{$pairs+=,$entry}}
    foreach($pair in $pairs){
        # Evaluated twice: the second lookup of a name must use the saved answer.
        $output=Invoke-Probe ($probe+"`$(info E=`$(call __executable,$($pair[0]))`$(call __executable,$($pair[0])))`nprobe:`n`t@:`n")
        Assert-Equal "executable $($pair[0])" ($output | Where-Object {$_ -like 'E=*'} | Select-Object -First 1) ('E='+$pair[1]+$pair[1])
    }
    $jobs=& $helper jobs
    $output=Invoke-Probe ($probe+"include `$(THEOS_MAKE_PATH)/master/rules.mk`n`$(info J=`$(THEOSMAKE_JOBS) V=`$(_THEOS_TARGET_CC_VERSION))`nprobe:`n`t@:`n")
    $version=& $helper exec clang -dumpversion
    Assert-Equal 'jobs and compiler version' ($output | Where-Object {$_ -like 'J=*'} | Select-Object -First 1) "J=$jobs V=$version"
    Write-Host "Make speed rules: $cases cases passed."
} finally {
    $env:THEOSMAKE_SETTINGS=$saved
    Remove-Item -LiteralPath $work -Recurse -Force
}
