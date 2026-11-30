# SPDX-License-Identifier: LicenseRef-Hikari-AGPL-3.0-Exceptions
# Integration code is supplied under the Hikari terms in licenses/HIKARI.md.
[CmdletBinding()]
param(
 [Parameter(Mandatory=$true)][string]$BaseSourceDirectory,
 [Parameter(Mandatory=$true)][string]$OutputSourceDirectory,
 [string]$PassDirectory="$PSScriptRoot/ports"
)
$ErrorActionPreference='Stop'
$base=[IO.Path]::GetFullPath($BaseSourceDirectory)
$out=[IO.Path]::GetFullPath($OutputSourceDirectory)
$passes=[IO.Path]::GetFullPath($PassDirectory)
if(Test-Path -LiteralPath $out){throw 'OutputSourceDirectory must be a new directory; existing sources are never edited.'}
if($out.StartsWith($base.TrimEnd('\','/')+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){
 throw 'The new copy must be outside BaseSourceDirectory.'
}
foreach($name in @('llvm','clang','cmake','third-party')){
 if(-not(Test-Path -LiteralPath (Join-Path $base $name) -PathType Container)){throw "Missing base source tree: $name"}
}
foreach($name in @('ollvm/TheosOLLVM.cpp','ollvm/TheosOLLVM.h','hikari/TheosHikari.cpp','hikari/TheosHikari.h')){
 if(-not(Test-Path -LiteralPath (Join-Path $passes $name))){throw "Missing pass source: $name"}
}
New-Item -ItemType Directory -Path $out | Out-Null
foreach($name in @('llvm','clang','cmake','third-party')){
 Copy-Item -LiteralPath (Join-Path $base $name) -Destination $out -Recurse
}
$codegen=Join-Path $out 'clang/lib/CodeGen'
$theos=Join-Path $codegen 'TheosObfuscation'
New-Item -ItemType Directory -Force -Path $theos | Out-Null
foreach($kind in @('ollvm','hikari')){
 foreach($extension in @('cpp','h')){
  $stem=if($kind -eq 'ollvm'){'TheosOLLVM'}else{'TheosHikari'}
  Copy-Item -LiteralPath (Join-Path $passes "$kind/$stem.$extension") -Destination (Join-Path $theos "$stem.$extension") -Force
 }
}
$utf8=[Text.UTF8Encoding]::new($false)
$backend=Join-Path $codegen 'BackendUtil.cpp'
$text=[IO.File]::ReadAllText($backend)
$include='#include "TheosObfuscation/TheosOLLVM.h"'
if(-not $text.Contains($include)){
 $anchor='using namespace clang;'
 if(($text.Split(@($anchor),[StringSplitOptions]::None)).Count -ne 2){throw 'BackendUtil namespace anchor changed'}
 $text=$text.Replace($anchor,$include+"`n"+'#include "TheosObfuscation/TheosHikari.h"'+"`n"+$anchor)
}
$anchor='  PassBuilder PB(TM.get(), PTO, PGOOpt, &PIC);'
$registration="  registerTheosOLLVM(PB);`n  registerTheosHikari(PB);"
if(-not $text.Contains('  registerTheosOLLVM(PB);')){
 if(($text.Split(@($anchor),[StringSplitOptions]::None)).Count -ne 2){throw 'BackendUtil PassBuilder anchor changed'}
 $text=$text.Replace($anchor,$anchor+"`n"+$registration)
}
if(-not $text.Contains('  registerTheosHikari(PB);')){throw 'Incomplete registration in input source'}
[IO.File]::WriteAllText($backend,$text,$utf8)
$cmake=Join-Path $codegen 'CMakeLists.txt'
$text=[IO.File]::ReadAllText($cmake)
if(-not $text.Contains('  TheosObfuscation/TheosOLLVM.cpp')){
 $anchor='add_clang_library(clangCodeGen'
 if(($text.Split(@($anchor),[StringSplitOptions]::None)).Count -ne 2){throw 'clangCodeGen CMake anchor changed'}
 $text=$text.Replace($anchor,$anchor+"`n  TheosObfuscation/TheosOLLVM.cpp`n  TheosObfuscation/TheosHikari.cpp")
}
if(-not $text.Contains('  TheosObfuscation/TheosHikari.cpp')){throw 'Incomplete pass CMake sources in input source'}
[IO.File]::WriteAllText($cmake,$text,$utf8)
Write-Output 'Copied LLVM/Clang source and registered both native obfuscation passes.'
