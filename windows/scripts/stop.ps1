# UVLS portable/server stop script.
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# No parameters. Stops Apache first, then MySQL.
#
# Notes:
# - Console-started Apache cannot use "httpd -k stop"; this script verifies that the
#   target process belongs to this bundle and then stops it with taskkill /T and
#   Stop-Process -Force only if still alive (via Stop-BundledProcess).
# - MySQL is always shut down gracefully with "mysqladmin shutdown" using a temporary
#   option file; MySQL is never force-killed.

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib.ps1')

$bundleRoot = Get-BundleRoot
$configDir = Join-Path $bundleRoot 'config'
$runtimeDir = Join-Path $bundleRoot 'runtime'
$pidDir = Join-Path $runtimeDir 'pids'
$serverEnvPath = Join-Path $configDir 'server.env'
$mysqlExe = Join-Path $bundleRoot 'mysql/bin/mysqld.exe'
$mysqlAdmin = Join-Path $bundleRoot 'mysql/bin/mysqladmin.exe'
$httpdExe = Join-Path $bundleRoot 'apache/bin/httpd.exe'

$mysqlPort = 3310
$apachePort = 8082
$mysqlServiceName = 'UVLS-MySQL'
$apacheServiceName = 'UVLS-Apache'
$waitTimeoutSeconds = 60
$mysqlPidFile = Join-Path $pidDir 'mysql-launch.pid'
$apachePidFile = Join-Path $pidDir 'apache-launch.pid'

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
        return $service
    } catch {
        return $null
    }
}

function Get-PortListenersSafe {
    param([int]$Port)
    $owners = @()
    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Stop'
        $result = Get-PortOwner -Port $Port
        if ($null -ne $result) {
            $owners = @($result)
        }
    } catch {
        Write-Host ("[WARN] Unable to inspect port $Port`: " + $_.Exception.Message)
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    return $owners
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

function Get-ProcessPathSafe {
    param([int]$ProcessId)
    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $process) {
        return ''
    }
    try {
        return [string]$process.Path
    } catch {
        return ''
    }
}

function Get-BundledProcessIds {
    param([string]$ExpectedExe)
    $ids = @()
    $name = [System.IO.Path]::GetFileNameWithoutExtension($ExpectedExe)
    $processes = @(Get-Process -Name $name -ErrorAction SilentlyContinue)
    foreach ($process in $processes) {
        $path = ''
        try {
            $path = [string]$process.Path
        } catch {
            $path = ''
        }
        if (Test-ProcessPathMatches -ImagePath $path -ExpectedExe $ExpectedExe) {
            $ids += [int]$process.Id
        }
    }
    return $ids
}

function Read-PidFileValue {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return $null
    }
    $text = ([System.IO.File]::ReadAllText($Path)).Trim()
    $parsed = 0
    if ([int]::TryParse($text, [ref]$parsed)) {
        return $parsed
    }
    return $null
}

function Remove-PidFileIfExists {
    param([string]$Path)
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    }
}

function Wait-ForServiceStatus {
    param(
        [string]$Name,
        [string]$Status,
        [int]$TimeoutSeconds = 60
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $service = Get-ServiceIfExists -Name $Name
        if ($null -ne $service -and [string]$service.Status -eq $Status) {
            return $true
        }
        if ((Get-Date) -ge $deadline) {
            return $false
        }
        Start-Sleep -Milliseconds 500
    }
}

function Wait-ForPortClosed {
    param(
        [int]$Port,
        [int]$TimeoutSeconds = 60
    )
    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $listeners = @(Get-PortListenersSafe -Port $Port)
        if ($listeners.Count -eq 0) {
            return $true
        }
        if ((Get-Date) -ge $deadline) {
            return $false
        }
        Start-Sleep -Milliseconds 500
    }
}

# Require Administrator before any action (exit 2, change nothing).
try {
    $null = Assert-Admin
} catch {
    Write-ErrorLine ('Administrator privileges are required. Run stop.cmd from an elevated prompt. Reason: ' + $_.Exception.Message)
    exit 2
}

Write-Info "UVLS bundle root: $bundleRoot"

