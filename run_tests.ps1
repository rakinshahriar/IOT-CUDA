# run_tests.ps1 - Create test files, compress/decompress with ign_tool.exe, verify, and report
param(
 [string]$Exe = "build/Release/ign_tool.exe"
)
if(-not (Test-Path $Exe)) { Write-Error "Executable not found at $Exe"; exit 2 }
$work = Get-Location
$tests = @(
 @{Name='1KB'; Size=1KB},
 @{Name='100KB'; Size=100KB},
 @{Name='1MB'; Size=1MB},
 @{Name='10MB'; Size=10MB}
)
$results = @()
foreach($t in $tests) {
 $size = $t.Size
 $name = $t.Name
 Write-Output "\n== Test $name ($size bytes) =="

 # random file
 $rand = "test_${name}_random.bin"
 $r = New-Object byte[] $size
 [System.Random]::new().NextBytes($r)
 [IO.File]::WriteAllBytes($rand, $r)

 # repetitive file (easy to compress)
 $rep = "test_${name}_repeat.bin"
 $chunk = [System.Text.Encoding]::ASCII.GetBytes(('A' *1024))
 $out = New-Object System.IO.FileStream($rep,[System.IO.FileMode]::Create)
 $remaining = $size
 while($remaining -gt0) {
 $toWriteLength = if($remaining -ge1024) {1024 } else { $remaining }
 $out.Write($chunk,0,$toWriteLength)
 $remaining -= $toWriteLength
 }
 $out.Close()

 foreach($f in @($rand,$rep)) {
 $ign = "$f.ign"
 $dec = "$f.dec"
 Write-Output "\nFile: $f"
 $origHash = (Get-FileHash -Algorithm SHA256 $f).Hash
 $origSize = (Get-Item $f).Length

 # compress
 $procOut = & "$Exe" compress "$f" "$ign"2>&1
 Write-Output $procOut
 if(-not (Test-Path $ign)) { Write-Error "Compression failed for $f"; continue }

 # Read header to get compressed size
 $fs = [System.IO.File]::OpenRead($ign)
 $br = New-Object System.IO.BinaryReader($fs)
 # header layout: magic[4], version(1), method(1), reserved(6) =12 bytes, then uncompressed_size(8) then compressed_size(8)
 $fs.Seek(16, [System.IO.SeekOrigin]::Begin) | Out-Null
 $uncomp = $br.ReadInt64()
 $comp = $br.ReadInt64()
 $br.Close(); $fs.Close()
 $cSize = $comp

 # decompress
 $procOut = & "$Exe" decompress "$ign" "$dec"2>&1
 Write-Output $procOut
 if(-not (Test-Path $dec)) { Write-Error "Decompression failed for $ign"; continue }
 $decHash = (Get-FileHash -Algorithm SHA256 $dec).Hash
 $decSize = (Get-Item $dec).Length

 $ratio = if($cSize -gt0) { [math]::Round($origSize / [double]$cSize,2) } else { 'inf' }
 $ok = ($origHash -eq $decHash)
 Write-Output "orig=$origSize comp=$cSize ratio=$ratio equal=$ok"
 $results += [pscustomobject]@{File=$f; OrigSize=$origSize; CompSize=$cSize; Ratio=$ratio; Equal=$ok}

 # cleanup intermediate files
 Remove-Item $ign -ErrorAction SilentlyContinue
 Remove-Item $dec -ErrorAction SilentlyContinue
 }

 # remove test inputs
 Remove-Item $rand,$rep -ErrorAction SilentlyContinue
}
Write-Output "\nSummary"
$results | Format-Table -AutoSize
# exit code non-zero if any mismatch
if($results | Where-Object { -not $_.Equal }) { Write-Error "One or more decompressed files differ from original"; exit 3 }
Write-Output "All tests passed"
exit 0
