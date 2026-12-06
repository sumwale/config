#Requires -RunAsAdministrator
param(
  [Parameter(Mandatory, Position = 0)]
  [ValidateNotNullOrEmpty()]
  [string]$RelyingPartyId
)

$ErrorActionPreference = 'Stop'
$fidoDir   = 'C:\Program Files\libfido2'
$ykmanPath = 'C:\Program Files\Yubico\YubiKey Manager CLI\ykman.exe'

$tempDir = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
New-Item -ItemType Directory $tempDir | Out-Null

try {
  $yubiKeys = @(& "$fidoDir\fido2-token.exe" -L |
    Where-Object { $_ -match 'vendor=0x1050' -and $_ -notmatch '^windows://' })
  if ($yubiKeys.Count -ne 1) { throw 'Insert exactly one YubiKey' }
  $devicePath = ($yubiKeys[0] -split ': vendor=')[0]

  # Metadata: count, salt, credential ID, wrapped password
  $metadataFile = Join-Path $tempDir 'metadata'
  & $ykmanPath piv objects export 5f00ff $metadataFile
  if ($LASTEXITCODE -ne 0) { throw 'Cannot read PIV object 5f00ff' }
  $metadata = @(([IO.File]::ReadAllText($metadataFile)).Trim() -split '\s+')
  if ($metadata.Count -ne 4) { throw 'Unexpected metadata' }
  $credentialId    = $metadata[1]
  $salt            = $metadata[2]
  $wrappedPassword = $metadata[3]

  $challenge = New-Object byte[] 32
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($challenge)

  # Input: client data hash, RP ID, credential ID, salt
  $assertInputFile = Join-Path $tempDir 'assert.in'
  # LF line endings only: a trailing CR would become part of the RP ID
  $assertInput = (@(
    [Convert]::ToBase64String($challenge),
    $RelyingPartyId,
    $credentialId,
    $salt
  ) -join "`n") + "`n"
  [IO.File]::WriteAllText($assertInputFile, $assertInput, [Text.Encoding]::ASCII)
  Format-Hex -Path $assertInputFile

  Write-Host 'Enter the FIDO PIN, then touch the YubiKey.'
  $assertOutput = @(& "$fidoDir\fido2-assert.exe" -G -h -v -i $assertInputFile $devicePath)
  if ($LASTEXITCODE -ne 0 -or $assertOutput.Count -ne 5) { throw 'fido2-assert failed' }

  # password = hmac-secret XOR wrapped password
  $hmacSecretBytes = [Convert]::FromBase64String($assertOutput[-1].Trim())
  $wrappedBytes    = [Convert]::FromBase64String($wrappedPassword)
  if ($hmacSecretBytes.Length -ne 32 -or $wrappedBytes.Length -ne 32) {
    throw 'Expected 32-byte values'
  }
  $passwordBytes = [byte[]](0..31 | ForEach-Object {
    $hmacSecretBytes[$_] -bxor $wrappedBytes[$_]
  })

  Write-Host "`nPassword:`n"
  Write-Host ([Convert]::ToBase64String($passwordBytes))
  Read-Host "`nCopy it, then press Enter to clear the screen" | Out-Null
  Clear-Host
}
finally {
  Remove-Item $tempDir -Recurse -Force -ErrorAction SilentlyContinue
}
