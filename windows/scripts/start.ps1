# UVLS portable/server start script.
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# Usage:
#   start.ps1                 Start MySQL and Apache (idempotent).
#   start.ps1 -MysqlOnly      Start MySQL and verify SELECT 1 as the app user only.
#   start.ps1 -ApacheOnly     Start Apache and verify http://127.0.0.1:8082/login.php only.

[CmdletBinding()]
param(
    [switch]$MysqlOnly,
    [switch]$ApacheOnly
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib.ps1')

$bundleRoot = Get-BundleRoot
$configDir = Join-Path $bundleRoot 'config'
$runtimeDir = Join-Path $bundleRoot 'runtime'
$logDir = Join-Path $runtimeDir 'logs'
$pidDir = Join-Path $runtimeDir 'pids'
$serverEnvPath = Join-Path $configDir 'server.env'
$myIniPath = Join-Path $configDir 'my.ini'
$httpdConfPath = Join-Path $configDir 'httpd.conf'
$mysqlExe = Join-Path $bundleRoot 'mysql/bin/mysqld.exe'
$mysqlClient = Join-Path $bundleRoot 'mysql/bin/mysql.exe'
$mysqlAdmin = Join-Path $bundleRoot 'mysql/bin/mysqladmin.exe'
$httpdExe = Join-Path $bundleRoot 'apache/bin/httpd.exe'

$mysqlPort = 3310
$apachePort = 8082
$mysqlServiceName = 'UVLS-MySQL'
$apacheServiceName = 'UVLS-Apache'
$mysqlLoginUrl = 'http://127.0.0.1:8082/login.php'
$waitTimeoutSeconds = 60

$mysqlLaunchLog = Join-Path $logDir 'mysql-launch.log'
$mysqlLaunchErrorLog = Join-Path $logDir 'mysql-launch.err.log'
$mysqlErrorLog = Join-Path $logDir 'mysql-error.log'
$apacheLaunchLog = Join-Path $logDir 'apache-launch.log'
$apacheLaunchErrorLog = Join-Path $logDir 'apache-launch.err.log'
$apacheErrorLog = Join-Path $logDir 'apache-error.log'
$mysqlPidFile = Join-Path $pidDir 'mysql-launch.pid'
$apachePidFile = Join-Path $pidDir 'apache-launch.pid'

$script:startedMysql = $false
$script:startedApache = $false
$script:mysqlMode = 'portable'
$script:apacheMode = 'portable'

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

function Assert-PortHasNoForeignListener {
    param(
        [int]$Port,
        [string]$ExpectedExe,
        [string]$Component
    )
    $listeners = @(Get-PortListenersSafe -Port $Port)
    foreach ($listener in $listeners) {
        if (-not (Test-ProcessPathMatches -ImagePath $listener.ImagePath -ExpectedExe $ExpectedExe)) {
            Write-ErrorLine ("Port $Port is in use by a foreign process for {0}: PID {1}, path '{2}'. Left untouched." -f $Component, $listener.ProcessId, $listener.ImagePath)
            return $false
        }
    }
    return $true
}

function Test-PortOwnedByBundle {
    param(
        [int]$Port,
        [string]$ExpectedExe
    )
    $listeners = @(Get-PortListenersSafe -Port $Port)
    if ($listeners.Count -eq 0) {
        return $false
    }
    foreach ($listener in $listeners) {
        if (-not (Test-ProcessPathMatches -ImagePath $listener.ImagePath -ExpectedExe $ExpectedExe)) {
            return $false
        }
    }
    return $true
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

function Test-AppDatabaseConnection {
    if (-not (Test-Path -LiteralPath $serverEnvPath -PathType Leaf)) {
        Write-ErrorLine "Server configuration not found: $serverEnvPath"
        return $false
    }
    if (-not (Test-Path -LiteralPath $mysqlClient -PathType Leaf)) {
        Write-ErrorLine "MySQL client not found: $mysqlClient"
        return $false
    }

    $envValues = Read-EnvFile -Path $serverEnvPath
    $dbUser = Get-EnvValue -Values $envValues -Key 'DB_USER'
    $dbPass = Get-EnvValue -Values $envValues -Key 'DB_PASS'
    if ([string]::IsNullOrWhiteSpace($dbUser)) {
        Write-ErrorLine "DB_USER is missing or empty in $serverEnvPath"
        return $false
    }

    $tempOptionFile = ''
    try {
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
            Write-ErrorLine ("Database SELECT 1 as app user '$dbUser' failed with exit code $exitCode. Output: $outputText")
            return $false
        }
        if ($outputText -ne '1') {
            Write-ErrorLine ("Database SELECT 1 as app user '$dbUser' returned unexpected output: '$outputText'")
            return $false
        }
        return $true
    } catch {
        Write-ErrorLine ("Database SELECT 1 as app user '$dbUser' failed: " + $_.Exception.Message)
        return $false
    } finally {
        Remove-TempFile -Path $tempOptionFile
    }
}

function Stop-StartedMysql {
    if (-not $script:startedMysql) {
        return
    }
    Write-Host 'Rolling back MySQL started by this invocation...'
    if ($script:mysqlMode -eq 'service') {
        try {
            Stop-Service -Name $mysqlServiceName -Force -ErrorAction Stop
            if (-not (Wait-ForServiceStatus -Name $mysqlServiceName -Status 'Stopped' -TimeoutSeconds 60)) {
                Write-Host "[WARN] MySQL service $mysqlServiceName did not reach Stopped during rollback."
            }
        } catch {
            Write-Host ("[WARN] Failed to stop MySQL service during rollback: " + $_.Exception.Message)
        }
    } else {
        $tempRootOptionFile = ''
        try {
            if (Test-Path -LiteralPath $serverEnvPath -PathType Leaf) {
                $envValues = Read-EnvFile -Path $serverEnvPath
                $rootUser = Get-EnvValue -Values $envValues -Key 'MYSQL_ROOT_USER'
                $rootPass = Get-EnvValue -Values $envValues -Key 'MYSQL_ROOT_PASS'
                if (-not [string]::IsNullOrWhiteSpace($rootUser) -and (Test-Path -LiteralPath $mysqlAdmin -PathType Leaf)) {
                    $tempRootOptionFile = New-TempClientOptionFile -User $rootUser -Password $rootPass -HostName '127.0.0.1' -Port $mysqlPort
                    $previousErrorAction = $ErrorActionPreference
                    try {
                        $ErrorActionPreference = 'Continue'
                        $null = & $mysqlAdmin "--defaults-extra-file=$tempRootOptionFile" 'shutdown' 2>&1
                    } finally {
                        $ErrorActionPreference = $previousErrorAction
                    }
                }
            }
        } catch {
            Write-Host ("[WARN] Failed to request graceful MySQL shutdown during rollback: " + $_.Exception.Message)
        } finally {
            Remove-TempFile -Path $tempRootOptionFile
        }
        if (-not (Wait-ForPortClosed -Port $mysqlPort -TimeoutSeconds 60)) {
            Write-Host "[WARN] MySQL started by this invocation is still listening on port $mysqlPort; not force-killed."
        }
    }
}

function Stop-StartedApache {
    if (-not $script:startedApache) {
        return
    }
    Write-Host 'Rolling back Apache started by this invocation...'
    if ($script:apacheMode -eq 'service') {
        try {
            Stop-Service -Name $apacheServiceName -Force -ErrorAction Stop
            if (-not (Wait-ForServiceStatus -Name $apacheServiceName -Status 'Stopped' -TimeoutSeconds 60)) {
                Write-Host "[WARN] Apache service $apacheServiceName did not reach Stopped during rollback."
            }
        } catch {
            Write-Host ("[WARN] Failed to stop Apache service during rollback: " + $_.Exception.Message)
        }
    } else {
        try {
            $targetPid = $null
            if (Test-Path -LiteralPath $apachePidFile -PathType Leaf) {
                $pidText = ([System.IO.File]::ReadAllText($apachePidFile)).Trim()
                $parsedPid = 0
                if ([int]::TryParse($pidText, [ref]$parsedPid)) {
                    $targetPid = $parsedPid
                }
            }
            if ($null -eq $targetPid) {
                $listeners = @(Get-PortListenersSafe -Port $apachePort)
                if ($listeners.Count -gt 0) {
                    $targetPid = [int]$listeners[0].ProcessId
                }
            }
            if ($null -ne $targetPid) {
                $null = Stop-BundledProcess -ProcessId $targetPid -BundleRoot $bundleRoot
            }
        } catch {
            Write-Host ("[WARN] Failed to stop Apache during rollback: " + $_.Exception.Message)
        }
    }
}

function Invoke-Rollback {
    Stop-StartedApache
    Stop-StartedMysql
}

# Require Administrator before any action (exit 2, change nothing).
try {
    $null = Assert-Admin
} catch {
    Write-ErrorLine ('Administrator privileges are required. Run start.cmd from an elevated prompt. Reason: ' + $_.Exception.Message)
    exit 2
}

Write-Info "UVLS bundle root: $bundleRoot"

if ($MysqlOnly -and $ApacheOnly) {
    Write-ErrorLine 'Usage error: -MysqlOnly and -ApacheOnly cannot be used together.'
    exit 2
}

$startMysql = -not $ApacheOnly
$startApache = -not $MysqlOnly

# Validate required configuration and executables before touching any process.
if ($startMysql) {
    $missingMysql = @()
    foreach ($required in @($myIniPath, $serverEnvPath, $mysqlExe, $mysqlClient, $mysqlAdmin)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            $missingMysql += $required
        }
    }
    if ($missingMysql.Count -gt 0) {
        Write-ErrorLine ("MySQL cannot start: missing required file(s): " + ($missingMysql -join ', ') + '. Run install.ps1 first.')
        exit 1
    }
}

