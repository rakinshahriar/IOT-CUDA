param(
 [string[]]$LibDirs = @("C:\Program Files\NVIDIA nvCOMP\v5.0\lib\13"),
 [string[]]$BinDirs = @("C:\Program Files\NVIDIA nvCOMP\v5.0\bin\13"),
 [string[]]$IncludeDirs = @("C:\Program Files\NVIDIA nvCOMP\v5.0\include")
)

$symbols = @(
 'nvcompBatchedLZ4CompressGetTempSize',
 'nvcompBatchedLZ4CompressGetMaxOutputChunkSize',
 'nvcompBatchedLZ4CompressAsync',
 'nvcompBatchedLZ4DecompressGetTempSize',
 'nvcompBatchedLZ4DecompressAsync'
)

function SearchFileForString([string]$path, [string]$needle) {
 try {
 $bytes = [System.IO.File]::ReadAllBytes($path)
 $str = [System.Text.Encoding]::ASCII.GetString($bytes)
 return $str.Contains($needle)
 } catch {
 return $false
 }
}

Write-Output "Checking include dirs..."
foreach($d in $IncludeDirs) {
 Write-Output "Include dir: $d"
 if(Test-Path $d) { Get-ChildItem -Path $d -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object { Write-Output $_.FullName } }
 else { Write-Output " (missing)" }
}

Write-Output "\nChecking lib dirs..."
foreach($d in $LibDirs) {
 Write-Output "Lib dir: $d"
 if(-not (Test-Path $d)) { Write-Output " (missing)"; continue }
 $libs = Get-ChildItem -Path $d -Filter '*.lib' -File -ErrorAction SilentlyContinue
 if(-not $libs) { Write-Output " (no .lib files)"; continue }
 foreach($l in $libs) {
 Write-Output " Library: $($l.Name)"
 foreach($s in $symbols) {
 $found = SearchFileForString $l.FullName $s
 if($found) { $status = 'FOUND' } else { $status = 'MISSING' }
 Write-Output (" $s -> " + $status)
 }
 }
}

Write-Output "\nChecking bin dirs (DLL exports)..."
foreach($d in $BinDirs) {
 Write-Output "Bin dir: $d"
 if(-not (Test-Path $d)) { Write-Output " (missing)"; continue }
 $dlls = Get-ChildItem -Path $d -Filter '*.dll' -File -ErrorAction SilentlyContinue
 if(-not $dlls) { Write-Output " (no .dll files)"; continue }
 foreach($dll in $dlls) {
 Write-Output " DLL: $($dll.Name)"
 # use existing check script if present
 $checkScript = Join-Path (Get-Location) 'check_nvcomp_exports.ps1'
 if(Test-Path $checkScript) {
 Write-Output " Running export check script..."
 & $checkScript -dllPath $dll.FullName
 $rc = $LASTEXITCODE
 Write-Output " Script exit code: $rc"
 } else {
 # fallback: search for symbols in binary data
 foreach($s in $symbols) {
 $found = SearchFileForString $dll.FullName $s
 if($found) { $status = 'PRESENT' } else { $status = 'ABSENT' }
 Write-Output (" $s -> " + $status)
 }
 }
 }
}

Write-Output "\nSummary: If libraries contain symbols but DLLs do not export them, the import library and runtime DLL mismatch."