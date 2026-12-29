# UVLS data migration script (from the existing .243 server into this Windows bundle).
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# Usage:
#   migrate-data.ps1 -DbDumpPath <sql> -UploadsPath <dir> [-GaugeConfigsPath <dir>]
#                     [-EdgeApiKey <key>] -Force [-SkipBackup] [-NoStart] [-AllowMissingImages]
# Exit codes: 0 success; 1 failure; 2 usage/input error (for example missing -Force).

[CmdletBinding()]
param(
    [string]$DbDumpPath = '',
    [string]$UploadsPath = '',
    [string]$GaugeConfigsPath = '',
    [string]$EdgeApiKey = '',
    [switch]$Force,
    [switch]$SkipBackup,
    [switch]$NoStart,
    [switch]$AllowMissingImages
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

function Resolve-UploadImagePath {
    param(
        [string]$UploadsDir,
        [string]$ImagePath
    )
    if ([string]::IsNullOrWhiteSpace($ImagePath)) {
        return $null
    }
    $normalized = $ImagePath.Replace('\', '/').Trim()
    while ($normalized.StartsWith('./')) {
        $normalized = $normalized.Substring(2)
    }
    if ($normalized.StartsWith('uploads/')) {
        $normalized = $normalized.Substring(8)
    }
    $normalized = $normalized.TrimStart('/')
    if ($normalized.Length -eq 0) {
        return $null
    }
    if ($normalized -match '(^|/)\.\.(/|$)') {
        return $null
    }
    $relative = $normalized.Replace('/', [System.IO.Path]::DirectorySeparatorChar)
    return (Join-Path $UploadsDir $relative)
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

function Update-EnvFileValue {
    param(
        [string]$Path,
        [string]$Key,
        [string]$Value
    )
    $content = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if ($content.Length -gt 0 -and $content[0] -eq [char]0xFEFF) {
        $content = $content.Substring(1)
    }
    $newline = "`n"
    if ($content.Contains("`r`n")) {
        $newline = "`r`n"
    }
    $hadTrailingNewline = $content.EndsWith("`n") -or $content.EndsWith("`r")
    $lines = @()
    if ($content.Length -gt 0) {
        $lines = @($content -split "\r\n|\n|\r")
        if ($hadTrailingNewline -and $lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq '') {
            if ($lines.Count -eq 1) {
                $lines = @()
            } else {
                $lines = @($lines[0..($lines.Count - 2)])
            }
        }
    }
    $pattern = '^\s*' + [regex]::Escape($Key) + '\s*='
    $replaced = $false
    $newLines = @()
    foreach ($line in $lines) {
        if (-not $replaced -and $line -match $pattern) {
            $newLines += ($Key + '=' + $Value)
            $replaced = $true
        } else {
            $newLines += $line
        }
    }
    if (-not $replaced) {
        $newLines += ($Key + '=' + $Value)
    }
    $newContent = ($newLines -join $newline) + $newline
    $tmpPath = $Path + '.tmp-' + [System.Guid]::NewGuid().ToString('N')
    try {
        Write-Utf8NoBom -Path $tmpPath -Content $newContent
        Move-Item -LiteralPath $tmpPath -Destination $Path -Force -ErrorAction Stop
    } finally {
        if (Test-Path -LiteralPath $tmpPath) {
            Remove-Item -LiteralPath $tmpPath -Force -ErrorAction SilentlyContinue
        }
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

# --- 1. -Force is required before any input is touched ---
if (-not $Force) {
    Write-ErrorLine 'Migration requires -Force. Usage: migrate-data.ps1 -DbDumpPath <sql> -UploadsPath <dir> [-GaugeConfigsPath <dir>] [-EdgeApiKey <key>] -Force [-SkipBackup] [-NoStart] [-AllowMissingImages]'
    exit 2
}

# --- 2. Validate inputs ---
if ([string]::IsNullOrWhiteSpace($DbDumpPath)) {
    Write-ErrorLine 'Usage error: -DbDumpPath <sql> is required.'
    exit 2
}
if ([string]::IsNullOrWhiteSpace($UploadsPath)) {
    Write-ErrorLine 'Usage error: -UploadsPath <dir> is required.'
    exit 2
}
if ($EdgeApiKey.Contains("`r") -or $EdgeApiKey.Contains("`n") -or $EdgeApiKey.Contains([char]0)) {
    Write-ErrorLine 'Usage error: -EdgeApiKey must not contain line breaks or null characters.'
    exit 2
}

Write-Info "UVLS bundle root: $bundleRoot"

try {
    $resolvedDump = Resolve-Path -LiteralPath $DbDumpPath -ErrorAction Stop
} catch {
    Write-ErrorLine ("Database dump not found: " + $DbDumpPath)
    exit 2
}
$dumpFullPath = $resolvedDump.ProviderPath
if (-not (Test-Path -LiteralPath $dumpFullPath -PathType Leaf)) {
    Write-ErrorLine ("Database dump is not a file: " + $dumpFullPath)
    exit 2
}

try {
    $resolvedUploads = Resolve-Path -LiteralPath $UploadsPath -ErrorAction Stop
} catch {
    Write-ErrorLine ("Uploads directory not found: " + $UploadsPath)
    exit 2
}
$uploadsFullPath = $resolvedUploads.ProviderPath
if (-not (Test-Path -LiteralPath $uploadsFullPath -PathType Container)) {
    Write-ErrorLine ("Uploads path is not a directory: " + $uploadsFullPath)
    exit 2
}

$gaugeConfigsFullPath = ''
$replaceGaugeConfigs = $false
if (-not [string]::IsNullOrWhiteSpace($GaugeConfigsPath)) {
    try {
        $resolvedGaugeConfigs = Resolve-Path -LiteralPath $GaugeConfigsPath -ErrorAction Stop
    } catch {
        Write-ErrorLine ("Gauge configs directory not found: " + $GaugeConfigsPath)
        exit 2
    }
    $gaugeConfigsFullPath = $resolvedGaugeConfigs.ProviderPath
    if (-not (Test-Path -LiteralPath $gaugeConfigsFullPath -PathType Container)) {
        Write-ErrorLine ("Gauge configs path is not a directory: " + $gaugeConfigsFullPath)
        exit 2
    }
    $replaceGaugeConfigs = $true
}

# --- 3. Validate the bundle environment ---
if (-not (Test-Path -LiteralPath $serverEnvPath -PathType Leaf)) {
    Write-ErrorLine ("Server configuration not found: " + $serverEnvPath + '. Run install.ps1 first.')
    exit 1
}
if (-not (Test-Path -LiteralPath $mysqlClient -PathType Leaf)) {
    Write-ErrorLine ("MySQL client not found: " + $mysqlClient)
    exit 1
}
$requiredScripts = @($stopScript, $startScript)
if (-not $SkipBackup) {
    $requiredScripts += $backupScript
}
foreach ($requiredScript in $requiredScripts) {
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

Write-Info ("Migration dump: " + $dumpFullPath)
Write-Info ("Uploads source: " + $uploadsFullPath)
if ($replaceGaugeConfigs) {
    Write-Info ("Gauge configs source: " + $gaugeConfigsFullPath)
} else {
    Write-Info 'Gauge configs source: (not provided; app/gauge_configs is left unchanged)'
}

# --- 4. Stop the server if needed ---
Write-Info 'Stopping server...'
$stopResult = Invoke-ChildScript -ScriptPath $stopScript
if ($stopResult.ExitCode -ne 0) {
    Write-ErrorLine ("stop.ps1 failed with exit code " + $stopResult.ExitCode + ". Aborting migration before any data is changed.")
    foreach ($line in $stopResult.Lines) {
        Write-ErrorLine $line
    }
    exit 1
}

# --- 5. Start MySQL only ---
Write-Info 'Starting MySQL only...'
$mysqlStartResult = Invoke-ChildScript -ScriptPath $startScript -Parameters @{ MysqlOnly = $true }
if ($mysqlStartResult.ExitCode -ne 0) {
    Write-ErrorLine ("start.ps1 -MysqlOnly failed with exit code " + $mysqlStartResult.ExitCode + ". Aborting migration before any data is changed.")
    foreach ($line in $mysqlStartResult.Lines) {
        Write-ErrorLine $line
    }
    exit 1
}

# --- 6. Baseline backup unless -SkipBackup ---
$baselineBackup = ''
if ($SkipBackup) {
    Write-WarnLine 'Skipping the pre-migration backup (-SkipBackup was specified).'
} else {
    Write-Info 'Taking a pre-migration backup...'
    $backupResult = Invoke-ChildScript -ScriptPath $backupScript
    if ($backupResult.ExitCode -ne 0) {
        Write-ErrorLine ("Pre-migration backup failed with exit code " + $backupResult.ExitCode + ". Aborting migration before any data is changed.")
        foreach ($line in $backupResult.Lines) {
            Write-ErrorLine $line
        }
        exit 1
    }
    foreach ($line in $backupResult.Lines) {
        if ($line -match '^BACKUP_DIR=(.+)$') {
            $baselineBackup = $matches[1].Trim()
        }
    }
    if ([string]::IsNullOrWhiteSpace($baselineBackup)) {
        Write-ErrorLine 'Pre-migration backup succeeded but its path could not be determined from backup.ps1 output. Aborting migration before any data is changed.'
        exit 1
    }
    Write-Info ("Pre-migration backup: " + $baselineBackup)
}

# --- 7. Drop/recreate ua1-1, import the dump, ensure image_path column, replace files, verify ---
$tempRootOptionFile = ''
try {
    $tempRootOptionFile = New-TempClientOptionFile -User $rootUser -Password $rootPass -HostName '127.0.0.1' -Port $mysqlPort

    Write-Info ("Dropping and recreating database " + $dbName + "...")
    $recreateSql = 'DROP DATABASE IF EXISTS `' + $dbName + '`; CREATE DATABASE `' + $dbName + '` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;'
    $recreateResult = Invoke-MySqlQuery -Exe $mysqlClient -OptionFile $tempRootOptionFile -Sql $recreateSql
    if ($recreateResult.ExitCode -ne 0) {
        Write-ErrorLine ("Failed to drop/recreate database " + $dbName + ": " + $recreateResult.Error)
        if ($baselineBackup.Length -gt 0) {
            Write-ErrorLine ("Pre-migration backup is available at: " + $baselineBackup)
        }
        exit 1
    }

    Write-Info ("Importing " + $dumpFullPath + " into database " + $dbName + "...")
    $importResult = Invoke-MySqlImport -Exe $mysqlClient -OptionFile $tempRootOptionFile -Database $dbName -SqlFile $dumpFullPath -TempDir $runtimeTempDir
    if ($importResult.ExitCode -ne 0) {
        Write-ErrorLine ("Import failed with exit code " + $importResult.ExitCode + ". " + $importResult.Error)
        if ($baselineBackup.Length -gt 0) {
            Write-ErrorLine ("Pre-migration backup is available at: " + $baselineBackup)
        }
        exit 1
    }

    # Check INFORMATION_SCHEMA.COLUMNS first, then add image_path only if it is missing.
    Write-Info 'Checking for column sheetsatu.image_path...'
    $columnSql = "SELECT COUNT(*) FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = '" + $dbName + "' AND TABLE_NAME = 'sheetsatu' AND COLUMN_NAME = 'image_path'"
    $columnResult = Invoke-MySqlQuery -Exe $mysqlClient -OptionFile $tempRootOptionFile -Sql $columnSql
    if ($columnResult.ExitCode -ne 0) {
        Write-ErrorLine ("Failed to check INFORMATION_SCHEMA.COLUMNS for sheetsatu.image_path: " + $columnResult.Error)
        exit 1
    }
    $columnCount = 0
    if ($columnResult.Lines.Count -eq 0) {
        Write-ErrorLine 'Failed to check INFORMATION_SCHEMA.COLUMNS for sheetsatu.image_path: empty output.'
        exit 1
    }
    if (-not [int]::TryParse(([string]$columnResult.Lines[0]).Trim(), [ref]$columnCount)) {
        Write-ErrorLine ("Failed to check INFORMATION_SCHEMA.COLUMNS for sheetsatu.image_path: unexpected output '" + [string]$columnResult.Lines[0] + "'.")
        exit 1
    }
    if ($columnCount -eq 0) {
        Write-Info 'Column sheetsatu.image_path is missing; adding it...'
        $alterResult = Invoke-MySqlQuery -Exe $mysqlClient -OptionFile $tempRootOptionFile -Database $dbName -Sql 'ALTER TABLE sheetsatu ADD COLUMN image_path varchar(255) DEFAULT NULL'
        if ($alterResult.ExitCode -ne 0) {
            Write-ErrorLine ("Failed to add column sheetsatu.image_path: " + $alterResult.Error)
            exit 1
        }
        $recheckResult = Invoke-MySqlQuery -Exe $mysqlClient -OptionFile $tempRootOptionFile -Sql $columnSql
        $recheckCount = 0
        if ($recheckResult.ExitCode -ne 0 -or $recheckResult.Lines.Count -eq 0 -or -not [int]::TryParse(([string]$recheckResult.Lines[0]).Trim(), [ref]$recheckCount) -or $recheckCount -ne 1) {
            Write-ErrorLine 'Column sheetsatu.image_path was not present after running ALTER TABLE.'
            exit 1
        }
        Write-Info 'Added column sheetsatu.image_path.'
    } else {
        Write-Info 'Column sheetsatu.image_path already exists.'
    }

    Write-Info 'Replacing app/uploads contents from the migration source...'
    Replace-DirectoryContents -SourceDir $uploadsFullPath -DestinationDir $uploadsDir
    if ($replaceGaugeConfigs) {
        Write-Info 'Replacing app/gauge_configs contents from the migration source...'
        Replace-DirectoryContents -SourceDir $gaugeConfigsFullPath -DestinationDir $gaugeConfigsDir
    } else {
        Write-Info 'Leaving app/gauge_configs unchanged (no -GaugeConfigsPath provided).'
    }

    # Verify every non-null image_path exists under app/uploads/.
    Write-Info 'Verifying image_path files under app/uploads/...'
    $imageResult = Invoke-MySqlQuery -Exe $mysqlClient -OptionFile $tempRootOptionFile -Database $dbName -Sql "SELECT image_path FROM sheetsatu WHERE image_path IS NOT NULL AND image_path <> ''"
    if ($imageResult.ExitCode -ne 0) {
        Write-ErrorLine ("Failed to read image_path values from sheetsatu: " + $imageResult.Error)
        exit 1
    }
    $imageTotal = 0
    $missingImages = @()
    foreach ($imageLine in $imageResult.Lines) {
        $imageValue = ([string]$imageLine).Trim()
        if ($imageValue.Length -eq 0) {
            continue
        }
        $imageTotal++
        $resolvedImage = Resolve-UploadImagePath -UploadsDir $uploadsDir -ImagePath $imageValue
        if ($null -eq $resolvedImage -or -not (Test-Path -LiteralPath $resolvedImage -PathType Leaf)) {
            $missingImages += $imageValue
            $shownPath = '(invalid image_path)'
            if ($null -ne $resolvedImage) {
                $shownPath = $resolvedImage
            }
            Write-WarnLine ("Missing image file for image_path '" + $imageValue + "': " + $shownPath)
        }
    }
    if ($missingImages.Count -gt 0) {
        if ($AllowMissingImages) {
            Write-WarnLine ("Continuing with " + $missingImages.Count + " of " + $imageTotal + " referenced image(s) missing because -AllowMissingImages was specified.")
        } else {
            Write-ErrorLine ("Migration failed: " + $missingImages.Count + " of " + $imageTotal + " image_path value(s) reference files that are missing under app/uploads/.")
            Write-ErrorLine 'Copy the missing files into app/uploads/ and rerun, or use -AllowMissingImages to continue anyway.'
            if ($baselineBackup.Length -gt 0) {
                Write-ErrorLine ("Pre-migration backup is available at: " + $baselineBackup)
            }
            exit 1
        }
    } else {
        Write-Info ("Verified all " + $imageTotal + " referenced image(s) exist under app/uploads/.")
    }

    Write-Info 'Row counts:'
    $rowCounts = [ordered]@{}
    foreach ($table in $requiredTables) {
        $countResult = Get-TableRowCount -Exe $mysqlClient -OptionFile $tempRootOptionFile -Database $dbName -Table $table
        if (-not $countResult.Ok) {
            Write-ErrorLine ("Failed to count rows in table '" + $table + "': " + $countResult.Error)
            exit 1
        }
        $rowCounts[$table] = [int64]$countResult.Count
        Write-Info ("  " + $table + ": " + $rowCounts[$table])
    }
} catch {
    Write-ErrorLine ("Migration failed: " + $_.Exception.Message)
    if ($baselineBackup.Length -gt 0) {
        Write-ErrorLine ("Pre-migration backup is available at: " + $baselineBackup)
    }
    exit 1
} finally {
    try {
        Remove-TempFile -Path $tempRootOptionFile
    } catch {
        [Console]::Error.WriteLine('[WARN] Failed to remove temporary MySQL option file: ' + $_.Exception.Message)
    }
}

# --- 8. Optionally update EDGE_API_KEY in config/server.env atomically (UTF-8, no BOM) ---
if (-not [string]::IsNullOrWhiteSpace($EdgeApiKey)) {
    try {
        Update-EnvFileValue -Path $serverEnvPath -Key 'EDGE_API_KEY' -Value $EdgeApiKey
    } catch {
        Write-ErrorLine ("Failed to update EDGE_API_KEY in " + $serverEnvPath + ": " + $_.Exception.Message)
        exit 1
    }
    Write-Info 'Updated EDGE_API_KEY in config/server.env.'
} else {
    Write-Info 'EDGE_API_KEY was not changed (no -EdgeApiKey provided).'
}

# --- 9. Start the server unless -NoStart ---
if (-not $NoStart) {
    Write-Info 'Starting server...'
    $startAllResult = Invoke-ChildScript -ScriptPath $startScript
    if ($startAllResult.ExitCode -ne 0) {
        Write-ErrorLine ("start.ps1 failed with exit code " + $startAllResult.ExitCode + " after migration. Migrated data is in place. Pre-migration backup: " + $baselineBackup)
        foreach ($line in $startAllResult.Lines) {
            Write-ErrorLine $line
        }
        exit 1
    }
} else {
    Write-Info 'Skipping server start (-NoStart).'
}

if ($baselineBackup.Length -gt 0) {
    Write-Info ("Pre-migration backup: " + $baselineBackup)
}
Write-Info 'UVLS data migration completed successfully.'
exit 0
