param([string]$OutputFile = "$PSScriptRoot\restored.asc")
$ErrorActionPreference = 'Stop'
$ykmanPath      = 'C:\Program Files\Yubico\YubiKey Manager CLI\ykman.exe'
$expectedSha256 = 'THE-SAVED-SHA256-OF-THE-COMPRESSED-KEY-STORED-IN-YUBIKEY'

if ($expectedSha256 -notmatch '^[0-9a-fA-F]{64}$') {
  throw 'Set $expectedSha256 in this script first'
}

$tempDir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory $tempDir | Out-Null

function Export-PivObject([string]$ObjectId) {
  $objectFile = Join-Path $tempDir $ObjectId
  # Out-Null keeps ykman's status message out of the function's return value
  & $ykmanPath piv objects export $ObjectId $objectFile | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "Failed to read PIV object $ObjectId" }
  $objectFile
}

try {
  # Metadata is ASCII text; first line is the chunk count
  Write-Host "Copying meta-data from the yubikey"
  $metadataText = [IO.File]::ReadAllText((Export-PivObject '5f00ff'))
  $metadata = @($metadataText.Trim() -split '\s+')
  $chunkCount = [int]$metadata[0]
  if ($chunkCount -lt 1 -or $chunkCount -gt 16) { throw "Invalid chunk count: $chunkCount" }

  # Chunks are binary gzip data, so read them as bytes
  $compressedStream = New-Object IO.MemoryStream
  for ($chunkIndex = 0; $chunkIndex -lt $chunkCount; $chunkIndex++) {
    Write-Host "Copying key chunk $chunkIndex from the yubikey"
    $chunkFile = Export-PivObject ('5f00{0:x2}' -f $chunkIndex)
    $chunkBytes = [IO.File]::ReadAllBytes($chunkFile)
    $compressedStream.Write($chunkBytes, 0, $chunkBytes.Length)
  }
  $compressedKey = $compressedStream.ToArray()

  # Check the compressed key before decompressing
  $hasher = [Security.Cryptography.SHA256]::Create()
  $actualSha256 = [BitConverter]::ToString($hasher.ComputeHash($compressedKey)) -replace '-', ''
  if ($actualSha256 -ne $expectedSha256) { throw 'SHA-256 mismatch; key not written' }
  Write-Host 'SHA-256 verified.'

  $gzipInput = New-Object IO.MemoryStream(,$compressedKey)
  $gzipStream = New-Object IO.Compression.GZipStream($gzipInput, [IO.Compression.CompressionMode]::Decompress)
  $keyStream = New-Object IO.MemoryStream
  $gzipStream.CopyTo($keyStream)
  $gzipStream.Dispose()

  # ASCII-armor for import
  $base64Key = [Convert]::ToBase64String($keyStream.ToArray()) -replace '(.{64})', "`$1`n"
  $armoredKey = "-----BEGIN PGP PRIVATE KEY BLOCK-----`n`n$($base64Key.TrimEnd())`n-----END PGP PRIVATE KEY BLOCK-----`n"
  $outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputFile)
  [IO.File]::WriteAllText($outputPath, $armoredKey)
  Write-Host "Key written to $outputPath. Import it into GpgFrontend, then delete the file."
}
finally {
  Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
