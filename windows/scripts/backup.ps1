# UVLS backup script.
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# Usage:
#   backup.ps1
# Creates runtime/backups/backup-YYYYMMDD-HHMMSS/ containing:
#   ua1-1.sql
#   uploads/
#   gauge_configs/
#   reference/config/server.env
#   reference/config/my.ini
#   reference/config/httpd.conf
#   reference/php/php.ini
#   reference/VERSION.txt
#   manifest.json
# Exit codes: 0 success; 1 failure.

[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'lib.ps1')

$bundleRoot = Get-BundleRoot
$configDir = Join-Path $bundleRoot 'config'
$runtimeDir = Join-Path $bundleRoot 'runtime'
$backupsDir = Join-Path $runtimeDir 'backups'
$appDir = Join-Path $bundleRoot 'app'
$uploadsDir = Join-Path $appDir 'uploads'
$gaugeConfigsDir = Join-Path $appDir 'gauge_configs'
$serverEnvPath = Join-Path $configDir 'server.env'
$myIniPath = Join-Path $configDir 'my.ini'
$httpdConfPath = Join-Path $configDir 'httpd.conf'
$phpIniPath = Join-Path $bundleRoot 'php/php.ini'
$versionPath = Join-Path $bundleRoot 'VERSION.txt'
$mysqlClient = Join-Path $bundleRoot 'mysql/bin/mysql.exe'
$mysqlDump = Join-Path $bundleRoot 'mysql/bin/mysqldump.exe'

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

function Copy-DirectoryContents {
    param(
        [string]$SourceDir,
        [string]$DestinationDir
    )
    if (-not (Test-Path -LiteralPath $DestinationDir -PathType Container)) {
        New-Item -ItemType Directory -Path $DestinationDir -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath $SourceDir -PathType Container)) {
        return
    }
    foreach ($item in @(Get-ChildItem -LiteralPath $SourceDir -Force)) {
        Copy-Item -LiteralPath $item.FullName -Destination $DestinationDir -Recurse -Force -ErrorAction Stop
    }
}

function Count-Files {
    param([string]$Dir)
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) {
        return 0
    }
    return @(Get-ChildItem -LiteralPath $Dir -Recurse -Force -File).Count
}

$tempAppOptionFile = ''
$backupDir = ''
$backupComplete = $false