if ($startApache) {
    $missingApache = @()
    foreach ($required in @($httpdConfPath, $httpdExe)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            $missingApache += $required
        }
    }
    if ($missingApache.Count -gt 0) {
        Write-ErrorLine ("Apache cannot start: missing required file(s): " + ($missingApache -join ', ') + '. Run install.ps1 first.')
        exit 1
    }
}

# Preflight both relevant ports BEFORE starting anything so a port conflict fails fast
# and leaves no newly started processes behind.
if ($startMysql) {
    if (-not (Assert-PortHasNoForeignListener -Port $mysqlPort -ExpectedExe $mysqlExe -Component 'MySQL')) {
        exit 1
    }
}
if ($startApache) {
    if (-not (Assert-PortHasNoForeignListener -Port $apachePort -ExpectedExe $httpdExe -Component 'Apache')) {
        exit 1
    }
}

# --- MySQL ---
if ($startMysql) {
    Write-Info 'Checking MySQL...'
    $mysqlService = Get-ServiceIfExists -Name $mysqlServiceName

    if ($null -ne $mysqlService) {
        $script:mysqlMode = 'service'
        if ([string]$mysqlService.Status -eq 'Running') {
            Write-Info "MySQL service $mysqlServiceName is already running."
        } elseif (Test-PortOwnedByBundle -Port $mysqlPort -ExpectedExe $mysqlExe) {
            Write-Info "MySQL is already listening on port $mysqlPort from this bundle; skipping service start."
        } else {
            Write-Info "Starting MySQL service $mysqlServiceName..."
            try {
                $script:startedMysql = $true
                Start-Service -Name $mysqlServiceName -ErrorAction Stop
                if (-not (Wait-ForServiceStatus -Name $mysqlServiceName -Status 'Running' -TimeoutSeconds $waitTimeoutSeconds)) {
                    Write-ErrorLine "MySQL service $mysqlServiceName did not reach Running within ${waitTimeoutSeconds}s."
                    Show-LogTail -Path $mysqlErrorLog
                    Invoke-Rollback
                    exit 1
                }
            } catch {
                Write-ErrorLine ("Failed to start MySQL service ${mysqlServiceName}: " + $_.Exception.Message)
                Show-LogTail -Path $mysqlErrorLog
                Invoke-Rollback
                exit 1
            }
        }
    } else {
        $script:mysqlMode = 'portable'
        if (Test-PortOwnedByBundle -Port $mysqlPort -ExpectedExe $mysqlExe) {
            Write-Info "MySQL is already listening on port $mysqlPort from this bundle."
        } else {
            Write-Info "Starting bundled MySQL..."
            try {
                $process = Start-BundledProcess -FilePath $mysqlExe -ArgumentList @("--defaults-file=$myIniPath", '--console') -LogPath $mysqlLaunchLog -ErrorLogPath $mysqlLaunchErrorLog -WorkingDirectory $bundleRoot
                $script:startedMysql = $true
                Write-Utf8NoBom -Path $mysqlPidFile -Content ([string]$process.Id + "`r`n")
            } catch {
                Write-ErrorLine ("Failed to start bundled MySQL: " + $_.Exception.Message)
                Show-LogTail -Path $mysqlLaunchErrorLog
                Show-LogTail -Path $mysqlErrorLog
                Invoke-Rollback
                exit 1
            }
        }
    }

    if (-not (Wait-ForTcpPort -HostName '127.0.0.1' -Port $mysqlPort -TimeoutSeconds $waitTimeoutSeconds)) {
        Write-ErrorLine ("MySQL did not start listening on 127.0.0.1:$mysqlPort within ${waitTimeoutSeconds}s.")
        Show-LogTail -Path $mysqlErrorLog
        Show-LogTail -Path $mysqlLaunchErrorLog
        Invoke-Rollback
        exit 1
    }
    Write-Info "MySQL is listening on 127.0.0.1:$mysqlPort."

    Write-Info 'Verifying database access with SELECT 1 as the app user...'
    if (-not (Test-AppDatabaseConnection)) {
        Show-LogTail -Path $mysqlErrorLog
        Show-LogTail -Path $mysqlLaunchErrorLog
        Invoke-Rollback
        exit 1
    }
    Write-Info 'Database SELECT 1 check passed.'
}

