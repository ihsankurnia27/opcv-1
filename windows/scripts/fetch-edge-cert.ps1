# UVLS edge certificate fetch (trust on first use).
#
# Connects to the edge gauge service with TcpClient + SslStream, completes the
# TLS handshake only (no HTTP request is sent), accepts the presented
# certificate for this one fetch, and saves it as a PEM certificate for PHP
# curl. The certificate is never added to the Windows trust store.
#
# Target: Windows PowerShell 5.1 compatible.
# Exit codes: 0 success, 1 TLS/connection/certificate failure, 2 bad usage.

[CmdletBinding()]
param(
    [string]$EdgeHost = '192.168.127.227',
    [int]$EdgePort = 8765,
    [string]$ExpectedSha256 = ''
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib.ps1')

function Write-ErrorLine {
    param([string]$Message)
    [Console]::Error.WriteLine('[ERROR] ' + $Message)
}

function Write-InfoLine {
    param([string]$Message)
    Write-Host $Message
}

if ([string]::IsNullOrWhiteSpace($EdgeHost)) {
    Write-ErrorLine 'Usage error: -EdgeHost must not be empty.'
    exit 2
}
$EdgeHost = $EdgeHost.Trim()
if ($EdgeHost -match '\s' -or $EdgeHost -match '[^\x20-\x7E]') {
    Write-ErrorLine 'Usage error: -EdgeHost must be an ASCII hostname or IP address without whitespace.'
    exit 2
}
if ($EdgePort -lt 1 -or $EdgePort -gt 65535) {
    Write-ErrorLine 'Usage error: -EdgePort must be between 1 and 65535.'
    exit 2
}

$normalizedExpected = ''
if ($PSBoundParameters.ContainsKey('ExpectedSha256')) {
    $normalizedExpected = ($ExpectedSha256 -replace '[\s:]', '').ToLowerInvariant()
    if ($normalizedExpected -notmatch '^[0-9a-f]{64}$') {
        Write-ErrorLine 'Usage error: -ExpectedSha256 must be a 64-character hexadecimal SHA-256 fingerprint.'
        exit 2
    }
}

try {
    $bundleRoot = Get-BundleRoot
    $configDir = Join-Path $bundleRoot 'config'
    $outputPath = Join-Path $configDir 'edge-cert.pem'

    Write-InfoLine ("Connecting to {0}:{1} for the TLS handshake only..." -f $EdgeHost, $EdgePort)

    $tcpClient = New-Object System.Net.Sockets.TcpClient
    $sslStream = $null
    try {
        $connectResult = $tcpClient.BeginConnect($EdgeHost, $EdgePort, $null, $null)
        if (-not $connectResult.AsyncWaitHandle.WaitOne(15000)) {
            throw ("Connection to {0}:{1} timed out after 15 seconds." -f $EdgeHost, $EdgePort)
        }
        $tcpClient.EndConnect($connectResult)
        $tcpClient.ReceiveTimeout = 15000
        $tcpClient.SendTimeout = 15000

        # Trust on first use: accept the certificate presented by the edge host
        # for this fetch only. The callback does not install or trust it anywhere.
        $validationCallback = [System.Net.Security.RemoteCertificateValidationCallback]{
            param($sender, $certificate, $chain, $sslPolicyErrors)
            return $true
        }

        $sslStream = New-Object System.Net.Security.SslStream($tcpClient.GetStream(), $false, $validationCallback)
        $sslStream.AuthenticateAsClient($EdgeHost)

        $remoteCertificate = $sslStream.RemoteCertificate
        if ($null -eq $remoteCertificate) {
            throw 'The edge server did not present a certificate.'
        }

        $derBytes = $remoteCertificate.GetRawCertData()
        if ($null -eq $derBytes -or $derBytes.Length -eq 0) {
            throw 'The edge certificate is empty.'
        }

        $sha256 = [System.Security.Cryptography.SHA256]::Create()
        try {
            $hashBytes = $sha256.ComputeHash($derBytes)
        } finally {
            $sha256.Dispose()
        }
        $fingerprint = -join ($hashBytes | ForEach-Object { $_.ToString('x2') })

        if ($normalizedExpected -ne '' -and $fingerprint -ne $normalizedExpected) {
            throw ("Certificate SHA-256 fingerprint mismatch: expected {0}, got {1}." -f $normalizedExpected, $fingerprint)
        }

        $base64 = [Convert]::ToBase64String($derBytes, [Base64FormattingOptions]::InsertLineBreaks)
        $pem = "-----BEGIN CERTIFICATE-----`r`n" + $base64 + "`r`n-----END CERTIFICATE-----`r`n"

        if (-not (Test-Path -LiteralPath $configDir -PathType Container)) {
            New-Item -ItemType Directory -Path $configDir -Force | Out-Null
        }
        Write-Utf8NoBom -Path $outputPath -Content $pem

        Write-InfoLine ("Edge certificate saved to: " + $outputPath)
        Write-InfoLine ("Edge certificate SHA-256 fingerprint: " + $fingerprint)
    } finally {
        if ($null -ne $sslStream) {
            try { $sslStream.Dispose() } catch { }
        }
        try { $tcpClient.Close() } catch { }
    }
} catch {
    Write-ErrorLine ('Failed to fetch edge certificate: ' + $_.Exception.Message)
    exit 1
}

exit 0
