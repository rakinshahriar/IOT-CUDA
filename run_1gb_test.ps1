# run_1gb_test.ps1 - Generate1GB test files, compress/decompress using ign_tool, verify integrity
param(
 [string]$Exe = "build/Release/ign_tool.exe",
 [int64]$SizeBytes =1GB
)
if(-not (Test-Path $Exe)) { Write-Error "Executable not found at $Exe"; exit 1 }

function Run-Exe([string]$exePath, [string[]]$argumentList) {
 $outFile = [System.IO.Path]::GetTempFileName()
 $errFile = [System.IO.Path]::GetTempFileName()
 # ensure no null elements and convert to strings
 $argListClean = @()
 foreach($a in $argumentList) { if($a -eq $null) { $argListClean += "" } else { $argListClean += [string]$a } }
 $startInfo = Start-Process -FilePath $exePath -ArgumentList $argListClean -NoNewWindow -RedirectStandardOutput $outFile -RedirectStandardError $errFile -PassThru -Wait
 $stdout = Get-Content -Raw -Path $outFile -ErrorAction SilentlyContinue
 $stderr = Get-Content -Raw -Path $errFile -ErrorAction SilentlyContinue
 Remove-Item $outFile, $errFile -ErrorAction SilentlyContinue
 return @{ ExitCode = $startInfo.ExitCode; StdOut = $stdout; StdErr = $stderr }
}

function Write-RandomFile([string]$path, [int64]$size) {
 Write-Output "Writing random file $path ($size bytes)"
 $fs = [System.IO.File]::OpenWrite($path)
 $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
 $bufferSize =4MB
 $buffer = New-Object byte[] $bufferSize
 $remaining = $size
 while($remaining -gt0) {
 $toWrite = if($remaining -ge $bufferSize) { $bufferSize } else { [int]$remaining }
 $rng.GetBytes($buffer,0, $toWrite)
 $fs.Write($buffer,0, $toWrite)
 $remaining -= $toWrite
 Write-Output (" wrote {0} / {1} bytes" -f ($size - $remaining), $size)
 }
 $fs.Close()
 $rng.Dispose()
}

function Write-RepeatFile([string]$path, [int64]$size) {
 Write-Output "Writing repeat file $path ($size bytes)"
 $fs = [System.IO.File]::OpenWrite($path)
 $chunk = [System.Text.Encoding]::ASCII.GetBytes(('A' *1024))
 $remaining = $size
 while($remaining -gt0) {
 $toWrite = if($remaining -ge1024) {1024 } else { [int]$remaining }
 $fs.Write($chunk,0, $toWrite)
 $remaining -= $toWrite
 if((($size - $remaining) % (64MB)) -eq0) { Write-Output (" wrote {0} / {1} bytes" -f ($size - $remaining), $size) }
 }
 $fs.Close()
}

function Read-Header-CompressedSize([string]$ignPath) {
 $fs = [System.IO.File]::OpenRead($ignPath)
 $br = New-Object System.IO.BinaryReader($fs)
 # header layout: magic[4], version(1), method(1), reserved(6) =12 bytes, then uncompressed_size(8) then compressed_size(8)
 $fs.Seek(16, [System.IO.SeekOrigin]::Begin) | Out-Null
 $uncomp = $br.ReadInt64()
 $comp = $br.ReadInt64()
 $br.Close(); $fs.Close()
 return $comp
}

$tests = @(
 @{File="test_1GB_random.bin"; Type='random'},
 @{File="test_1GB_repeat.bin"; Type='repeat'}
)
$results = @()

foreach($t in $tests) {
 $f = $t.File
 if($t.Type -eq 'random') { Write-RandomFile -path $f -size $SizeBytes }
 else { Write-RepeatFile -path $f -size $SizeBytes }

 $ign = "$f.ign"
 $dec = "$f.dec"
 Write-Output "`nCompressing $f -> $ign"
 $res = Run-Exe -exePath $Exe -argumentList @('compress', $f, $ign)
 if($res.StdErr) { Write-Output $res.StdErr }
 if($res.StdOut) { Write-Output $res.StdOut }
 if($res.ExitCode -ne0 -and -not (Test-Path $ign)) { Write-Error "Compression failed for $f (exit $($res.ExitCode))"; continue }
 $cSize = Read-Header-CompressedSize -ignPath $ign

 Write-Output "Decompressing $ign -> $dec"
 $res = Run-Exe -exePath $Exe -argumentList @('decompress', $ign, $dec)
 if($res.StdErr) { Write-Output $res.StdErr }
 if($res.StdOut) { Write-Output $res.StdOut }
 if($res.ExitCode -ne0 -and -not (Test-Path $dec)) { Write-Error "Decompression failed for $ign (exit $($res.ExitCode))"; continue }

 $origHash = (Get-FileHash -Algorithm SHA256 $f).Hash
 $decHash = (Get-FileHash -Algorithm SHA256 $dec).Hash
 $origSize = (Get-Item $f).Length
 $decSize = (Get-Item $dec).Length
 $ratio = if($cSize -gt0) { [math]::Round($origSize / [double]$cSize,2) } else { 'inf' }
 $ok = ($origHash -eq $decHash)
 Write-Output ("Result for {0}: orig={1} comp={2} ratio={3} equal={4}" -f $f, $origSize, $cSize, $ratio, $ok)
 $results += [pscustomobject]@{File=$f; OrigSize=$origSize; CompSize=$cSize; Ratio=$ratio; Equal=$ok}

 # cleanup large files to save space
 Remove-Item $f -Force -ErrorAction SilentlyContinue
 Remove-Item $ign -Force -ErrorAction SilentlyContinue
 Remove-Item $dec -Force -ErrorAction SilentlyContinue
}

Write-Output "`nSummary"
$results | Format-Table -AutoSize

if($results | Where-Object { -not $_.Equal }) { Write-Error "One or more decompressed files differ from original"; exit 2 }
Write-Output "All tests passed"
exit 0
