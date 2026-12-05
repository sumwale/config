param([string]$OutFile = "$PSScriptRoot\restored.asc")
$ErrorActionPreference = 'Stop'
$ykman = 'C:\Program Files\Yubico\YubiKey Manager CLI\ykman.exe'   # adjust
$expected = ((Get-Content "$PSScriptRoot\key.sha256" -Raw).Trim() -split '\s+')[0]

$tmp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory $tmp | Out-Null

function Read-PivObject([string]$id) {
  $f = Join-Path $tmp $id
  & $ykman piv objects export $id $f
  if ($LASTEXITCODE -ne 0) { throw "Failed to read PIV object $id" }
  , [IO.File]::ReadAllBytes($f)
}

try {
  $meta = @([Text.Encoding]::ASCII.GetString((Read-PivObject '5f00ff')).Trim() -split '\s+')
  $count = [int]$meta[0]
  if ($count -lt 1 -or $count -gt 16) { throw "Invalid chunk count: $count" }

  $data = New-Object IO.MemoryStream
  for ($i = 0; $i -lt $count; $i++) {
    $b = Read-PivObject ('5f00{0:x2}' -f $i)
    $data.Write($b, 0, $b.Length)
  }
  $bytes = $data.ToArray()

  # Check the compressed blob before decompressing
  $sha = [Security.Cryptography.SHA256]::Create()
  $actual = [BitConverter]::ToString($sha.ComputeHash($bytes)) -replace '-', ''
  if ($actual -ne $expected) { throw 'SHA-256 mismatch; key not written' }
  Write-Host 'SHA-256 verified.'

  $src = New-Object IO.MemoryStream(,$bytes)
  $gz = New-Object IO.Compression.GZipStream($src, [IO.Compression.CompressionMode]::Decompress)
  $plain = New-Object IO.MemoryStream
  $gz.CopyTo($plain)
  $gz.Dispose()

  # ASCII-armor for import
  $b64 = [Convert]::ToBase64String($plain.ToArray()) -replace '(.{64})', "`$1`n"
  $asc = "-----BEGIN PGP PRIVATE KEY BLOCK-----`n`n$($b64.TrimEnd())`n-----END PGP PRIVATE KEY BLOCK-----`n"
  $path = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutFile)
  [IO.File]::WriteAllText($path, $asc)
  Write-Host "Key written to $path. Import it into GpgFrontend, then delete the file."
}
finally {
  Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
}
