param(
 [string]$dllPath = "build\Release\nvcomp64_5.dll"
)
if(-not (Test-Path $dllPath)) { Write-Error "DLL not found: $dllPath"; exit 1 }

$source = @"
using System;
using System.Runtime.InteropServices;
public static class Loader {
 [DllImport("kernel32", SetLastError=true, CharSet=CharSet.Ansi)]
 public static extern IntPtr LoadLibraryA(string lpFileName);
 [DllImport("kernel32", SetLastError=true, CharSet=CharSet.Ansi)]
 public static extern IntPtr GetProcAddress(IntPtr hModule, string procName);
 [DllImport("kernel32", SetLastError=true)]
 public static extern bool FreeLibrary(IntPtr hModule);
}
"@
Add-Type -TypeDefinition $source -Language CSharp
$h = [Loader]::LoadLibraryA($dllPath)
if($h -eq [IntPtr]::Zero) { $err = [Runtime.InteropServices.Marshal]::GetLastWin32Error(); Write-Error "LoadLibrary failed (code $err)"; exit 2 }
Write-Output "Loaded DLL handle: $h"
$names = @(
 'nvcompBatchedLZ4CompressGetTempSize',
 'nvcompBatchedLZ4CompressGetMaxOutputChunkSize',
 'nvcompBatchedLZ4CompressAsync',
 'nvcompBatchedLZ4DecompressGetTempSize',
 'nvcompBatchedLZ4DecompressAsync'
)
$found = @()
foreach($n in $names) {
 $p = [Loader]::GetProcAddress($h, $n)
 if($p -ne [IntPtr]::Zero) { Write-Output "$n -> FOUND"; $found += $n } else { Write-Output "$n -> MISSING" }
}
[Loader]::FreeLibrary($h) | Out-Null
Write-Output "Found $($found.Count) / $($names.Count) exports"
if($found.Count -ne $names.Count) { exit 1 } else { exit 0 }
