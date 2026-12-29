# UVLS restore script.
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# Usage:
#   restore-backup.ps1 -BackupPath <dir> -Force [-NoStart]
# Restores ua1-1.sql, app/uploads and app/gauge_configs from a backup created by backup.ps1.
# Configuration files (config/server.env, config/my.ini, config/httpd.conf, php/php.ini)
# are NOT overwritten; the backup keeps them under reference/ only.
# Exit codes: 0 success; 1 failure; 2 usage error (for example missing -Force).

[CmdletBinding()]
param(
    [string]$BackupPath = '',
    [switch]$Force,
    [switch]$NoStart
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib.ps1')

$bundleRoot = Get-BundleRoot
$configDir = Join-Path $bundleRoot 'config'
$runtimeDir = Join-Path $bundleRoot 'runtime'
$runtimeTempDir = Join-Path $runtimeDir 'temp'
$appDir = Join-Path $bundleRoot 'app'
$uploadsDir = Join-Path $appDir 'uploads'
$gaugeConfigsDir = Join-Path $appDir 'gauge_configs'
$serverEnvPath = Join-Path $configDir 'server.env'
$mysqlClient = Join-Path $bundleRoot 'mysql/bin/mysql.exe'
$startScript = Join-Path $PSScriptRoot 'start.ps1'
$stopScript = Join-Path $PSScriptRoot 'stop.ps1'
$backupScript = Join-Path $PSScriptRoot 'backup.ps1'

$mysqlPort = 3310
$dbName = 'ua1-1'
$dumpFileName = 'ua1-1.sql'
$requiredTables = @('login', 'logsheet', 'sheetsatu', 'sheetsatu_ignore')

function Write-ErrorLine {
    param([string]$Message)
    [Console]::Error.WriteLine('[ERROR] ' + $Message)
}

function Write-WarnLine {
    param([string]$Message)
    Write-Host ('[WARN] ' + $Message)
}

function Write-Info {
    param([string]$Message)
    Write-Host $Message
}

function Get-Sha256Hex {
    param([string]$Path)
    $hash = Get-FileHash -LiteralPath $Path -Algorithm SHA256 -ErrorAction Stop
    return $hash.Hash.ToLowerInvariant()
}

function Get-JsonPropertyValue {
    param(
        $Object,
        [string]$Name
    )
    if ($null -eq $Object) {
        return $null
    }
    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property) {
        return $null
    }
    return $property.Value
}