# --- 1. Stop Apache first ---
Write-Info 'Stopping Apache...'
$apacheService = Get-ServiceIfExists -Name $apacheServiceName
if ($null -ne $apacheService) {
    if ([string]$apacheService.Status -eq 'Stopped') {
        Write-Info "Apache service $apacheServiceName is already stopped."
    } else {
        try {
            Stop-Service -Name $apacheServiceName -ErrorAction Stop
        } catch {
            Write-ErrorLine ("Failed to stop Apache service ${apacheServiceName}: " + $_.Exception.Message)
            exit 1
        }
        if (-not (Wait-ForServiceStatus -Name $apacheServiceName -Status 'Stopped' -TimeoutSeconds $waitTimeoutSeconds)) {
            Write-ErrorLine "Apache service $apacheServiceName did not reach Stopped within ${waitTimeoutSeconds}s."
            exit 1
        }
        Write-Info "Apache service $apacheServiceName stopped."
    }
} else {
    $apacheListeners = @(Get-PortListenersSafe -Port $apachePort)
    $foreignApache = @()
    foreach ($listener in $apacheListeners) {
        if (-not (Test-ProcessPathMatches -ImagePath $listener.ImagePath -ExpectedExe $httpdExe)) {
            $foreignApache += $listener
        }
    }
    if ($foreignApache.Count -gt 0) {
        foreach ($listener in $foreignApache) {
            Write-ErrorLine ("Port $apachePort is in use by a foreign process (PID " + $listener.ProcessId + ", path '" + $listener.ImagePath + "'). Refusing to stop it.")
        }
        exit 1
    }

    # Validate / clean a stale PID file before using it.
    $apachePidFromFile = Read-PidFileValue -Path $apachePidFile
    if ($null -ne $apachePidFromFile) {
        $fileProcess = Get-Process -Id $apachePidFromFile -ErrorAction SilentlyContinue
        if ($null -eq $fileProcess) {
            Remove-PidFileIfExists -Path $apachePidFile
            Write-Info ("Removed stale PID file " + $apachePidFile + ": PID " + $apachePidFromFile + " is not running.")
            $apachePidFromFile = $null
        } else {
            $filePath = Get-ProcessPathSafe -ProcessId $apachePidFromFile
            if (-not (Test-ProcessPathMatches -ImagePath $filePath -ExpectedExe $httpdExe)) {
                Remove-PidFileIfExists -Path $apachePidFile
                Write-Info ("Removed stale PID file " + $apachePidFile + ": PID " + $apachePidFromFile + " belongs to '" + $filePath + "', not this bundle's httpd.exe; not killing it.")
                $apachePidFromFile = $null
            }
        }
    }

    $apacheTargets = New-Object System.Collections.Generic.List[int]
    foreach ($listener in $apacheListeners) {
        if (-not $apacheTargets.Contains([int]$listener.ProcessId)) {
            $apacheTargets.Add([int]$listener.ProcessId)
        }
    }
    if ($null -ne $apachePidFromFile) {
        if (-not $apacheTargets.Contains([int]$apachePidFromFile)) {
            $apacheTargets.Add([int]$apachePidFromFile)
        }
    }

    if ($apacheTargets.Count -eq 0) {
        Write-Info 'Apache is already stopped.'
    } else {
        Write-Info 'Note: console-started Apache cannot use "httpd -k stop"; using taskkill /PID <pid> /T and Stop-Process -Force only if still alive.'
        foreach ($targetPid in $apacheTargets) {
            $targetPath = Get-ProcessPathSafe -ProcessId $targetPid
            if (-not (Test-ProcessPathMatches -ImagePath $targetPath -ExpectedExe $httpdExe)) {
                Write-ErrorLine ("Refusing to stop PID $targetPid`: executable '$targetPath' is not this bundle's httpd.exe.")
                exit 1
            }
            try {
                $null = Stop-BundledProcess -ProcessId $targetPid -BundleRoot $bundleRoot
            } catch {
                Write-ErrorLine ("Failed to stop Apache PID ${targetPid}: " + $_.Exception.Message)
                exit 1
            }
            Write-Info "Stopped Apache PID $targetPid."
        }
        Remove-PidFileIfExists -Path $apachePidFile
    }

    if (-not (Wait-ForPortClosed -Port $apachePort -TimeoutSeconds 10)) {
        Write-ErrorLine "Apache port $apachePort is still listening after stopping this bundle's Apache."
        exit 1
    }
    Write-Info "Apache is stopped (port $apachePort is not listening)."
}

# --- 2. Stop MySQL ---
Write-Info 'Stopping MySQL...'
$mysqlService = Get-ServiceIfExists -Name $mysqlServiceName

$mysqlListeners = @(Get-PortListenersSafe -Port $mysqlPort)
$foreignMysql = @()
foreach ($listener in $mysqlListeners) {
    if (-not (Test-ProcessPathMatches -ImagePath $listener.ImagePath -ExpectedExe $mysqlExe)) {
        $foreignMysql += $listener
    }
}
if ($foreignMysql.Count -gt 0) {
    foreach ($listener in $foreignMysql) {
        Write-ErrorLine ("Port $mysqlPort is in use by a foreign process (PID " + $listener.ProcessId + ", path '" + $listener.ImagePath + "'). Refusing to stop it.")
    }
    exit 1
}

if ($null -ne $mysqlService) {
    if ([string]$mysqlService.Status -eq 'Stopped') {
        Write-Info "MySQL service $mysqlServiceName is already stopped."
        exit 0
    }
    try {
        Stop-Service -Name $mysqlServiceName -ErrorAction Stop
    } catch {
        Write-ErrorLine ("Failed to stop MySQL service ${mysqlServiceName}: " + $_.Exception.Message)
        exit 1
    }
    $deadline = (Get-Date).AddSeconds($waitTimeoutSeconds)
    while ($true) {
        $service = Get-ServiceIfExists -Name $mysqlServiceName
        $serviceStopped = ($null -eq $service) -or ([string]$service.Status -eq 'Stopped')
        $portClosed = (@(Get-PortListenersSafe -Port $mysqlPort).Count -eq 0)
        if ($serviceStopped -and $portClosed) {
            Write-Info "MySQL service $mysqlServiceName stopped."
            exit 0
        }
        if ((Get-Date) -ge $deadline) {
            Write-ErrorLine "MySQL service $mysqlServiceName did not stop and close port $mysqlPort within ${waitTimeoutSeconds}s."
            exit 1
        }
        Start-Sleep -Milliseconds 500
    }
}

