<#
Packages a novel-source plugin into the signed ZIP the app imports.

The archive holds exactly three entries, and the host rejects anything else
(see rust/src/novel_wasm/package.rs):

  manifest.json  UTF-8 manifest with the fields below
  manifest.sig   raw 64-byte Ed25519 signature over the manifest bytes
  source.wasm    the WASI Preview 1 module

`manifest.sig` signs the manifest's raw bytes, so the manifest is written
first and its bytes are what get signed. Re-serializing the manifest after
signing would change the bytes and break verification.

The publisher is the Base64 form of the 32-byte public key that belongs to
the signing key. The host accepts any publisher for the third-party
`json-v1` protocol; the built-in key is only required for `native-v1`
modules that declare `bookstoreFeed`.

Usage:
  pwsh ./scripts/package_novel_zip.ps1 -Source example_novels `
    -Module rust/target/example/wasm32-wasip1/release/example_novel_source.wasm `
    -SigningKey path/to/publisher.pem -Version 1.0.0 `
    -Output dist/plugins/example-novels-plugin-1.0.0.zip

Optional:
  -Name         human-readable plugin name (defaults to the source id)
  -HttpsHosts   comma-separated hosts the module may contact
  -Protocol     json-v1 (default) or native-v1
  -BookstoreFeed  declare the native-v1 homepage capability

Comments are kept in ASCII on purpose so the file parses cleanly on
Windows PowerShell 5.1 without a UTF-8 BOM.
#>

param(
    [Parameter(Mandatory = $true)][string]$Source,
    [Parameter(Mandatory = $true)][string]$Module,
    [Parameter(Mandatory = $true)][string]$SigningKey,
    [Parameter(Mandatory = $true)][string]$Version,
    [Parameter(Mandatory = $true)][string]$Output,
    [string]$Name,
    [string]$HttpsHosts = '',
    [string]$Protocol = 'json-v1',
    [switch]$BookstoreFeed
)

$ErrorActionPreference = 'Stop'

$AppDir = Split-Path -Parent $PSScriptRoot

# The version is three numeric fields. The host parses it the same way, and a
# malformed value would only fail at import time.
if ($Version -notmatch '^\d{1,9}\.\d{1,9}\.\d{1,9}$') {
    Write-Error "Version must be three numeric fields (major.minor.patch), got '$Version'"
    exit 1
}
if ($Source -notmatch '^[a-z][a-z0-9_-]{0,31}$') {
    Write-Error "Source id must start with a lowercase letter and be 1-32 chars of a-z, 0-9, '-' or '_', got '$Source'"
    exit 1
}
if (-not (Test-Path -LiteralPath $Module)) {
    Write-Error "Module not found: $Module"
    exit 1
}
if (-not (Test-Path -LiteralPath $SigningKey)) {
    Write-Error "Signing key not found: $SigningKey"
    exit 1
}
if ($Protocol -notin @('json-v1', 'native-v1')) {
    Write-Error "Protocol must be json-v1 or native-v1, got '$Protocol'"
    exit 1
}
if ($BookstoreFeed -and $Protocol -ne 'native-v1') {
    Write-Error 'BookstoreFeed is only meaningful for the native-v1 protocol'
    exit 1
}

$openssl = Get-Command openssl -ErrorAction SilentlyContinue
if (-not $openssl) {
    Write-Error 'openssl not found in PATH. OpenSSL is needed to derive the publisher key and sign the manifest.'
    exit 1
}

$work = Join-Path ([System.IO.Path]::GetTempPath()) ("novel-zip-" + [System.Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $work -Force | Out-Null

try {
    # The publisher is the Base64 public key that matches the signing key.
    $publicKeyPath = Join-Path $work 'publisher.pub'
    & $openssl.Source pkey -in $SigningKey -pubout -out $publicKeyPath
    if ($LASTEXITCODE -ne 0) { throw "openssl failed to read the signing key (exit code $LASTEXITCODE)" }

    # pkey outputs a PEM public key; the manifest wants the raw 32 bytes.
    $rawKeyPath = Join-Path $work 'publisher.raw'
    & $openssl.Source pkey -in $SigningKey -pubout -outform DER -out $rawKeyPath
    if ($LASTEXITCODE -ne 0) { throw "openssl failed to export the public key (exit code $LASTEXITCODE)" }

    # A DER SubjectPublicKeyInfo for Ed25519 is a fixed 12-byte prefix plus
    # the 32-byte key, so the raw key is the tail.
    $der = [System.IO.File]::ReadAllBytes($rawKeyPath)
    if ($der.Length -ne 44) {
        throw "unexpected Ed25519 public key length $($der.Length) bytes (expected 44)"
    }
    $publisher = [System.Convert]::ToBase64String($der, 12, 32)

    # The module digest is over the exact bytes that go into the archive.
    $moduleHash = (Get-FileHash -LiteralPath $Module -Algorithm SHA256).Hash.ToLowerInvariant()

    $hosts = @()
    if ($HttpsHosts) {
        $hosts = $HttpsHosts -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    }

    $manifest = [ordered]@{
        manifestVersion = 1
        apiVersion      = 1
        sourceId        = $Source
        name            = $(if ($Name) { $Name } else { $Source })
        version         = $Version
        protocol        = $Protocol
        httpsHosts      = $hosts
        publisher       = $publisher
        moduleSha256    = $moduleHash
    }
    if ($BookstoreFeed) { $manifest['bookstoreFeed'] = $true }

    # The signature covers the manifest bytes, so the manifest is serialized
    # once and that exact byte string is what gets signed.
    $manifestPath = Join-Path $work 'manifest.json'
    $manifestBytes = [System.Text.Encoding]::UTF8.GetBytes(
        ($manifest | ConvertTo-Json -Depth 5 -Compress))
    [System.IO.File]::WriteAllBytes($manifestPath, $manifestBytes)

    $signaturePath = Join-Path $work 'manifest.sig'
    & $openssl.Source pkeyutl -sign -inkey $SigningKey -rawin -in $manifestPath -out $signaturePath
    if ($LASTEXITCODE -ne 0) { throw "openssl failed to sign the manifest (exit code $LASTEXITCODE)" }

    $signature = [System.IO.File]::ReadAllBytes($signaturePath)
    if ($signature.Length -ne 64) {
        throw "unexpected signature length $($signature.Length) bytes (expected 64)"
    }

    # The archive must contain exactly these three entries, no directory
    # entries and no extras.
    $outputDir = Split-Path -Parent $Output
    if ($outputDir -and -not (Test-Path -LiteralPath $outputDir)) {
        New-Item -ItemType Directory -Path $outputDir -Force | Out-Null
    }
    if (Test-Path -LiteralPath $Output) {
        Remove-Item -LiteralPath $Output -Force
    }
    # `ZipArchiveMode` lives in System.IO.Compression and `ZipFile` in
    # System.IO.Compression.FileSystem; Windows PowerShell 5.1 loads neither
    # by default, and the archive cannot be written without both.
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $archive = [System.IO.Compression.ZipFile]::Open($Output, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($entry in @(
                @{ Name = 'manifest.json'; Path = $manifestPath },
                @{ Name = 'manifest.sig'; Path = $signaturePath },
                @{ Name = 'source.wasm'; Path = $Module })) {
            $created = $archive.CreateEntry($entry.Name, [System.IO.Compression.CompressionLevel]::Optimal)
            $stream = $created.Open()
            try {
                $bytes = [System.IO.File]::ReadAllBytes($entry.Path)
                $stream.Write($bytes, 0, $bytes.Length)
            }
            finally { $stream.Dispose() }
        }
    }
    finally { $archive.Dispose() }

    Write-Host "==> packaged $Source $Version"
    Write-Host "    publisher  : $publisher"
    Write-Host "    module     : $moduleHash"
    Write-Host "    output     : $Output"
}
finally {
    Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
}
