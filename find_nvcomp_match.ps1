param(
 [string]$Root = 'C:\Program Files\NVIDIA nvCOMP\v5.0'
)
$script = Join-Path (Get-Location) 'check_nvcomp_exports.ps1'
if(-not (Test-Path $script)) { Write-Error "check_nvcomp_exports.ps1 not found in current directory"; exit2 }
Write-Output "Scanning DLLs under: $Root"
$foundAny = $false
Get-ChildItem -Path $Root -Recurse -Filter 'nvcomp*.dll' -File -ErrorAction SilentlyContinue | ForEach-Object {
 $dll = $_.FullName
 Write-Output "\n--- Checking $dll"
 & $script -dllPath $dll
 $rc = $LASTEXITCODE
 Write-Output "Result exit code: $rc"
 if($rc -eq0) {
 Write-Output "===> Found matching nvCOMP DLL: $dll"
 $foundAny = $true
 # copy to build\Release
 $destDir = Join-Path (Get-Location) 'build\Release'
 if(-not (Test-Path $destDir)) { New-Item -ItemType Directory -Path $destDir | Out-Null }
 Copy-Item -Path $dll -Destination $destDir -Force
 Write-Output "Copied $dll -> $destDir"
 exit0
 }
}
if(-not $foundAny) { Write-Output "No matching DLL found under $Root"; exit1 }
else { exit0 }