# Portable MySQL mode.
$mysqlPidFromFile = Read-PidFileValue -Path $mysqlPidFile
if ($null -ne $mysqlPidFromFile) {
    $fileProcess = Get-Process -Id $mysqlPidFromFile -ErrorAction SilentlyContinue
    if ($null -eq $fileProcess) {
        Remove-PidFileIfExists -Path $mysqlPidFile
        Write-Info ("Removed stale PID file " + $mysqlPidFile + ": PID " + $mysqlPidFromFile + " is not running.")
        $mysqlPidFromFile = $null
    } else {
        $filePath = Get-ProcessPathSafe -ProcessId $mysqlPidFromFile
        if (-not (Test-ProcessPathMatches -ImagePath $filePath -ExpectedExe $mysqlExe)) {
            Remove-PidFileIfExists -Path $mysqlPidFile
            Write-Info ("Removed stale PID file " + $mysqlPidFile + ": PID " + $mysqlPidFromFile + " belongs to '" + $filePath + "', not this bundle's mysqld.exe; not killing it.")
            $mysqlPidFromFile = $null
        }
    }
}

$bundledMysqlIds = @(Get-BundledProcessIds -ExpectedExe $mysqlExe)
if ($mysqlListeners.Count -eq 0 -and $bundledMysqlIds.Count -eq 0) {
    Remove-PidFileIfExists -Path $mysqlPidFile
    Write-Info 'MySQL is already stopped.'
    exit 0
}

if (-not (Test-Path -LiteralPath $serverEnvPath -PathType Leaf)) {
    Write-ErrorLine "Cannot stop MySQL gracefully: configuration not found: $serverEnvPath"
    exit 1
}
if (-not (Test-Path -LiteralPath $mysqlAdmin -PathType Leaf)) {
    Write-ErrorLine "Cannot stop MySQL gracefully: mysqladmin.exe not found: $mysqlAdmin"
    exit 1
}

$envValues = Read-EnvFile -Path $serverEnvPath
$rootUser = Get-EnvValue -Values $envValues -Key 'MYSQL_ROOT_USER'
$rootPass = Get-EnvValue -Values $envValues -Key 'MYSQL_ROOT_PASS'
if ([string]::IsNullOrWhiteSpace($rootUser)) {
    Write-ErrorLine "Cannot stop MySQL gracefully: MYSQL_ROOT_USER is missing or empty in $serverEnvPath"
    exit 1
}

$tempRootOptionFile = ''
try {
    $tempRootOptionFile = New-TempClientOptionFile -User $rootUser -Password $rootPass -HostName '127.0.0.1' -Port $mysqlPort
    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $rawOutput = @(& $mysqlAdmin "--defaults-extra-file=$tempRootOptionFile" 'shutdown' 2>&1)
        $shutdownExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    $outputText = (@($rawOutput | ForEach-Object { $_.ToString().Trim() }) -join "`n").Trim()
    if ($shutdownExitCode -ne 0) {
        Write-ErrorLine ("mysqladmin shutdown failed with exit code $shutdownExitCode. Output: $outputText")
        Write-ErrorLine 'MySQL will NOT be force-killed. Resolve the MySQL error and retry.'
        exit 1
    }
} catch {
    Write-ErrorLine ("Failed to run mysqladmin shutdown: " + $_.Exception.Message)
    Write-ErrorLine 'MySQL will NOT be force-killed.'
    exit 1
} finally {
    Remove-TempFile -Path $tempRootOptionFile
}

$deadline = (Get-Date).AddSeconds($waitTimeoutSeconds)
while ($true) {
    $portClosed = (@(Get-PortListenersSafe -Port $mysqlPort).Count -eq 0)
    $remainingIds = @(Get-BundledProcessIds -ExpectedExe $mysqlExe)
    if ($portClosed -and $remainingIds.Count -eq 0) {
        Remove-PidFileIfExists -Path $mysqlPidFile
        Write-Info "MySQL is stopped (port $mysqlPort is not listening and no bundled mysqld.exe remains)."
        exit 0
    }
    if ((Get-Date) -ge $deadline) {
        Write-ErrorLine ("MySQL did not close port $mysqlPort and exit within ${waitTimeoutSeconds}s after mysqladmin shutdown.")
        Write-ErrorLine 'MySQL will NOT be force-killed. Remaining PIDs: ' + ($remainingIds -join ', ')
        exit 1
    }
    Start-Sleep -Milliseconds 500
}
