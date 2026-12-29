# UVLS portable/server status script.
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# Usage:
#   status.ps1         Human-readable status; exits 0 only when MySQL, Apache, HTTP, and DB pass.
#   status.ps1 -Json   Emits one JSON object to stdout; same exit code rule.

[CmdletBinding()]
param(
    [switch]$Json
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib.ps1')

$bundleRoot = Get-BundleRoot
$configDir = Join-Path $bundleRoot 'config'
$serverEnvPath = Join-Path $configDir 'server.env'
$mysqlExe = Join-Path $bundleRoot 'mysql/bin/mysqld.exe'
$mysqlClient = Join-Path $bundleRoot 'mysql/bin/mysql.exe'
$httpdExe = Join-Path $bundleRoot 'apache/bin/httpd.exe'

$mysqlPort = 3310
$apachePort = 8082
$mysqlServiceName = 'UVLS-MySQL'
$apacheServiceName = 'UVLS-Apache'
$loginUrl = 'http://127.0.0.1:8082/login.php'

function Get-ServiceIfExists {
    param([string]$Name)
    try {
        $service = Get-Service -Name $Name -ErrorAction SilentlyContinue
        return $service
    } catch {
        return $null
    }
}

function Test-ProcessPathMatches {
    param(
        [string]$ImagePath,
        [string]$ExpectedExe
    )
    if ([string]::IsNullOrWhiteSpace($ImagePath)) {
        return $false
    }
    try {
        $actual = [System.IO.Path]::GetFullPath($ImagePath).Replace('\', '/')
        $expected = [System.IO.Path]::GetFullPath($ExpectedExe).Replace('\', '/')
    } catch {
        return $false
    }
    return $actual.Equals($expected, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-PortStatus {
    param(
        [int]$Port,
        [string]$ExpectedExe,
        [string]$Mode
    )
    $listeners = @()
    $probeError = ''
    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Stop'
        $result = Get-PortOwner -Port $Port
        if ($null -ne $result) {
            $listeners = @($result)
        }
    } catch {
        $probeError = $_.Exception.Message
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }

    $listening = ($listeners.Count -gt 0)
    $ownedByBundle = $listening
    $firstPid = $null
    $firstPath = ''
    foreach ($listener in $listeners) {
        if ($null -eq $firstPid) {
            $firstPid = [int]$listener.ProcessId
            $firstPath = [string]$listener.ImagePath
        }
        if (-not (Test-ProcessPathMatches -ImagePath $listener.ImagePath -ExpectedExe $ExpectedExe)) {
            $ownedByBundle = $false
        }
    }

    return [ordered]@{
        port         = $Port
        listening    = $listening
        pid          = $firstPid
        mode         = $Mode
        ownedByBundle = $ownedByBundle
        processPath  = $firstPath
        probeError   = $probeError
    }
}

function Get-HttpLoginStatus {
    param([string]$Url)
    $statusCode = 0
    $errorMessage = ''
    try {
        $request = [System.Net.WebRequest]::Create($Url)
        $request.Method = 'GET'
        $request.Timeout = 5000
        $request.ReadWriteTimeout = 5000
        $request.AllowAutoRedirect = $false
        $response = $request.GetResponse()
        try {
            $statusCode = [int]$response.StatusCode
        } finally {
            $response.Close()
        }
    } catch [System.Net.WebException] {
        if ($null -ne $_.Exception.Response) {
            $statusCode = [int]$_.Exception.Response.StatusCode
            $_.Exception.Response.Close()
        } else {
            $errorMessage = $_.Exception.Message
        }
    } catch {
        $errorMessage = $_.Exception.Message
    }

    return [ordered]@{
        url     = $Url
        status  = $statusCode
        ok      = ($statusCode -eq 200)
        error   = $errorMessage
    }
}

function Get-DatabaseStatus {
    $reachable = $false
    $errorMessage = ''
    $tempOptionFile = ''

    if (-not (Test-Path -LiteralPath $serverEnvPath -PathType Leaf)) {
        $errorMessage = "Server configuration not found: $serverEnvPath"
        return [ordered]@{ reachable = $false; error = $errorMessage }
    }
    if (-not (Test-Path -LiteralPath $mysqlClient -PathType Leaf)) {
        $errorMessage = "MySQL client not found: $mysqlClient"
        return [ordered]@{ reachable = $false; error = $errorMessage }
    }

    try {
        $envValues = Read-EnvFile -Path $serverEnvPath
        $dbUser = Get-EnvValue -Values $envValues -Key 'DB_USER'
        $dbPass = Get-EnvValue -Values $envValues -Key 'DB_PASS'
        if ([string]::IsNullOrWhiteSpace($dbUser)) {
            $errorMessage = "DB_USER is missing or empty in $serverEnvPath"
            return [ordered]@{ reachable = $false; error = $errorMessage }
        }
        $tempOptionFile = New-TempClientOptionFile -User $dbUser -Password $dbPass -HostName '127.0.0.1' -Port $mysqlPort
        $previousErrorAction = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $rawOutput = @(& $mysqlClient "--defaults-extra-file=$tempOptionFile" '-N' '-B' '-e' 'SELECT 1' 2>&1)
            $exitCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $previousErrorAction
        }
        $outputText = (@($rawOutput | ForEach-Object { $_.ToString().Trim() }) -join "`n").Trim()
        if ($exitCode -ne 0) {
            $errorMessage = "mysql.exe exited with code $exitCode`: $outputText"
        } elseif ($outputText -ne '1') {
            $errorMessage = "SELECT 1 returned unexpected output: '$outputText'"
        } else {
            $reachable = $true
        }
    } catch {
        $errorMessage = $_.Exception.Message
    } finally {
        Remove-TempFile -Path $tempOptionFile
    }

    return [ordered]@{
        reachable = $reachable
        error     = $errorMessage
    }
}

$mysqlService = Get-ServiceIfExists -Name $mysqlServiceName
$apacheService = Get-ServiceIfExists -Name $apacheServiceName
$mysqlMode = 'portable'
$apacheMode = 'portable'
if ($null -ne $mysqlService) {
    $mysqlMode = 'service'
}
if ($null -ne $apacheService) {
    $apacheMode = 'service'
}

$overallMode = 'portable'
if ($mysqlMode -eq 'service' -and $apacheMode -eq 'service') {
    $overallMode = 'service'
} elseif ($mysqlMode -eq 'service' -or $apacheMode -eq 'service') {
    $overallMode = 'mixed'
}

$mysqlStatus = Get-PortStatus -Port $mysqlPort -ExpectedExe $mysqlExe -Mode $mysqlMode
$apacheStatus = Get-PortStatus -Port $apachePort -ExpectedExe $httpdExe -Mode $apacheMode
$httpStatus = Get-HttpLoginStatus -Url $loginUrl
$databaseStatus = Get-DatabaseStatus

$mysqlOk = ([bool]$mysqlStatus.listening -and [bool]$mysqlStatus.ownedByBundle)
$apacheOk = ([bool]$apacheStatus.listening -and [bool]$apacheStatus.ownedByBundle)
$httpOk = [bool]$httpStatus.ok
$databaseOk = [bool]$databaseStatus.reachable
$allOk = ($mysqlOk -and $apacheOk -and $httpOk -and $databaseOk)

$result = [ordered]@{
    mode     = $overallMode
    ok       = $allOk
    mysql    = $mysqlStatus
    apache   = $apacheStatus
    http     = $httpStatus
    database = $databaseStatus
}

if ($Json) {
    Write-Output ($result | ConvertTo-Json -Depth 5)
} else {
    Write-Host "UVLS status (bundle: $bundleRoot)"

    $mysqlState = 'NOT LISTENING'
    if ($mysqlStatus.listening) {
        $mysqlState = "LISTENING on port $mysqlPort (PID $($mysqlStatus.pid), bundle-owned=$($mysqlStatus.ownedByBundle), path='$($mysqlStatus.processPath)')"
    }
    $mysqlVerdict = 'FAIL'
    if ($mysqlOk) { $mysqlVerdict = 'OK' }
    Write-Host ("  MySQL    [$($mysqlStatus.mode)]: $mysqlState - $mysqlVerdict")

    $apacheState = 'NOT LISTENING'
    if ($apacheStatus.listening) {
        $apacheState = "LISTENING on port $apachePort (PID $($apacheStatus.pid), bundle-owned=$($apacheStatus.ownedByBundle), path='$($apacheStatus.processPath)')"
    }
    $apacheVerdict = 'FAIL'
    if ($apacheOk) { $apacheVerdict = 'OK' }
    Write-Host ("  Apache   [$($apacheStatus.mode)]: $apacheState - $apacheVerdict")

    $httpVerdict = 'FAIL'
    if ($httpOk) { $httpVerdict = 'OK' }
    $httpDetail = "status $($httpStatus.status)"
    if (-not [string]::IsNullOrWhiteSpace($httpStatus.error)) {
        $httpDetail = "$httpDetail ($($httpStatus.error))"
    }
    Write-Host ("  HTTP     : $($httpStatus.url) -> $httpDetail - $httpVerdict")

    $dbVerdict = 'FAIL'
    if ($databaseOk) { $dbVerdict = 'OK' }
    $dbDetail = 'REACHABLE (SELECT 1 as app user)'
    if (-not $databaseOk) {
        $dbDetail = "NOT REACHABLE ($($databaseStatus.error))"
    }
    Write-Host ("  Database : $dbDetail - $dbVerdict")

    if ($allOk) {
        Write-Host 'Overall: OK'
    } else {
        Write-Host 'Overall: FAIL'
    }
}

if ($allOk) {
    exit 0
}
exit 1
