# UVLS optional Windows service installer.
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# Usage:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\install-services.ps1
#
# Behavior:
# - Requires Administrator; exits 2 on non-admin and changes nothing.
# - Ensures the portable server is stopped (calls stop.ps1 when needed).
# - Installs UVLS-MySQL and UVLS-Apache only when absent.
# - Refuses to overwrite an existing service of the same name whose executable
#   points outside this bundle.
# - Sets both services to start= auto and makes UVLS-Apache depend on UVLS-MySQL.
# - Starts both services, waits (bounded) for 127.0.0.1:3310 and
#   http://127.0.0.1:8082/login.php, then runs status.ps1.
# - On failure shows component logs, stops services started by this run, and
#   exits 1.
# - Idempotent: if both services already point at this bundle, ensures they are
#   running and exits 0 without reinstalling them.

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib.ps1')

$bundleRoot = Get-BundleRoot
$configDir = Join-Path $bundleRoot 'config'
$runtimeDir = Join-Path $bundleRoot 'runtime'
$logDir = Join-Path $runtimeDir 'logs'
$serverEnvPath = Join-Path $configDir 'server.env'
$myIniPath = Join-Path $configDir 'my.ini'
$httpdConfPath = Join-Path $configDir 'httpd.conf'
$mysqlExe = Join-Path $bundleRoot 'mysql/bin/mysqld.exe'
$httpdExe = Join-Path $bundleRoot 'apache/bin/httpd.exe'
$stopScript = Join-Path $PSScriptRoot 'stop.ps1'
$statusScript = Join-Path $PSScriptRoot 'status.ps1'

$mysqlServiceName = 'UVLS-MySQL'
$apacheServiceName = 'UVLS-Apache'
$mysqlPort = 3310
$apachePort = 8082
$loginUrl = "http://127.0.0.1:$apachePort/login.php"
$waitTimeoutSeconds = 60
$mysqlErrorLog = Join-Path $logDir 'mysql-error.log'
$apacheErrorLog = Join-Path $logDir 'apache-error.log'

$script:startedMysql = $false
$script:startedApache = $false

function Write-ErrorLine {
    param([string]$Message)
    [Console]::Error.WriteLine('[ERROR] ' + $Message)
}

function Write-Info {
    param([string]$Message)
    Write-Host $Message
}

function Show-LogTail {
    param(
        [string]$Path,
        [int]$Lines = 20
    )
    if ([string]::IsNullOrWhiteSpace($Path)) {
        return
    }
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        Write-Host ("--- last $Lines lines of $Path ---")
        $tail = @(Get-Content -LiteralPath $Path -Tail $Lines -ErrorAction SilentlyContinue)
        if ($tail.Count -eq 0) {
            Write-Host '(log is empty)'
        } else {
            foreach ($line in $tail) {
                Write-Host $line
            }
        }
    } else {
        Write-Host ("--- log not found: $Path ---")
    }
}

function Show-ServiceLogs {
    Show-LogTail -Path $mysqlErrorLog
    Show-LogTail -Path $apacheErrorLog
}

function Get-ServiceIfExists {
    param([string]$Name)
    try {
        $service = Get-Service -Name $Name -ErrorAction SilentlyContinue
        if ($null -eq $service) {
            return $null
        }
        return $service
    } catch {
        return $null
    }
}

