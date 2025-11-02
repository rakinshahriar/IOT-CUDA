# test.ps1 - automates configure, build and roundtrip test (run in x64 Native Tools Developer Command Prompt)
param(
 [string]$ZstdRoot = "C:/Program Files/zstd-v1.5.7-win64",
 [string]$NvcompRoot = "C:/Program Files/NVIDIA nvCOMP",
 [switch]$NoNvcomp
)

# Clean
if(Test-Path .\build) { Remove-Item -Recurse -Force .\build }

$useNvcomp = if($NoNvcomp) { 'OFF' } else { 'ON' }

# Configure (use correct Visual Studio generator name)
$generator = "Visual Studio 17 2022"
cmake -S . -B build -G "$generator" -A x64 -DUSE_NVCOMP=$useNvcomp -DNVCOMP_ROOT="$NvcompRoot" -DUSE_ZSTD=ON -DZSTD_ROOT="$ZstdRoot"
if($LASTEXITCODE -ne0) { Write-Error "CMake configure failed"; exit 1 }

# Build
cmake --build build --config Release --target ign_tool
if($LASTEXITCODE -ne0) { Write-Error "Build failed"; exit 1 }

# Locate executable
$exe = $null
# common locations
$pathsToCheck = @(
 "build/Release/ign_tool.exe",
 "build/Debug/ign_tool.exe",
 "build/ign_tool.exe"
)
foreach($p in $pathsToCheck) {
 if(Test-Path $p) { $exe = (Resolve-Path $p).ProviderPath; break }
}
if(-not $exe) {
 # try recursive search under build
 $found = Get-ChildItem -Path build -Recurse -Filter ign_tool.exe -ErrorAction SilentlyContinue | Select-Object -First1
 if($found) { $exe = $found.FullName }
}

if(-not $exe) { Write-Error "Executable not found"; exit 1 }
Write-Output "Found exe: $exe"

# Ensure DLL is present (if available)
$zstdDll = Join-Path $ZstdRoot "dll\libzstd.dll"
if(Test-Path $zstdDll) {
 $destDir = Split-Path $exe -Parent
 Copy-Item -Path $zstdDll -Destination $destDir -Force
 Write-Output "Copied zstd DLL to $destDir"
}

# Run executable and capture output
function Run-Exe {
 param([string[]]$args)
 $output = & $exe @args 2>&1
 if($output) { Write-Output $output }
 return $LASTEXITCODE
}

# Run tests
$ec = Run-Exe -args @('compress','README.md','test.ign')
if($ec -ne0) { Write-Error "Compress failed (exit $ec)"; exit 1 }

$ec = Run-Exe -args @('decompress','test.ign','test_out.md')
if($ec -ne0) { Write-Error "Decompress failed (exit $ec)"; exit 1 }

# Compare files using Get-Content -Raw
if(-not (Test-Path 'test_out.md')) { Write-Error "Output file missing"; exit 1 }
$orig = Get-Content -Raw 'README.md'
$out = Get-Content -Raw 'test_out.md'
if($orig -ne $out) { Write-Error "Output mismatch"; exit 1 }

Write-Output "Roundtrip successful"
exit 0