function Invoke-MySqlQuery {
    param(
        [string]$Exe,
        [string]$OptionFile,
        [string]$Sql,
        [string]$Database = ''
    )
    $stderrFile = Join-Path ([System.IO.Path]::GetTempPath()) ('uvls-mysql-err-' + [System.Guid]::NewGuid().ToString('N') + '.log')
    try {
        $previous = $ErrorActionPreference
        $rawLines = @()
        $exitCode = 1
        try {
            $ErrorActionPreference = 'Continue'
            $arguments = @("--defaults-extra-file=$OptionFile", '-N', '-B')
            if (-not [string]::IsNullOrEmpty($Database)) {
                $arguments += @('-D', $Database)
            }
            $arguments += @('-e', $Sql)
            $rawLines = @(& $Exe @arguments 2> $stderrFile)
            $exitCode = $LASTEXITCODE
        } finally {
            $ErrorActionPreference = $previous
        }
        $lines = @()
        foreach ($line in $rawLines) {
            $lines += [string]$line
        }
        $stderrText = ''
        if (Test-Path -LiteralPath $stderrFile -PathType Leaf) {
            $stderrText = ([System.IO.File]::ReadAllText($stderrFile)).Trim()
        }
        if ($null -eq $exitCode) {
            $exitCode = 1
        }
        return [pscustomobject]@{
            ExitCode = [int]$exitCode
            Lines    = $lines
            Text     = ($lines -join "`n")
            Error    = $stderrText
        }
    } finally {
        if (Test-Path -LiteralPath $stderrFile -PathType Leaf) {
            Remove-Item -LiteralPath $stderrFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function Get-TableRowCount {
    param(
        [string]$Exe,
        [string]$OptionFile,
        [string]$Table,
        [string]$Database = ''
    )
    $result = Invoke-MySqlQuery -Exe $Exe -OptionFile $OptionFile -Database $Database -Sql ('SELECT COUNT(*) FROM ' + $Table)
    if ($result.ExitCode -ne 0) {
        return [pscustomobject]@{
            Ok    = $false
            Count = [int64]0
            Error = ("mysql.exe exited with code " + $result.ExitCode + ": " + $result.Error)
        }
    }
    $first = ''
    if ($result.Lines.Count -gt 0) {
        $first = ([string]$result.Lines[0]).Trim()
    }
    $parsed = [int64]0
    if (-not [int64]::TryParse($first, [ref]$parsed)) {
        return [pscustomobject]@{
            Ok    = $false
            Count = [int64]0
            Error = ("unexpected row count output for " + $Table + ": '" + $first + "'")
        }
    }
    return [pscustomobject]@{
        Ok    = $true
        Count = $parsed
        Error = ''
    }
}

function Invoke-MySqlImport {
    param(
        [string]$Exe,
        [string]$OptionFile,
        [string]$Database,
        [string]$SqlFile,
        [string]$TempDir
    )
    if (-not (Test-Path -LiteralPath $TempDir -PathType Container)) {
        New-Item -ItemType Directory -Path $TempDir -Force | Out-Null
    }
    $id = [System.Guid]::NewGuid().ToString('N')
    $stdoutFile = Join-Path $TempDir ('mysql-import-' + $id + '.out.log')
    $stderrFile = Join-Path $TempDir ('mysql-import-' + $id + '.err.log')
    try {
        $optionArg = Format-WindowsArgument -Argument ("--defaults-extra-file=" + $OptionFile)
        $argumentList = @($optionArg, '--default-character-set=utf8mb4', (Format-WindowsArgument -Argument $Database))
        $process = Start-Process -FilePath $Exe -ArgumentList $argumentList -RedirectStandardInput $SqlFile -RedirectStandardOutput $stdoutFile -RedirectStandardError $stderrFile -NoNewWindow -Wait -PassThru
        $exitCode = 1
        if ($null -ne $process.ExitCode) {
            $exitCode = [int]$process.ExitCode
        }
        $stdoutText = ''
        if (Test-Path -LiteralPath $stdoutFile -PathType Leaf) {
            $stdoutText = ([System.IO.File]::ReadAllText($stdoutFile)).Trim()
        }
        $stderrText = ''
        if (Test-Path -LiteralPath $stderrFile -PathType Leaf) {
            $stderrText = ([System.IO.File]::ReadAllText($stderrFile)).Trim()
        }
        return [pscustomobject]@{
            ExitCode = $exitCode
            Output   = $stdoutText
            Error    = $stderrText
        }
    } finally {
        if (Test-Path -LiteralPath $stdoutFile -PathType Leaf) {
            Remove-Item -LiteralPath $stdoutFile -Force -ErrorAction SilentlyContinue
        }
        if (Test-Path -LiteralPath $stderrFile -PathType Leaf) {
            Remove-Item -LiteralPath $stderrFile -Force -ErrorAction SilentlyContinue
        }
    }
}

function Replace-DirectoryContents {
    param(
        [string]$SourceDir,
        [string]$DestinationDir
    )
    if (-not (Test-Path -LiteralPath $SourceDir -PathType Container)) {
        throw ("Source directory not found: " + $SourceDir)
    }
    if (-not (Test-Path -LiteralPath $DestinationDir -PathType Container)) {
        New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null
    }
    foreach ($item in @(Get-ChildItem -LiteralPath $DestinationDir -Force)) {
        Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
    }
    foreach ($item in @(Get-ChildItem -LiteralPath $SourceDir -Force)) {
        Copy-Item -LiteralPath $item.FullName -Destination $DestinationDir -Recurse -Force -ErrorAction Stop
    }
}

function Invoke-ChildScript {
    param(
        [string]$ScriptPath,
        [hashtable]$Parameters = @{}
    )
    if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
        $missingMessage = ("Script not found: " + $ScriptPath)
        return [pscustomobject]@{ ExitCode = 1; Lines = @($missingMessage); Text = $missingMessage }
    }
    $previous = $ErrorActionPreference
    $rawLines = @()
    $exitCode = 1
    try {
        $ErrorActionPreference = 'Continue'
        $global:LASTEXITCODE = 0
        $rawLines = @(& $ScriptPath @Parameters 2>&1)
        $exitCode = $LASTEXITCODE
    } catch {
        $rawLines += [string]$_.Exception.Message
        $exitCode = 1
    } finally {
        $ErrorActionPreference = $previous
    }
    $lines = @()
    foreach ($line in $rawLines) {
        $lines += [string]$line
    }
    if ($null -eq $exitCode) {
        $exitCode = 1
    }
    return [pscustomobject]@{
        ExitCode = [int]$exitCode
        Lines    = $lines
        Text     = ($lines -join "`n")
    }
}

# --- 1. Usage validation ---
if (-not $Force) {
    Write-ErrorLine 'Restore requires -Force. Usage: restore-backup.ps1 -BackupPath <dir> -Force [-NoStart]'
    exit 2
}
if ([string]::IsNullOrWhiteSpace($BackupPath)) {
    Write-ErrorLine 'Usage error: -BackupPath <dir> is required. Usage: restore-backup.ps1 -BackupPath <dir> -Force [-NoStart]'
    exit 2
}

Write-Info "UVLS bundle root: $bundleRoot"

$resolvedBackup = $null
try {
    $resolvedBackup = Resolve-Path -LiteralPath $BackupPath -ErrorAction Stop
} catch {
    Write-ErrorLine ("Backup path not found: " + $BackupPath)
    exit 2
}
$backupFullPath = $resolvedBackup.ProviderPath
if (-not (Test-Path -LiteralPath $backupFullPath -PathType Container)) {
    Write-ErrorLine ("Backup path is not a directory: " + $backupFullPath)
    exit 2
}
$manifestPath = Join-Path $backupFullPath 'manifest.json'
if (-not (Test-Path -LiteralPath $manifestPath -PathType Leaf)) {
    Write-ErrorLine ("Backup manifest not found: " + $manifestPath)
    exit 1
}

# --- 2. Validate manifest and every file hash BEFORE touching any data ---
Write-Info ("Validating backup manifest and file hashes: " + $manifestPath)
$manifest = $null
try {
    $manifestText = [System.IO.File]::ReadAllText($manifestPath, [System.Text.Encoding]::UTF8)
    $manifest = $manifestText | ConvertFrom-Json
} catch {
    Write-ErrorLine ("Failed to parse backup manifest '" + $manifestPath + "': " + $_.Exception.Message)
    exit 1
}
if ($null -eq $manifest) {
    Write-ErrorLine ("Backup manifest is empty: " + $manifestPath)
    exit 1
}

$validationFailures = @()
$files = @()
$filesProperty = $manifest.PSObject.Properties['files']
if ($null -ne $filesProperty -and $null -ne $filesProperty.Value) {
    $files = @($filesProperty.Value)
}
if ($files.Count -eq 0) {
    $validationFailures += 'manifest.json lists no files'
}

$dumpListed = $false
$backupFullNormalized = [System.IO.Path]::GetFullPath($backupFullPath)
foreach ($entry in $files) {
    $relative = [string](Get-JsonPropertyValue -Object $entry -Name 'path')
    if ([string]::IsNullOrWhiteSpace($relative)) {
        $validationFailures += 'manifest contains a file entry with an empty path'
        continue
    }
    $normalizedRelative = $relative.Replace('\', '/')
    if ([System.IO.Path]::IsPathRooted($normalizedRelative) -or $normalizedRelative -match '(^|/)\.\.(/|$)') {
        $validationFailures += ("invalid manifest path (not relative to backup): " + $relative)
        continue
    }
    if ($normalizedRelative -eq $dumpFileName) {
        $dumpListed = $true
    }
    $candidate = Join-Path $backupFullNormalized ($normalizedRelative.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
    $candidateFull = [System.IO.Path]::GetFullPath($candidate)
    $expectedPrefix = $backupFullNormalized.TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    if (-not $candidateFull.StartsWith($expectedPrefix, [System.StringComparison]::OrdinalIgnoreCase)) {
        $validationFailures += ("invalid manifest path (escapes backup directory): " + $relative)
        continue
    }
    if (-not (Test-Path -LiteralPath $candidateFull -PathType Leaf)) {
        $validationFailures += ("missing file listed in manifest: " + $relative)
        continue
    }
    $expectedSize = Get-JsonPropertyValue -Object $entry -Name 'size'
    $actualSize = (Get-Item -LiteralPath $candidateFull).Length
    if ($null -eq $expectedSize -or [int64]$expectedSize -ne [int64]$actualSize) {
        $validationFailures += ("size mismatch for " + $relative + ": manifest=" + [string]$expectedSize + " actual=" + [string]$actualSize)
        continue
    }
    $expectedSha = [string](Get-JsonPropertyValue -Object $entry -Name 'sha256')
    $actualSha = Get-Sha256Hex -Path $candidateFull
    if ([string]::IsNullOrWhiteSpace($expectedSha) -or -not $actualSha.Equals($expectedSha, [System.StringComparison]::OrdinalIgnoreCase)) {
        $validationFailures += ("sha256 mismatch for " + $relative + ": manifest=" + $expectedSha + " actual=" + $actualSha)
    }
}
if (-not $dumpListed) {
    $validationFailures += ("manifest.json does not list " + $dumpFileName)
}

$backupUploads = Join-Path $backupFullNormalized 'uploads'
$backupGaugeConfigs = Join-Path $backupFullNormalized 'gauge_configs'
if (-not (Test-Path -LiteralPath $backupUploads -PathType Container)) {
    $validationFailures += 'backup is missing the uploads/ directory'
}
if (-not (Test-Path -LiteralPath $backupGaugeConfigs -PathType Container)) {
    $validationFailures += 'backup is missing the gauge_configs/ directory'
}

$manifestRowCounts = Get-JsonPropertyValue -Object $manifest -Name 'row_counts'
if ($null -eq $manifestRowCounts) {
    $validationFailures += 'manifest.json is missing row_counts'
} else {
    foreach ($table in $requiredTables) {
        $expectedValue = Get-JsonPropertyValue -Object $manifestRowCounts -Name $table
        if ($null -eq $expectedValue) {
            $validationFailures += ("manifest.json row_counts is missing '" + $table + "'")
        } else {
            $dummy = [int64]0
            if (-not [int64]::TryParse([string]$expectedValue, [ref]$dummy)) {
                $validationFailures += ("manifest.json row_counts." + $table + " is not an integer: '" + [string]$expectedValue + "'")
            }
        }
    }
}

if ($validationFailures.Count -gt 0) {
    foreach ($failure in $validationFailures) {
        Write-ErrorLine ("Backup validation failed: " + $failure)
    }
    Write-ErrorLine 'Aborting restore. No database or file changes were made.'
    exit 1
}
Write-Info ("Manifest verified: " + $files.Count + " file(s) match size and SHA-256.")

# --- 3. Validate current environment ---
if (-not (Test-Path -LiteralPath $serverEnvPath -PathType Leaf)) {
    Write-ErrorLine ("Server configuration not found: " + $serverEnvPath)
    exit 1
}
if (-not (Test-Path -LiteralPath $mysqlClient -PathType Leaf)) {
    Write-ErrorLine ("MySQL client not found: " + $mysqlClient)
    exit 1
}
foreach ($requiredScript in @($backupScript, $stopScript, $startScript)) {
    if (-not (Test-Path -LiteralPath $requiredScript -PathType Leaf)) {
        Write-ErrorLine ("Required script not found: " + $requiredScript)
        exit 1
    }
}

$envValues = Read-EnvFile -Path $serverEnvPath
$rootUser = Get-EnvValue -Values $envValues -Key 'MYSQL_ROOT_USER'
$rootPass = Get-EnvValue -Values $envValues -Key 'MYSQL_ROOT_PASS'
if ([string]::IsNullOrWhiteSpace($rootUser)) {
    Write-ErrorLine ("MYSQL_ROOT_USER is missing or empty in " + $serverEnvPath)
    exit 1
}
if (-not $envValues.Contains('MYSQL_ROOT_PASS')) {
    Write-ErrorLine ("MYSQL_ROOT_PASS is missing in " + $serverEnvPath)
    exit 1
}

# --- 4. Pre-restore backup (required before touching any data) ---
Write-Info 'Taking a pre-restore backup...'
$preRestoreResult = Invoke-ChildScript -ScriptPath $backupScript
if ($preRestoreResult.ExitCode -ne 0) {
    Write-ErrorLine ("Pre-restore backup failed with exit code " + $preRestoreResult.ExitCode + ". Aborting restore before any data is changed.")
    foreach ($line in $preRestoreResult.Lines) {
        Write-ErrorLine $line
    }
    exit 1
}
$preRestoreBackup = ''
foreach ($line in $preRestoreResult.Lines) {
    if ($line -match '^BACKUP_DIR=(.+)$') {
        $preRestoreBackup = $matches[1].Trim()
    }
}
if ([string]::IsNullOrWhiteSpace($preRestoreBackup)) {
    Write-ErrorLine 'Pre-restore backup succeeded but its path could not be determined from backup.ps1 output. Aborting restore before any data is changed.'
    exit 1
}
Write-Info ("Pre-restore backup: " + $preRestoreBackup)

# --- 5. Stop server, start MySQL only ---
Write-Info 'Stopping server...'
$stopResult = Invoke-ChildScript -ScriptPath $stopScript
if ($stopResult.ExitCode -ne 0) {
    Write-ErrorLine ("stop.ps1 failed with exit code " + $stopResult.ExitCode + ". Aborting restore before any data is changed.")
    foreach ($line in $stopResult.Lines) {
        Write-ErrorLine $line
    }
    exit 1
}

Write-Info 'Starting MySQL only...'
$mysqlStartResult = Invoke-ChildScript -ScriptPath $startScript -Parameters @{ MysqlOnly = $true }
if ($mysqlStartResult.ExitCode -ne 0) {
    Write-ErrorLine ("start.ps1 -MysqlOnly failed with exit code " + $mysqlStartResult.ExitCode + ". Aborting restore before any data is changed.")
    foreach ($line in $mysqlStartResult.Lines) {
        Write-ErrorLine $line
    }
    exit 1
}

# --- 6. Drop/recreate ua1-1, import dump, replace files, verify row counts ---
$tempRootOptionFile = ''
try {
    $tempRootOptionFile = New-TempClientOptionFile -User $rootUser -Password $rootPass -HostName '127.0.0.1' -Port $mysqlPort

    Write-Info ("Dropping and recreating database " + $dbName + "...")
    $recreateSql = 'DROP DATABASE IF EXISTS `' + $dbName + '`; CREATE DATABASE `' + $dbName + '` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;'
    $recreateResult = Invoke-MySqlQuery -Exe $mysqlClient -OptionFile $tempRootOptionFile -Sql $recreateSql
    if ($recreateResult.ExitCode -ne 0) {
        Write-ErrorLine ("Failed to drop/recreate database " + $dbName + ": " + $recreateResult.Error)
        Write-ErrorLine ("Pre-restore backup is available at: " + $preRestoreBackup)
        exit 1
    }

    $dumpFullPath = Join-Path $backupFullNormalized $dumpFileName
    Write-Info ("Importing " + $dumpFullPath + " into database " + $dbName + "...")
    $importResult = Invoke-MySqlImport -Exe $mysqlClient -OptionFile $tempRootOptionFile -Database $dbName -SqlFile $dumpFullPath -TempDir $runtimeTempDir
    if ($importResult.ExitCode -ne 0) {
        Write-ErrorLine ("Import failed with exit code " + $importResult.ExitCode + ". " + $importResult.Error)
        Write-ErrorLine ("Pre-restore backup is available at: " + $preRestoreBackup)
        exit 1
    }

    Write-Info 'Replacing app/uploads contents from backup...'
    Replace-DirectoryContents -SourceDir $backupUploads -DestinationDir $uploadsDir
    Write-Info 'Replacing app/gauge_configs contents from backup...'
    Replace-DirectoryContents -SourceDir $backupGaugeConfigs -DestinationDir $gaugeConfigsDir

    Write-Info 'Verifying row counts against manifest...'
    $countMismatches = @()
    foreach ($table in $requiredTables) {
        $expected = [int64](Get-JsonPropertyValue -Object $manifestRowCounts -Name $table)
        $countResult = Get-TableRowCount -Exe $mysqlClient -OptionFile $tempRootOptionFile -Database $dbName -Table $table
        if (-not $countResult.Ok) {
            $countMismatches += ("failed to count " + $table + ": " + $countResult.Error)
            continue
        }
        Write-Info ("  " + $table + ": " + $countResult.Count + " (expected " + $expected + ")")
        if ([int64]$countResult.Count -ne $expected) {
            $countMismatches += ($table + " expected " + $expected + ", actual " + $countResult.Count)
        }
    }
    if ($countMismatches.Count -gt 0) {
        foreach ($mismatch in $countMismatches) {
            Write-ErrorLine ("Row count verification failed: " + $mismatch)
        }
        Write-ErrorLine ("Pre-restore backup is available at: " + $preRestoreBackup)
        exit 1
    }
    Write-Info 'Row counts match the backup manifest.'
} catch {
    Write-ErrorLine ("Restore failed: " + $_.Exception.Message)
    Write-ErrorLine ("Pre-restore backup is available at: " + $preRestoreBackup)
    exit 1
} finally {
    try {
        Remove-TempFile -Path $tempRootOptionFile
    } catch {
        [Console]::Error.WriteLine('[WARN] Failed to remove temporary MySQL option file: ' + $_.Exception.Message)
    }
}

# --- 7. Start the server unless -NoStart ---
if (-not $NoStart) {
    Write-Info 'Starting server...'
    $startAllResult = Invoke-ChildScript -ScriptPath $startScript
    if ($startAllResult.ExitCode -ne 0) {
        Write-ErrorLine ("start.ps1 failed with exit code " + $startAllResult.ExitCode + " after restore. Restored data is in place. Pre-restore backup: " + $preRestoreBackup)
        foreach ($line in $startAllResult.Lines) {
            Write-ErrorLine $line
        }
        exit 1
    }
} else {
    Write-Info 'Skipping server start (-NoStart).'
}

Write-Info ("Restore completed from: " + $backupFullNormalized)
Write-Info ("Pre-restore backup: " + $preRestoreBackup)
Write-Info 'Configuration files (config/server.env, config/my.ini, config/httpd.conf, php/php.ini) were NOT overwritten; reference copies in the backup are under reference/.'
Write-Info 'UVLS restore completed successfully.'
exit 0
