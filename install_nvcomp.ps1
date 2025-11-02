param(
 [string]$NvcompRoot = 'C:\Program Files\NVIDIA nvCOMP\v5.0',
 [string]$BuildDir = 'build\Release'
)
if(-not (Test-Path $NvcompRoot)) { Write-Error "nvCOMP root not found: $NvcompRoot"; exit1 }

# prefer lib\13 and bin\13
$libDir13 = Join-Path $NvcompRoot 'lib\13'
$binDir13 = Join-Path $NvcompRoot 'bin\13'

if(Test-Path $libDir13) { $libDir = $libDir13 } else {
 $libDir = (Get-ChildItem -Path $NvcompRoot -Directory -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'lib' } | Select-Object -First1).FullName
}
if(Test-Path $binDir13) { $binDir = $binDir13 } else {
 $binDir = (Get-ChildItem -Path $NvcompRoot -Directory -Recurse -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'bin' } | Select-Object -First1).FullName
}

Write-Output "Using lib dir: $libDir"
Write-Output "Using bin dir: $binDir"

# Ensure build dir exists
if(-not (Test-Path $BuildDir)) { New-Item -ItemType Directory -Path $BuildDir | Out-Null }

# Files to copy: DLLs from bin (nvcomp*.dll and nvcomp_cpu*.dll)
if(Test-Path $binDir) {
 $dlls = Get-ChildItem -Path $binDir -Filter 'nvcomp*.dll' -File -ErrorAction SilentlyContinue
 foreach($d in $dlls) {
 $dest = Join-Path $BuildDir $d.Name
 Copy-Item -Path $d.FullName -Destination $dest -Force
 Write-Output "Copied $($d.Name) -> $dest"
 }
} else { Write-Warning "bin dir not found, skipping DLL copy" }

# Import libs: copy .lib files from lib dir
if(Test-Path $libDir) {
 $libs = Get-ChildItem -Path $libDir -Filter 'nvcomp*.lib' -File -ErrorAction SilentlyContinue
 foreach($l in $libs) {
 $dest = Join-Path $BuildDir $l.Name
 Copy-Item -Path $l.FullName -Destination $dest -Force
 Write-Output "Copied $($l.Name) -> $dest"
 }
} else { Write-Warning "lib dir not found, skipping lib copy" }

Write-Output "Done. Verify files exist in $BuildDir" 
Get-ChildItem -Path $BuildDir -Filter 'nvcomp*' -ErrorAction SilentlyContinue | Select-Object Name,Length | Format-Table -AutoSize
