[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$RuntimeDirectory,
 [string]$NativeToolsDirectory=(Join-Path (Split-Path $PSScriptRoot -Parent) '.work/w64devkit/w64devkit/bin'),
 [string]$NativeArchive
)
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$project=Split-Path $PSScriptRoot -Parent
$root=(Resolve-Path -LiteralPath $RuntimeDirectory).Path.TrimEnd('\')
if((Get-Item -LiteralPath $root -Force).Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'A reparse-point runtime root is refused.'}
$nativeBin=(Resolve-Path -LiteralPath $NativeToolsDirectory).Path.TrimEnd('\')
$nativeRoot=Split-Path $nativeBin -Parent
$provenancePath=Join-Path $project 'third_party/native-zip/provenance.json'
$provenance=[IO.File]::ReadAllText($provenancePath)|ConvertFrom-Json
$identityPath=Join-Path $root '.theosmake-runtime.json'
if(-not(Test-Path -LiteralPath $identityPath -PathType Leaf)){throw 'Native ZIP installation requires an identified 0.1.4-dev candidate.'}
$identity=[IO.File]::ReadAllText($identityPath)|ConvertFrom-Json
if($identity.version -cne '0.1.4-dev' -or $identity.backend -cne 'win32' -or (Test-Path -LiteralPath (Join-Path $root '.theosmake-install.json'))){throw 'Only a non-installed 0.1.4-dev Win32 candidate may be changed; installed and older runtimes are refused.'}
if($root -eq [IO.Path]::GetPathRoot($root).TrimEnd('\') -or $root -ceq $nativeRoot){throw 'Choose a separate non-root candidate runtime.'}
foreach($property in $provenance.files.PSObject.Properties){
 $path=Join-Path $nativeRoot $property.Name
 if(-not(Test-Path -LiteralPath $path -PathType Leaf) -or (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ine $property.Value){throw ('Native ZIP input hash mismatch: '+$path)}
}
if($NativeArchive){
 $archive=(Resolve-Path -LiteralPath $NativeArchive).Path
 if((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ine $provenance.archiveSHA256){throw 'The w64devkit distribution archive does not match the locked SHA-256.'}
}
$zip=Join-Path $nativeBin 'zip.exe'
$utf8=[Text.UTF8Encoding]::new($false,$true)
function Get-NativeZipOutput([string]$Argument){
 $info=[Diagnostics.ProcessStartInfo]::new()
 $info.FileName=$zip;$info.UseShellExecute=$false;$info.CreateNoWindow=$true
 $info.RedirectStandardOutput=$true;$info.RedirectStandardError=$true
 $info.Arguments=$Argument # Only the fixed metadata switches -h and -L are passed.
 $info.EnvironmentVariables.Remove('ZIPOPT');$info.EnvironmentVariables.Remove('ZIP')
 $process=[Diagnostics.Process]::new();$process.StartInfo=$info
 try{
  if(-not $process.Start()){throw 'Could not start the pinned ZIP binary.'}
  $stdout=$process.StandardOutput.ReadToEndAsync();$stderr=$process.StandardError.ReadToEndAsync()
  if(-not $process.WaitForExit(10000)){$process.Kill();$process.WaitForExit();throw 'Native ZIP metadata probe timed out.'}
  $out=$stdout.GetAwaiter().GetResult();$err=$stderr.GetAwaiter().GetResult()
  if($process.ExitCode -ne 0 -or $err){throw ('Native ZIP metadata probe failed: '+$err)}
  return $out
 }finally{$process.Dispose()}
}
$help=Get-NativeZipOutput '-h'
$license=Get-NativeZipOutput '-L'
if(-not $help.StartsWith('tugz zip 1.3.0,') -or -not $license.Contains('free and unencumbered software released into the public domain.')){throw 'Unexpected native ZIP version or license output.'}
$rulePath=Join-Path $root 'theos/makefiles/package/ipa.mk'
$ruleBytes=[IO.File]::ReadAllBytes($rulePath)
$rule=$utf8.GetString($ruleBytes)
$encodingPrefix=''
# A culture-sensitive StartsWith treats FEFF as ignorable on Windows/.NET.
# Inspect the actual first code point so a BOM-less "ifeq" keeps its first i.
if($rule.Length -gt 0 -and [int]$rule[0] -eq 0xfeff){$encodingPrefix=[string][char]0xfeff;$rule=$rule.Substring(1)}
$lineEnding="`n"
if($rule.Contains("`r")){
 $withoutCRLF=$rule.Replace("`r`n",'')
 if($withoutCRLF.Contains("`r") -or $withoutCRLF.Contains("`n")){throw 'Unexpected mixed line endings in the IPA rule; exact patch refused.'}
 $lineEnding="`r`n";$rule=$rule.Replace("`r`n","`n")
}
if(-not $rule.StartsWith('ifeq ($(_THEOS_PACKAGE_FORMAT_LOADED),)'+"`n",[StringComparison]::Ordinal)){throw 'Unexpected IPA rule header; refusing a damaged or unrelated makefile.'}
$before=@'
	$(ECHO_NOTHING)cp -a $(THEOS_STAGING_DIR)/Applications $(THEOS_STAGING_DIR)/Payload; pushd $(THEOS_STAGING_DIR) > /dev/null 2>&1; zip -yqru$(_THEOS_IPA_COMPRESSION_LEVEL) "$(_THEOS_IPA_PACKAGE_FILENAME)" Payload; popd > /dev/null 2>&1$(ECHO_END)
'@
$after=@'
	$(ECHO_NOTHING)set -e; _theosmake_ipa_tmp="$(_THEOS_IPA_PACKAGE_FILENAME).theosmake-tmp.ipa"; trap 'rm -f "$$_theosmake_ipa_tmp"' EXIT; rm -rf "$(THEOS_STAGING_DIR)/Payload"; cp -a "$(THEOS_STAGING_DIR)/Applications" "$(THEOS_STAGING_DIR)/Payload"; cd "$(THEOS_STAGING_DIR)"; rm -f "$$_theosmake_ipa_tmp"; ZIPOPT= ZIP= zip -qrS$(_THEOS_IPA_COMPRESSION_LEVEL) "$$_theosmake_ipa_tmp" Payload; mv -f "$$_theosmake_ipa_tmp" "$(_THEOS_IPA_PACKAGE_FILENAME)"$(ECHO_END)
'@
$before=$before.Replace("`r`n","`n");$after=$after.Replace("`r`n","`n")
$oldCount=[regex]::Matches($rule,'(?m)^'+[regex]::Escape($before)+'$').Count
$newCount=[regex]::Matches($rule,'(?m)^'+[regex]::Escape($after)+'$').Count
if($oldCount -eq 1 -and $newCount -eq 0){$patched=$rule.Replace($before,$after)}
elseif($oldCount -eq 0 -and $newCount -eq 1){$patched=$rule}
else{throw 'Unexpected IPA recipe; native ZIP installation refuses a blind or partial patch.'}
$required='THEOS_PACKAGE_BASE_VERSION := $(shell grep -i "^Version:" "$(_THEOS_IPA_PACKAGE_CONTROL_PATH)" | cut -d'' '' -f2-)'
if(-not $rule.Contains($required) -or -not $rule.Contains('_THEOS_IPA_COMPRESSION_LEVEL := 9') -or -not $rule.Contains('_THEOS_IPA_COMPRESSION_LEVEL := 1')){throw 'Pinned IPA filename/version/compression rules were not found.'}
$destination=Join-Path $root 'bin/zip.exe'
if(Test-Path -LiteralPath $destination){
 if((Get-FileHash -LiteralPath $destination).Hash -ine $provenance.files.'bin/zip.exe'){throw 'Refusing to overwrite an unrelated ZIP binary.'}
}
# Validate everything above before the first mutation. The complete installation
# is idempotent, and the exact recipe file is replaced atomically below.
$licenseRoot=Join-Path $root 'licenses/native-zip'
New-Item -ItemType Directory -Path $licenseRoot -Force|Out-Null
foreach($pair in @(@((Join-Path $nativeRoot 'Dockerfile'),'w64devkit-Dockerfile'),@((Join-Path $nativeRoot 'VERSION.txt'),'w64devkit-VERSION.txt'),@((Join-Path $nativeRoot 'share/man/man1/zip.1'),'zip.1'),@($provenancePath,'provenance.json'),@((Join-Path $project 'third_party/native-zip/README.md'),'README.md'),@($PSCommandPath,'Install-NativeZip.ps1'))){Copy-Item -LiteralPath $pair[0] -Destination (Join-Path $licenseRoot $pair[1]) -Force}
[IO.File]::WriteAllText((Join-Path $licenseRoot 'zip-L.txt'),$license,$utf8)
[IO.File]::WriteAllText((Join-Path $licenseRoot 'zip-help.txt'),$help,$utf8)
Copy-Item -LiteralPath $zip -Destination $destination -Force
if((Get-FileHash -LiteralPath $destination).Hash -ine $provenance.files.'bin/zip.exe'){throw 'Copied native ZIP binary failed SHA-256 verification.'}
if($patched -cne $rule){
 $temporary=$rulePath+'.native-zip-'+[Guid]::NewGuid().ToString('N')+'.tmp'
 try{
  [IO.File]::WriteAllText($temporary,$encodingPrefix+$patched.Replace("`n",$lineEnding),$utf8)
  if([Convert]::ToBase64String([IO.File]::ReadAllBytes($rulePath)) -cne [Convert]::ToBase64String($ruleBytes)){throw 'IPA recipe changed concurrently; replacement refused.'}
  [IO.File]::Replace($temporary,$rulePath,[System.Management.Automation.Language.NullString]::Value)
 }finally{if(Test-Path -LiteralPath $temporary){Remove-Item -LiteralPath $temporary -Force}}
}
Write-Host 'Installed pinned native ZIP and exact fail-fast IPA recipe. Regenerate the candidate runtime manifest after all component changes.'
