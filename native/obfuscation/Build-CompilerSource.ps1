# SPDX-License-Identifier: LicenseRef-Hikari-AGPL-3.0-Exceptions
[CmdletBinding()]
param(
 [string]$BaseSourceDirectory="$PSScriptRoot/../../.work/llvm-cpu-arm64e/src",
 [string]$OutputArchive="$PSScriptRoot/../../.work/obfuscation/release/TheosMake-Obfuscation-0.2.0-source.zip",
 [string]$PythonExecutable='python'
)
$ErrorActionPreference='Stop'
& $PythonExecutable "$PSScriptRoot/Package-CompilerSource.py" --base $BaseSourceDirectory --development $PSScriptRoot --output $OutputArchive --powershell (Join-Path $PSHOME 'pwsh.exe')
if($LASTEXITCODE){throw "Compiler source packaging failed ($LASTEXITCODE)"}