# --- Apache ---
if ($startApache) {
    Write-Info 'Checking Apache...'
    $apacheService = Get-ServiceIfExists -Name $apacheServiceName

    if ($null -ne $apacheService) {
        $script:apacheMode = 'service'
        if ([string]$apacheService.Status -eq 'Running') {
            Write-Info "Apache service $apacheServiceName is already running."
        } elseif (Test-PortOwnedByBundle -Port $apachePort -ExpectedExe $httpdExe) {
            Write-Info "Apache is already listening on port $apachePort from this bundle; skipping service start."
        } else {
            Write-Info "Starting Apache service $apacheServiceName..."
            try {
                $script:startedApache = $true
                Start-Service -Name $apacheServiceName -ErrorAction Stop
                if (-not (Wait-ForServiceStatus -Name $apacheServiceName -Status 'Running' -TimeoutSeconds $waitTimeoutSeconds)) {
                    Write-ErrorLine "Apache service $apacheServiceName did not reach Running within ${waitTimeoutSeconds}s."
                    Show-LogTail -Path $apacheErrorLog
                    Invoke-Rollback
                    exit 1
                }
            } catch {
                Write-ErrorLine ("Failed to start Apache service ${apacheServiceName}: " + $_.Exception.Message)
                Show-LogTail -Path $apacheErrorLog
                Invoke-Rollback
                exit 1
            }
        }
    } else {
        $script:apacheMode = 'portable'
        if (Test-PortOwnedByBundle -Port $apachePort -ExpectedExe $httpdExe) {
            Write-Info "Apache is already listening on port $apachePort from this bundle."
        } else {
            Write-Info "Starting bundled Apache..."
            try {
                $process = Start-BundledProcess -FilePath $httpdExe -ArgumentList @('-f', $httpdConfPath) -LogPath $apacheLaunchLog -ErrorLogPath $apacheLaunchErrorLog -WorkingDirectory $bundleRoot
                $script:startedApache = $true
                Write-Utf8NoBom -Path $apachePidFile -Content ([string]$process.Id + "`r`n")
            } catch {
                Write-ErrorLine ("Failed to start bundled Apache: " + $_.Exception.Message)
                Show-LogTail -Path $apacheLaunchErrorLog
                Show-LogTail -Path $apacheErrorLog
                Invoke-Rollback
                exit 1
            }
        }
    }

    Write-Info "Waiting for $mysqlLoginUrl to return HTTP 200..."
    if (-not (Wait-ForHttp -Url $mysqlLoginUrl -TimeoutSeconds $waitTimeoutSeconds -ExpectedStatusCode @(200))) {
        Write-ErrorLine ("Apache did not serve $mysqlLoginUrl with HTTP 200 within ${waitTimeoutSeconds}s.")
        Show-LogTail -Path $apacheErrorLog
        Show-LogTail -Path $apacheLaunchErrorLog
        Invoke-Rollback
        exit 1
    }
    Write-Info "Apache is serving $mysqlLoginUrl with HTTP 200."
}

Write-Info 'UVLS start completed successfully.'
exit 0
