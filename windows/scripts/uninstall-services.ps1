# UVLS optional Windows service uninstaller.
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# Usage:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\uninstall-services.ps1
#
# Behavior:
# - Requires Administrator; exits 2 on non-admin and changes nothing.
# - Stops UVLS-Apache first, then UVLS-MySQL (bounded waits).
# - Deletes both services with sc.exe delete and waits until they are gone.
# - Leaves runtime/mysql-data, app/uploads, and config/ untouched.
# - Idempotent: missing services are reported and treated as already removed (exit 0).

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib.ps1')

$bundleRoot = Get-BundleRoot
$mysqlServiceName = 'UVLS-MySQL'
$apacheServiceName = 'UVLS-Apache'
$waitTimeoutSeconds = 60

function Write-ErrorLine {
    param([string]$Message)
    [Console]::Error.WriteLine('[ERROR] ' + $Message)
}

function Write-Info {
    param([string]$Message)
    Write-Host $Message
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

function Remove-UvlsService {
    param([string]$Name)

    $service = Get-ServiceIfExists -Name $Name
    if ($null -eq $service) {
        Write-Info "Service '$Name' is not installed."
        return $true
    }

    Write-Info "Deleting service '$Name' with sc.exe delete..."
    $previousErrorAction = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawOutput = @(& sc.exe delete $Name 2>&1)
        $exitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    $lines = @()
    foreach ($line in $rawOutput) {
        $lines += ([string]$line).Trim()
    }
    $outputText = ($lines -join "`n").Trim()

    # 1072 = ERROR_SERVICE_MARKED_FOR_DELETE: deletion is pending; wait below.
    if ($exitCode -ne 0 -and $exitCode -ne 1072) {
        Write-ErrorLine ("sc.exe delete $Name failed with exit code $exitCode. Output: $outputText")
        return $false
    }

    $deadline = (Get-Date).AddSeconds($waitTimeoutSeconds)
    while ($true) {
        $remaining = Get-ServiceIfExists -Name $Name
        if ($null -eq $remaining) {
            Write-Info ("Service '$Name' deleted. " + $outputText)
            return $true
        }
        if ((Get-Date) -ge $deadline) {
            Write-ErrorLine "Service '$Name' still exists after sc.exe delete and ${waitTimeoutSeconds}s wait."
            return $false
        }
        Start-Sleep -Milliseconds 500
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

# --- 2. Stop Apache first, then MySQL ---
$apacheService = Get-ServiceIfExists -Name $apacheServiceName
if ($null -eq $apacheService) {
    Write-Info "Apache service '$apacheServiceName' is not installed."
} elseif ([string]$apacheService.Status -eq 'Stopped') {
    Write-Info "Apache service '$apacheServiceName' is already stopped."
} else {
    Write-Info "Stopping Apache service '$apacheServiceName'..."
    if (-not (Stop-ServiceBounded -Name $apacheServiceName -TimeoutSeconds $waitTimeoutSeconds)) {
        exit 1
    }
    Write-Info "Apache service '$apacheServiceName' stopped."
}

$mysqlService = Get-ServiceIfExists -Name $mysqlServiceName
if ($null -eq $mysqlService) {
    Write-Info "MySQL service '$mysqlServiceName' is not installed."
} elseif ([string]$mysqlService.Status -eq 'Stopped') {
    Write-Info "MySQL service '$mysqlServiceName' is already stopped."
} else {
    Write-Info "Stopping MySQL service '$mysqlServiceName'..."
    if (-not (Stop-ServiceBounded -Name $mysqlServiceName -TimeoutSeconds $waitTimeoutSeconds)) {
        exit 1
    }
    Write-Info "MySQL service '$mysqlServiceName' stopped."
}

# --- 3. Delete both services and wait until gone ---
if (-not (Remove-UvlsService -Name $apacheServiceName)) {
    exit 1
}
if (-not (Remove-UvlsService -Name $mysqlServiceName)) {
    exit 1
}

# --- 4. Confirm both services are gone ---
$remainingNames = @()
if ($null -ne (Get-ServiceIfExists -Name $apacheServiceName)) {
    $remainingNames += $apacheServiceName
}
if ($null -ne (Get-ServiceIfExists -Name $mysqlServiceName)) {
    $remainingNames += $mysqlServiceName
}
if ($remainingNames.Count -gt 0) {
    Write-ErrorLine ("Service(s) still present after uninstall: " + ($remainingNames -join ', '))
    exit 1
}

Write-Info 'Data and configuration were left untouched (runtime/mysql-data, app/uploads, config/).'
Write-Info 'UVLS Windows services uninstalled.'
exit 0