try {
    Write-Info "UVLS bundle root: $bundleRoot"

    # --- Validate required inputs ---
    $missingRequired = @()
    foreach ($required in @($serverEnvPath, $mysqlClient, $mysqlDump)) {
        if (-not (Test-Path -LiteralPath $required -PathType Leaf)) {
            $missingRequired += $required
        }
    }
    if ($missingRequired.Count -gt 0) {
        Write-ErrorLine ("Missing required file(s): " + ($missingRequired -join ', ') + '. Run install.ps1 first.')
        exit 1
    }

    # --- Require MySQL running ---
    if (-not (Wait-ForTcpPort -HostName '127.0.0.1' -Port $mysqlPort -TimeoutSeconds 2 -PollMilliseconds 200)) {
        Write-ErrorLine ("MySQL is not running on 127.0.0.1:" + $mysqlPort + ". Run start.ps1 first.")
        exit 1
    }
    Write-Info ("MySQL is listening on 127.0.0.1:" + $mysqlPort + ".")

    $envValues = Read-EnvFile -Path $serverEnvPath
    $dbUser = Get-EnvValue -Values $envValues -Key 'DB_USER'
    $dbPass = Get-EnvValue -Values $envValues -Key 'DB_PASS'
    if ([string]::IsNullOrWhiteSpace($dbUser)) {
        Write-ErrorLine ("DB_USER is missing or empty in " + $serverEnvPath)
        exit 1
    }
    if (-not $envValues.Contains('DB_PASS')) {
        Write-ErrorLine ("DB_PASS is missing in " + $serverEnvPath)
        exit 1
    }

    # --- Create unique backup directory runtime/backups/backup-YYYYMMDD-HHMMSS ---
    if (-not (Test-Path -LiteralPath $backupsDir -PathType Container)) {
        New-Item -ItemType Directory -Path $backupsDir -Force | Out-Null
    }
    $backupName = 'backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
    $backupDir = Join-Path $backupsDir $backupName
    $timestampDeadline = (Get-Date).AddSeconds(2)
    while (Test-Path -LiteralPath $backupDir) {
        if ((Get-Date) -ge $timestampDeadline) {
            throw ("Backup directory already exists and no new timestamp slot became available: " + $backupDir)
        }
        Start-Sleep -Milliseconds 100
        $backupName = 'backup-' + (Get-Date -Format 'yyyyMMdd-HHmmss')
        $backupDir = Join-Path $backupsDir $backupName
    }
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    $backupDirFull = [System.IO.Path]::GetFullPath($backupDir)

    $backupUploadsDir = Join-Path $backupDirFull 'uploads'
    $backupGaugeConfigsDir = Join-Path $backupDirFull 'gauge_configs'
    $backupReferenceDir = Join-Path $backupDirFull 'reference'
    New-Item -ItemType Directory -Path $backupUploadsDir -Force | Out-Null
    New-Item -ItemType Directory -Path $backupGaugeConfigsDir -Force | Out-Null
    New-Item -ItemType Directory -Path $backupReferenceDir -Force | Out-Null

    Write-Info ("Backup directory: " + $backupDirFull)
    Write-Info ("Creating backup: " + $backupName)

    # --- Dump database with a temporary ACL-restricted app option file ---
    $tempAppOptionFile = New-TempClientOptionFile -User $dbUser -Password $dbPass -HostName '127.0.0.1' -Port $mysqlPort

    $dumpPath = Join-Path $backupDirFull $dumpFileName
    Write-Info ("Dumping database " + $dbName + " to " + $dumpFileName + "...")

    $dumpArgs = @(
        "--defaults-extra-file=$tempAppOptionFile",
        '--single-transaction',
        '--routines',
        '--triggers',
        '--no-tablespaces',
        '--default-character-set=utf8mb4',
        "--result-file=$dumpPath",
        $dbName
    )
    $previous = $ErrorActionPreference
    $dumpRaw = @()
    try {
        $ErrorActionPreference = 'Continue'
        $dumpRaw = @(& $mysqlDump @dumpArgs 2>&1)
        $dumpExitCode = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $previous
    }
    $dumpOutput = (@($dumpRaw | ForEach-Object { [string]$_ }) -join "`n").Trim()
    if ($dumpExitCode -ne 0) {
        Write-ErrorLine ("mysqldump.exe failed with exit code " + $dumpExitCode + ". Output: " + $dumpOutput)
        exit 1
    }
    if (-not (Test-Path -LiteralPath $dumpPath -PathType Leaf)) {
        Write-ErrorLine ("mysqldump.exe completed but the dump file was not created: " + $dumpPath)
        exit 1
    }
    Write-Info ("Database dump created: " + (Get-Item -LiteralPath $dumpPath).Length + " bytes.")

    # --- Copy uploads and gauge configs ---
    Copy-DirectoryContents -SourceDir $uploadsDir -DestinationDir $backupUploadsDir
    Copy-DirectoryContents -SourceDir $gaugeConfigsDir -DestinationDir $backupGaugeConfigsDir
    $uploadsFiles = Count-Files -Dir $backupUploadsDir
    $gaugeConfigFiles = Count-Files -Dir $backupGaugeConfigsDir
    Write-Info ("Copied uploads: " + $uploadsFiles + " file(s).")
    Write-Info ("Copied gauge_configs: " + $gaugeConfigFiles + " file(s).")

    # --- Reference copies of configuration/version files (for reference only) ---
    $referenceMap = @(
        [pscustomobject]@{ Source = $serverEnvPath; SourceRel = 'config/server.env'; TargetRel = 'reference/config/server.env' },
        [pscustomobject]@{ Source = $myIniPath; SourceRel = 'config/my.ini'; TargetRel = 'reference/config/my.ini' },
        [pscustomobject]@{ Source = $httpdConfPath; SourceRel = 'config/httpd.conf'; TargetRel = 'reference/config/httpd.conf' },
        [pscustomobject]@{ Source = $phpIniPath; SourceRel = 'php/php.ini'; TargetRel = 'reference/php/php.ini' },
        [pscustomobject]@{ Source = $versionPath; SourceRel = 'VERSION.txt'; TargetRel = 'reference/VERSION.txt' }
    )
    $referenceEntries = @()
    foreach ($ref in $referenceMap) {
        $present = Test-Path -LiteralPath $ref.Source -PathType Leaf
        if ($present) {
            $targetPath = Join-Path $backupDirFull ($ref.TargetRel.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
            $targetParent = Split-Path -Parent $targetPath
            if (-not (Test-Path -LiteralPath $targetParent -PathType Container)) {
                New-Item -ItemType Directory -Path $targetParent -Force | Out-Null
            }
            Copy-Item -LiteralPath $ref.Source -Destination $targetPath -Force -ErrorAction Stop
        } else {
            Write-WarnLine ("Reference file not found, skipped: " + $ref.SourceRel)
        }
        $referenceEntries += [ordered]@{
            source      = $ref.SourceRel
            backup_path = $ref.TargetRel
            present     = $present
        }
    }

    # --- Bundle version ---
    $bundleVersion = 'unknown'
    if (Test-Path -LiteralPath $versionPath -PathType Leaf) {
        foreach ($versionLine in @(Get-Content -LiteralPath $versionPath -ErrorAction Stop)) {
            if ($versionLine -match '^\s*bundle_version:\s*(.+?)\s*$') {
                $bundleVersion = $matches[1]
                break
            }
        }
    }

    # --- Row counts ---
    $rowCounts = [ordered]@{}
    foreach ($table in $requiredTables) {
        $countResult = Get-TableRowCount -Exe $mysqlClient -OptionFile $tempAppOptionFile -Database $dbName -Table $table
        if (-not $countResult.Ok) {
            Write-ErrorLine ("Failed to count rows in table '" + $table + "': " + $countResult.Error)
            exit 1
        }
        $rowCounts[$table] = [int64]$countResult.Count
    }
    Write-Info 'Row counts:'
    foreach ($table in $requiredTables) {
        Write-Info ("  " + $table + ": " + $rowCounts[$table])
    }

    # --- image_path values and missing image detection ---
    $imagePaths = @()
    $imageResult = Invoke-MySqlQuery -Exe $mysqlClient -OptionFile $tempAppOptionFile -Database $dbName -Sql "SELECT image_path FROM sheetsatu WHERE image_path IS NOT NULL AND image_path <> ''"
    if ($imageResult.ExitCode -ne 0) {
        Write-ErrorLine ("Failed to read image_path values from sheetsatu: " + $imageResult.Error)
        exit 1
    }
    foreach ($imageLine in $imageResult.Lines) {
        $imageValue = ([string]$imageLine).Trim()
        if ($imageValue.Length -gt 0) {
            $imagePaths += $imageValue
        }
    }

    $missingImages = @()
    $presentImages = 0
    foreach ($imageValue in $imagePaths) {
        $resolved = Resolve-UploadImagePath -UploadsDir $uploadsDir -ImagePath $imageValue
        if ($null -eq $resolved -or -not (Test-Path -LiteralPath $resolved -PathType Leaf)) {
            $missingImages += $imageValue
            $shownPath = '(invalid image_path)'
            if ($null -ne $resolved) {
                $shownPath = $resolved
            }
            Write-WarnLine ("Missing image file for image_path '" + $imageValue + "': " + $shownPath)
        } else {
            $presentImages++
        }
    }
    Write-Info ("Image paths referenced: " + $imagePaths.Count + " (present: " + $presentImages + ", missing: " + $missingImages.Count + ").")

    # --- Manifest: size and SHA-256 for every file in the backup ---
    $fileEntries = @()
    $allFiles = @(Get-ChildItem -LiteralPath $backupDirFull -Recurse -Force -File | Sort-Object FullName)
    foreach ($file in $allFiles) {
        $relative = $file.FullName.Substring($backupDirFull.Length).TrimStart('\', '/').Replace('\', '/')
        $entry = [ordered]@{
            path   = $relative
            size   = [int64]$file.Length
            sha256 = (Get-Sha256Hex -Path $file.FullName)
        }
        $fileEntries += $entry
    }

    $manifest = [ordered]@{
        format          = 1
        timestamp       = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
        bundle_version  = $bundleVersion
        bundle_root     = $bundleRoot
        database        = $dbName
        dump_file       = $dumpFileName
        row_counts      = $rowCounts
        image_paths     = @($imagePaths)
        missing_images  = @($missingImages)
        reference_files = @($referenceEntries)
        files           = @($fileEntries)
    }
    $manifestPath = Join-Path $backupDirFull 'manifest.json'
    $manifestJson = ConvertTo-Json -InputObject $manifest -Depth 10
    Write-Utf8NoBom -Path $manifestPath -Content ($manifestJson + "`r`n")
    Write-Info ("Manifest written: " + $manifestPath + " (" + $fileEntries.Count + " file entries).")

    # --- Restrict ACL on the backup directory (contains DB data and reference secrets) ---
    try {
        Set-RestrictedAcl -Path $backupDirFull -Recurse
    } catch {
        Write-ErrorLine ("Failed to apply the restricted ACL to the backup directory (the incomplete backup will be removed): " + $_.Exception.Message)
        exit 1
    }
    Write-Info 'Backup ACL restricted to current user, SYSTEM, and Administrators.'

    $backupComplete = $true
    Write-Info ("Backup directory: " + $backupDirFull)
    Write-Output ("BACKUP_DIR=" + $backupDirFull)
    Write-Info ("Manifest: " + $manifestPath)
    Write-Info 'Note: this backup contains database data and reference copies of configuration files with credentials; protect it.'
    Write-Info 'UVLS backup completed successfully.'
    exit 0
} catch {
    Write-ErrorLine $_.Exception.Message
    exit 1
} finally {
    try {
        Remove-TempFile -Path $tempAppOptionFile
    } catch {
        [Console]::Error.WriteLine('[WARN] Failed to remove temporary MySQL option file: ' + $_.Exception.Message)
    }
    if (-not $backupComplete -and -not [string]::IsNullOrWhiteSpace($backupDir) -and (Test-Path -LiteralPath $backupDir)) {
        Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction SilentlyContinue
        [Console]::Error.WriteLine('[WARN] Removed incomplete backup directory: ' + $backupDir)
    }
}
