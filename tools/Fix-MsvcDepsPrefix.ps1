[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$Compiler,[Parameter(Mandatory=$true)][string]$BuildDirectory)
$ErrorActionPreference='Stop'
# The pinned MinGW CMake misdecodes a Chinese-only MSVC /showIncludes prefix.
# The no-window probe uses the Windows ANSI codepage. Ninja builds in the
# task's UTF-8 console, so normalize the detected language string to UTF-8.
$probe=Join-Path $BuildDirectory 'theosmake-include-probe.c'
[IO.File]::WriteAllText($probe,"#include <stddef.h>`nint theosmake_probe;`n",[Text.UTF8Encoding]::new($false))
$process=[Diagnostics.Process]::new()
$process.StartInfo.FileName=$Compiler
$process.StartInfo.UseShellExecute=$false
$process.StartInfo.CreateNoWindow=$true
$process.StartInfo.RedirectStandardOutput=$true
foreach($argument in @('/nologo','/showIncludes','/c',$probe,('/Fo'+(Join-Path $BuildDirectory 'theosmake-include-probe.obj')))){$process.StartInfo.ArgumentList.Add($argument)}
[void]$process.Start()
$output=[IO.MemoryStream]::new()
$process.StandardOutput.BaseStream.CopyTo($output)
$process.WaitForExit()
if($process.ExitCode){throw 'MSVC include-prefix probe failed.'}
$raw=$output.ToArray()
$ascii=[Text.Encoding]::ASCII.GetString($raw)
$prefix=$null
$lineStart=0
while($lineStart -lt $raw.Length){
    $lineEnd=$ascii.IndexOf("`n",$lineStart)
    if($lineEnd -lt 0){$lineEnd=$raw.Length}
    for($i=$lineStart+1;$i+2 -lt $lineEnd;$i++){
        if(($raw[$i] -ge 65 -and $raw[$i] -le 90)-and $raw[$i+1] -eq 58 -and $raw[$i+2] -eq 92){
            $prefix=[byte[]]$raw[$lineStart..($i-1)];break
        }
    }
    if($null -ne $prefix){break}
    $lineStart=$lineEnd+1
}
if($null -eq $prefix){throw 'Cannot determine raw MSVC include prefix.'}
$probeEncoding=[Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.ANSICodePage)
$prefixText=$probeEncoding.GetString($prefix)
$prefix=[Text.Encoding]::UTF8.GetBytes($prefixText)
$rules=Join-Path $BuildDirectory 'CMakeFiles\rules.ninja'
$bytes=[IO.File]::ReadAllBytes($rules)
$text=[Text.Encoding]::ASCII.GetString($bytes)
$key='msvc_deps_prefix = '
$at=$text.IndexOf($key,[StringComparison]::Ordinal)
if($at -lt 0){throw 'Ninja MSVC dependency prefix was not generated.'}
$start=$at+$key.Length;$end=$text.IndexOf("`n",$start)
if($end -lt 0){throw 'Unterminated Ninja rule line.'}
$fixed=[IO.MemoryStream]::new()
$fixed.Write($bytes,0,$start);$fixed.Write($prefix,0,$prefix.Length);$fixed.Write($bytes,$end,$bytes.Length-$end)
[IO.File]::WriteAllBytes($rules,$fixed.ToArray())
Write-Host 'Ninja MSVC dependency prefix normalized for UTF-8 console builds.'