function Get-ServiceBinaryPath {
    param([string]$Name)

    $pathName = ''
    try {
        $service = Get-CimInstance -ClassName Win32_Service -Filter "Name='$Name'" -ErrorAction Stop
        if ($null -ne $service) {
            $pathName = [string]$service.PathName
        }
    } catch {
        $pathName = ''
    }
    if (-not [string]::IsNullOrWhiteSpace($pathName)) {
        return $pathName
    }

    # Fallback for hosts without CIM: parse "sc.exe qc <name>" BINARY_PATH_NAME.
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawOutput = @(& sc.exe qc $Name 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    if ($exitCode -eq 0) {
        foreach ($line in $rawOutput) {
            $text = [string]$line
            if ($text -match '^\s*BINARY_PATH_NAME\s*:\s*(.+?)\s*$') {
                return $matches[1]
            }
        }
    }
    return ''
}

function Get-ExecutableFromCommandLine {
    param([string]$CommandLine)
    if ([string]::IsNullOrWhiteSpace($CommandLine)) {
        return ''
    }
    $text = $CommandLine.Trim()
    if ($text.StartsWith('"')) {
        $closing = $text.IndexOf('"', 1)
        if ($closing -gt 1) {
            return $text.Substring(1, $closing - 1)
        }
        return $text.Trim('"')
    }
    $match = [regex]::Match($text, '^([^\s]+)')
    if ($match.Success) {
        return $match.Groups[1].Value
    }
    return $text
}

function Test-ExistingServiceBelongsToBundle {
    param(
        [string]$Name,
        [string]$ExpectedExe
    )

    $imagePath = Get-ServiceBinaryPath -Name $Name
    if ([string]::IsNullOrWhiteSpace($imagePath)) {
        Write-ErrorLine ("Existing service '$Name' was found but its binary path could not be determined. Refusing to overwrite it. Delete or rename the existing service first.")
        return $false
    }

    $existingExe = Get-ExecutableFromCommandLine -CommandLine $imagePath
    if ([string]::IsNullOrWhiteSpace($existingExe)) {
        Write-ErrorLine ("Existing service '$Name' was found but its executable could not be parsed from '$imagePath'. Refusing to overwrite it. Delete or rename the existing service first.")
        return $false
    }

    try {
        $actual = [System.IO.Path]::GetFullPath($existingExe).Replace('\', '/')
        $expected = [System.IO.Path]::GetFullPath($ExpectedExe).Replace('\', '/')
    } catch {
        Write-ErrorLine ("Existing service '$Name' points to '$existingExe', which could not be resolved. Refusing to overwrite it. Delete or rename the existing service first.")
        return $false
    }

    if (-not $actual.Equals($expected, [System.StringComparison]::OrdinalIgnoreCase)) {
        Write-ErrorLine ("Existing service '$Name' points outside this bundle: executable '$existingExe' (binary command line '$imagePath') is not this bundle's '$ExpectedExe' under '$bundleRoot'. Refusing to overwrite it. Delete or rename the existing service first.")
        return $false
    }

    Write-Info ("Existing service '$Name' belongs to this bundle: $existingExe")
    return $true
}

function Set-ServiceAutoStart {
    param([string]$Name)

    Write-Info "Setting service '$Name' start= auto..."
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawOutput = @(& sc.exe config $Name start= auto 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    $lines = @()
    foreach ($line in $rawOutput) {
        $lines += ([string]$line).Trim()
    }
    $outputText = ($lines -join "`n").Trim()
    if ($exitCode -ne 0) {
        Write-ErrorLine ("sc.exe config $Name start= auto failed with exit code $exitCode. Output: $outputText")
        return $false
    }
    Write-Info ("Service '$Name' set to start= auto. " + $outputText)
    return $true
}

function Set-ServiceDependency {
    param(
        [string]$Name,
        [string]$Dependency
    )

    Write-Info "Setting service '$Name' depend= $Dependency..."
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawOutput = @(& sc.exe config $Name depend= $Dependency 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    $lines = @()
    foreach ($line in $rawOutput) {
        $lines += ([string]$line).Trim()
    }
    $outputText = ($lines -join "`n").Trim()
    if ($exitCode -ne 0) {
        Write-ErrorLine ("sc.exe config $Name depend= $Dependency failed with exit code $exitCode. Output: $outputText")
        return $false
    }
    Write-Info ("Service '$Name' dependency set to '$Dependency'. " + $outputText)
    return $true
}

function Start-ServiceBounded {
    param(
        [string]$Name,
        [int]$TimeoutSeconds = 60
    )

    $service = Get-ServiceIfExists -Name $Name
    if ($null -ne $service -and [string]$service.Status -eq 'Running') {
        Write-Info "Service '$Name' is already running."
        return $true
    }

    try {
        Start-Service -Name $Name -ErrorAction Stop
    } catch {
        Write-ErrorLine ("Failed to start service '$Name': " + $_.Exception.Message)
        return $false
    }

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $service = Get-ServiceIfExists -Name $Name
        if ($null -ne $service -and [string]$service.Status -eq 'Running') {
            Write-Info "Service '$Name' is running."
            return $true
        }
        if ((Get-Date) -ge $deadline) {
            Write-ErrorLine "Service '$Name' did not reach Running within ${TimeoutSeconds}s."
            return $false
        }
        Start-Sleep -Milliseconds 500
    }
}

function Stop-ServiceBounded {
    param(
        [string]$Name,
        [int]$TimeoutSeconds = 60
    )

    $service = Get-ServiceIfExists -Name $Name
    if ($null -eq $service) {
        return $true
    }
    if ([string]$service.Status -eq 'Stopped') {
        return $true
    }

    try {
        Stop-Service -Name $Name -ErrorAction Stop
    } catch {
        Write-ErrorLine ("Failed to stop service '$Name': " + $_.Exception.Message)
        return $false
    }

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $service = Get-ServiceIfExists -Name $Name
        if ($null -eq $service -or [string]$service.Status -eq 'Stopped') {
            return $true
        }
        if ((Get-Date) -ge $deadline) {
            Write-ErrorLine "Service '$Name' did not reach Stopped within ${TimeoutSeconds}s."
            return $false
        }
        Start-Sleep -Milliseconds 500
    }
}

function Invoke-Rollback {
    Write-Info 'Rolling back services started by this invocation...'
    if ($script:startedApache) {
        if (Stop-ServiceBounded -Name $apacheServiceName -TimeoutSeconds $waitTimeoutSeconds) {
            Write-Info "Apache service '$apacheServiceName' is stopped."
        } else {
            Write-ErrorLine "Apache service '$apacheServiceName' could not be stopped; it may still be running."
        }
    }
    if ($script:startedMysql) {
        if (Stop-ServiceBounded -Name $mysqlServiceName -TimeoutSeconds $waitTimeoutSeconds) {
            Write-Info "MySQL service '$mysqlServiceName' is stopped."
        } else {
            Write-ErrorLine "MySQL service '$mysqlServiceName' could not be stopped; it may still be running."
        }
    }
}

# --- 1. Require Administrator (exit 2, change nothing) ---
try {
    $null = Assert-Admin
} catch {
    [Console]::Error.WriteLine('[ERROR] ' + $_.Exception.Message)
    exit 2
}

Write-Info "UVLS bundle root: $bundleRoot"

# --- 2. Validate required bundle files ---
$missing = @()
foreach ($required in @($myIniPath, $httpdConfPath, $serverEnvPath, $mysqlExe, $httpdExe, $stopScript, $statusScript)) {
    if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
        $missing += $required
    }
}
if ($missing.Count -gt 0) {
    Write-ErrorLine ("Missing required file(s): " + ($missing -join ', ') + '. Run install.ps1 first.')
    exit 1
}

# --- 3. Preflight existing services (never overwrite a service pointing outside this bundle) ---
$mysqlService = Get-ServiceIfExists -Name $mysqlServiceName
$apacheService = Get-ServiceIfExists -Name $apacheServiceName

if ($null -ne $mysqlService) {
    if (-not (Test-ExistingServiceBelongsToBundle -Name $mysqlServiceName -ExpectedExe $mysqlExe)) {
        exit 1
    }
}
if ($null -ne $apacheService) {
    if (-not (Test-ExistingServiceBelongsToBundle -Name $apacheServiceName -ExpectedExe $httpdExe)) {
        exit 1
    }
}

$bothInstalled = ($null -ne $mysqlService) -and ($null -ne $apacheService)
$bothRunning = $bothInstalled -and ([string]$mysqlService.Status -eq 'Running') -and ([string]$apacheService.Status -eq 'Running')

# --- 4. Ensure the portable server is stopped before installing/starting services ---
if ($bothRunning) {
    Write-Info 'Both UVLS services are already installed and running; skipping portable stop.'
} else {
    Write-Info 'Ensuring any portable server is stopped before installing services...'
    & $stopScript
    $stopExitCode = $LASTEXITCODE
    if ($stopExitCode -ne 0) {
        Write-ErrorLine ("stop.ps1 failed with exit code $stopExitCode; refusing to install services while the portable server state is unknown.")
        exit 1
    }
}

# --- 5. Install missing services ---
if ($null -eq $mysqlService) {
    Write-Info "Installing MySQL service '$mysqlServiceName'..."
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawOutput = @(& $mysqlExe --install $mysqlServiceName "--defaults-file=$myIniPath" 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    $lines = @()
    foreach ($line in $rawOutput) {
        $lines += ([string]$line).Trim()
    }
    $outputText = ($lines -join "`n").Trim()
    if ($exitCode -ne 0) {
        Write-ErrorLine ("mysqld.exe --install $mysqlServiceName failed with exit code $exitCode. Output: $outputText")
        Show-ServiceLogs
        Invoke-Rollback
        exit 1
    }
    Write-Info ("MySQL service installed. " + $outputText)
}

if ($null -eq $apacheService) {
    Write-Info "Installing Apache service '$apacheServiceName'..."
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawOutput = @(& $httpdExe -k install -n $apacheServiceName -f $httpdConfPath 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    $lines = @()
    foreach ($line in $rawOutput) {
        $lines += ([string]$line).Trim()
    }
    $outputText = ($lines -join "`n").Trim()
    if ($exitCode -ne 0) {
        Write-ErrorLine ("httpd.exe -k install -n $apacheServiceName -f $httpdConfPath failed with exit code $exitCode. Output: $outputText")
        Show-ServiceLogs
        Invoke-Rollback
        exit 1
    }
    Write-Info ("Apache service installed. " + $outputText)
}

# --- 6. Configure start= auto and Apache dependency on MySQL ---
if (-not (Set-ServiceAutoStart -Name $mysqlServiceName)) {
    Show-ServiceLogs
    Invoke-Rollback
    exit 1
}
if (-not (Set-ServiceAutoStart -Name $apacheServiceName)) {
    Show-ServiceLogs
    Invoke-Rollback
    exit 1
}
if (-not (Set-ServiceDependency -Name $apacheServiceName -Dependency $mysqlServiceName)) {
    Show-ServiceLogs
    Invoke-Rollback
    exit 1
}

# --- 7. Start MySQL, wait for port 3310 ---
$currentMysql = Get-ServiceIfExists -Name $mysqlServiceName
if ($null -eq $currentMysql -or [string]$currentMysql.Status -ne 'Running') {
    $script:startedMysql = $true
}
Write-Info "Starting MySQL service '$mysqlServiceName'..."
if (-not (Start-ServiceBounded -Name $mysqlServiceName -TimeoutSeconds $waitTimeoutSeconds)) {
    Show-ServiceLogs
    Invoke-Rollback
    exit 1
}

Write-Info "Waiting for 127.0.0.1:$mysqlPort to accept connections..."
if (-not (Wait-ForTcpPort -HostName '127.0.0.1' -Port $mysqlPort -TimeoutSeconds $waitTimeoutSeconds)) {
    Write-ErrorLine "MySQL service '$mysqlServiceName' did not start listening on 127.0.0.1:$mysqlPort within ${waitTimeoutSeconds}s."
    Show-ServiceLogs
    Invoke-Rollback
    exit 1
}
Write-Info "MySQL is listening on 127.0.0.1:$mysqlPort."

# --- 8. Start Apache, wait for HTTP 200 ---
$currentApache = Get-ServiceIfExists -Name $apacheServiceName
if ($null -eq $currentApache -or [string]$currentApache.Status -ne 'Running') {
    $script:startedApache = $true
}
Write-Info "Starting Apache service '$apacheServiceName'..."
if (-not (Start-ServiceBounded -Name $apacheServiceName -TimeoutSeconds $waitTimeoutSeconds)) {
    Show-ServiceLogs
    Invoke-Rollback
    exit 1
}

Write-Info "Waiting for $loginUrl to return HTTP 200..."
if (-not (Wait-ForHttp -Url $loginUrl -TimeoutSeconds $waitTimeoutSeconds -ExpectedStatusCode @(200))) {
    Write-ErrorLine "Apache service '$apacheServiceName' did not serve $loginUrl with HTTP 200 within ${waitTimeoutSeconds}s."
    Show-ServiceLogs
    Invoke-Rollback
    exit 1
}
Write-Info "Apache is serving $loginUrl with HTTP 200."

# --- 9. Run status.ps1 ---
Write-Info 'Running status.ps1...'
& $statusScript
$statusExitCode = $LASTEXITCODE
if ($statusExitCode -ne 0) {
    Write-ErrorLine "status.ps1 exited with code $statusExitCode after installing services."
    Show-ServiceLogs
    Invoke-Rollback
    exit 1
}

Write-Info "UVLS Windows services installed and running: $mysqlServiceName, $apacheServiceName."
exit 0
