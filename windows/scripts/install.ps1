# UVLS Windows native installer.
#
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# Run elevated from the bundle root wrapper:
#   install.cmd [-EdgeHost <host>] [-EdgePort <port>] [-EdgeApiKey <key>]
#                [-SkipEdgeCert] [-SkipFirewall] [-NoStart] [-ResetData]
#
# Exit codes: 0 success, 1 setup failure, 2 bad usage or not elevated.

[CmdletBinding()]
param(
    [string]$EdgeHost = '192.168.127.227',
    [int]$EdgePort = 8765,
    [string]$EdgeApiKey = '',
    [switch]$SkipEdgeCert,
    [switch]$SkipFirewall,
    [switch]$NoStart,
    [switch]$ResetData
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib.ps1')

$script:SecretValues = New-Object System.Collections.Generic.List[string]
$script:BootstrapMysqlPid = 0
$script:BootstrapMysqlHandedOver = $false

function Write-ErrorLine {
    param([string]$Message)
    [Console]::Error.WriteLine('[ERROR] ' + $Message)
}

function Write-WarnLine {
    param([string]$Message)
    [Console]::Error.WriteLine('[WARN] ' + $Message)
}

function Write-InfoLine {
    param([string]$Message)
    Write-Host $Message
}

function Add-SecretValue {
    param([string]$Value)
    if (-not [string]::IsNullOrEmpty($Value)) {
        [void]$script:SecretValues.Add($Value)
    }
}

function Protect-Secrets {
    param([string]$Text)
    if ($null -eq $Text) {
        return ''
    }
    $result = $Text
    foreach ($secret in $script:SecretValues) {
        if (-not [string]::IsNullOrEmpty($secret)) {
            $result = $result.Replace($secret, '***')
        }
    }
    return $result
}

function Test-BundleRootPath {
    param([string]$Path)
    if ([string]::IsNullOrWhiteSpace($Path)) {
        Write-ErrorLine 'Bundle root path must not be empty.'
        return $false
    }
    if ($Path -match '[^\x20-\x7E]') {
        Write-ErrorLine ('Bundle root path must be ASCII-only: ' + $Path)
        return $false
    }
    if ($Path.Length -gt 100) {
        Write-ErrorLine ('Bundle root path must be at most 100 characters (got {0}): {1}' -f $Path.Length, $Path)
        return $false
    }
    if ($Path.EndsWith('\') -or $Path.EndsWith('/')) {
        Write-ErrorLine ('Bundle root path must not end with a trailing backslash or slash: ' + $Path)
        return $false
    }
    return $true
}

function Get-TemplatesDirectory {
    $candidates = @(
        (Join-Path $PSScriptRoot 'templates'),
        (Join-Path (Split-Path -Parent $PSScriptRoot) 'templates')
    )
    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            return $candidate
        }
    }
    return ''
}

function Assert-FileExists {
    param([string]$Path, [string]$Label)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw ('Missing required bundle file ({0}): {1}' -f $Label, $Path)
    }
}

function New-RandomBytes {
    param([int]$Count)
    $bytes = New-Object byte[] $Count
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    return $bytes
}

function New-Base64UrlToken {
    param([int]$ByteCount = 24)
    $bytes = New-RandomBytes -Count $ByteCount
    $token = [Convert]::ToBase64String($bytes).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    return $token
}

function New-HexToken {
    param([int]$ByteCount = 32)
    $bytes = New-RandomBytes -Count $ByteCount
    return (-join ($bytes | ForEach-Object { $_.ToString('x2') }))
}

function ConvertTo-SqlStringLiteral {
    param([string]$Value)
    $escaped = $Value.Replace('\', '\\').Replace("'", "''")
    return "'" + $escaped + "'"
}

function Get-CertificateFingerprintFromPem {
    param([string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        return ''
    }
    $text = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::ASCII)
    $match = [System.Text.RegularExpressions.Regex]::Match(
        $text,
        '-----BEGIN CERTIFICATE-----(.*?)-----END CERTIFICATE-----',
        [System.Text.RegularExpressions.RegexOptions]::Singleline
    )
    if (-not $match.Success) {
        return ''
    }
    $base64 = ($match.Groups[1].Value -replace '\s', '')
    if ([string]::IsNullOrEmpty($base64)) {
        return ''
    }
    try {
        $der = [Convert]::FromBase64String($base64)
    } catch {
        return ''
    }
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hash = $sha.ComputeHash($der)
    } finally {
        $sha.Dispose()
    }
    return (-join ($hash | ForEach-Object { $_.ToString('x2') }))
}

function Invoke-MySqlScript {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Executable,
        [Parameter(Mandatory = $true)]
        [string]$OptionFile,
        [AllowEmptyString()]
        [string]$Sql = '',
        [string[]]$ExtraArguments = @()
    )

    $arguments = New-Object System.Collections.Generic.List[string]
    $arguments.Add('--defaults-extra-file=' + $OptionFile)
    foreach ($extra in $ExtraArguments) {
        $arguments.Add($extra)
    }
    $quoted = @()
    foreach ($argument in $arguments) {
        $quoted += (Format-WindowsArgument -Argument $argument)
    }

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $Executable
    $startInfo.Arguments = ($quoted -join ' ')
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    try {
        if (-not $process.Start()) {
            throw ('Failed to start MySQL client: ' + $Executable)
        }
        $utf8 = New-Object System.Text.UTF8Encoding($false)
        $bytes = $utf8.GetBytes($Sql)
        if ($bytes.Length -gt 0) {
            $process.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
        }
        $process.StandardInput.Close()

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $stdout = $stdoutTask.Result
        $stderr = $stderrTask.Result

        return [pscustomobject]@{
            ExitCode       = $process.ExitCode
            StandardOutput = $stdout
            StandardError  = $stderr
        }
    } finally {
        $process.Dispose()
    }
}

function Start-BootstrapMysql {
    param(
        [string]$BundleRoot,
        [string]$MysqldExe,
        [string]$MyIniPath,
        [string]$LogDir,
        [string]$PidDir
    )

    $launchLog = Join-Path $LogDir 'mysql-launch.log'
    $launchErrorLog = Join-Path $LogDir 'mysql-launch.err.log'
    $launchPidFile = Join-Path $PidDir 'mysql-launch.pid'

    $process = Start-BundledProcess -FilePath $MysqldExe -ArgumentList @(('--defaults-file=' + $MyIniPath), '--console') -LogPath $launchLog -ErrorLogPath $launchErrorLog -WorkingDirectory $BundleRoot
    $script:BootstrapMysqlPid = [int]$process.Id
    Write-Utf8NoBom -Path $launchPidFile -Content ([string]$process.Id + "`r`n")

    if (-not (Wait-ForTcpPort -HostName '127.0.0.1' -Port 3310 -TimeoutSeconds 60 -PollMilliseconds 500)) {
        throw 'MySQL did not start listening on 127.0.0.1:3310 within 60 seconds.'
    }

    $owners = @(Get-PortOwner -Port 3310)
    if ($owners.Count -eq 0) {
        throw 'Could not determine the process listening on 127.0.0.1:3310 after starting MySQL.'
    }
    $expectedMysqldPath = [System.IO.Path]::GetFullPath($MysqldExe).Replace('\', '/')
    foreach ($owner in $owners) {
        $ownerPath = ''
        if ($null -ne $owner -and $null -ne $owner.ImagePath) {
            $ownerPath = ([string]$owner.ImagePath).Replace('\', '/')
        }
        if ($ownerPath -ne '') {
            if (-not ($ownerPath -ieq $expectedMysqldPath)) {
                throw ('Port 3310 is owned by another process (PID ' + $owner.ProcessId + ', path ' + $ownerPath + '), not this bundle''s mysqld.exe.')
            }
        } elseif ($owner.ProcessId -ne $process.Id) {
            throw ('Port 3310 is owned by another process (PID ' + $owner.ProcessId + ').')
        }
    }
}

function RedactTemporaryPasswordFromLog {
    param([string]$LogPath)
    if (-not (Test-Path -LiteralPath $LogPath -PathType Leaf)) {
        return
    }
    try {
        $text = [System.IO.File]::ReadAllText($LogPath, [System.Text.Encoding]::UTF8)
        $redacted = [System.Text.RegularExpressions.Regex]::Replace(
            $text,
            'A temporary password is generated for root@localhost:\s*\S+',
            'A temporary password is generated for root@localhost: [REDACTED]'
        )
        if ($redacted -ne $text) {
            [System.IO.File]::WriteAllText($LogPath, $redacted, (New-Object System.Text.UTF8Encoding($false)))
        }
    } catch {
        Write-WarnLine ('Warning: could not redact the expired temporary password from ' + $LogPath + ': ' + $_.Exception.Message)
    }
}

$edgeApiKeyProvided = $PSBoundParameters.ContainsKey('EdgeApiKey')

# Step 1: assert Administrator (exit 2 on failure).
try {
    $null = Assert-Admin
} catch {
    Write-ErrorLine ('Administrator privileges are required. Run install.cmd from an elevated prompt. Reason: ' + $_.Exception.Message)
    exit 2
}

# Step 2: validate arguments (exit 2 on bad usage).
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
if ($edgeApiKeyProvided) {
    if ([string]::IsNullOrWhiteSpace($EdgeApiKey)) {
        Write-ErrorLine 'Usage error: -EdgeApiKey must not be empty when provided.'
        exit 2
    }
    if ($EdgeApiKey -ne $EdgeApiKey.Trim() -or $EdgeApiKey -match '[\r\n]' -or $EdgeApiKey -match '[^\x20-\x7E]') {
        Write-ErrorLine 'Usage error: -EdgeApiKey must be single-line printable ASCII without surrounding whitespace.'
        exit 2
    }
    if ($EdgeApiKey -eq 'changeme') {
        Write-WarnLine "Warning: -EdgeApiKey is the placeholder value 'changeme'; use a strong key for production."
    }
}

try {
    # Step 3: resolve and validate the bundle root before changing anything.
    $rawBundleRoot = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
    $bundleRoot = Get-BundleRoot
    if (-not (Test-BundleRootPath -Path $rawBundleRoot)) {
        exit 2
    }
    if (-not (Test-BundleRootPath -Path $bundleRoot)) {
        exit 2
    }
    Write-InfoLine ('Bundle root: ' + $bundleRoot)

    # Step 4: verify bundle files and VERSION.txt.
    $versionPath = Join-Path $bundleRoot 'VERSION.txt'
    Assert-FileExists -Path $versionPath -Label 'VERSION.txt'
    $versionText = [System.IO.File]::ReadAllText($versionPath, [System.Text.Encoding]::UTF8)
    if ([string]::IsNullOrWhiteSpace($versionText) -or $versionText -notmatch 'bundle_version:') {
        throw ('Bundle verification failed: VERSION.txt is empty or malformed: ' + $versionPath)
    }
    Write-InfoLine ('Bundle VERSION.txt verified: ' + $versionPath)

    $templatesDir = Get-TemplatesDirectory
    if ([string]::IsNullOrWhiteSpace($templatesDir)) {
        throw ('Templates directory not found under ' + $PSScriptRoot)
    }

    $requiredFiles = @(
        @{ Path = (Join-Path $bundleRoot 'app/index.php'); Label = 'app/index.php' },
        @{ Path = (Join-Path $bundleRoot 'apache/bin/httpd.exe'); Label = 'apache/bin/httpd.exe' },
        @{ Path = (Join-Path $bundleRoot 'php/php.exe'); Label = 'php/php.exe' },
        @{ Path = (Join-Path $bundleRoot 'mysql/bin/mysqld.exe'); Label = 'mysql/bin/mysqld.exe' },
        @{ Path = (Join-Path $bundleRoot 'mysql/bin/mysql.exe'); Label = 'mysql/bin/mysql.exe' },
        @{ Path = (Join-Path $bundleRoot 'mysql/bin/mysqladmin.exe'); Label = 'mysql/bin/mysqladmin.exe' },
        @{ Path = (Join-Path $PSScriptRoot 'start.ps1'); Label = 'scripts/start.ps1' },
        @{ Path = (Join-Path $PSScriptRoot 'stop.ps1'); Label = 'scripts/stop.ps1' },
        @{ Path = (Join-Path $PSScriptRoot 'fetch-edge-cert.ps1'); Label = 'scripts/fetch-edge-cert.ps1' },
        @{ Path = (Join-Path $PSScriptRoot 'sql/fbd_storage.sql'); Label = 'scripts/sql/fbd_storage.sql' },
        @{ Path = (Join-Path $templatesDir 'server.env.template'); Label = 'templates/server.env.template' },
        @{ Path = (Join-Path $templatesDir 'httpd.conf.template'); Label = 'templates/httpd.conf.template' },
        @{ Path = (Join-Path $templatesDir 'my.ini.template'); Label = 'templates/my.ini.template' },
        @{ Path = (Join-Path $templatesDir 'php.ini.template'); Label = 'templates/php.ini.template' },
        @{ Path = (Join-Path $templatesDir 'env.php'); Label = 'templates/env.php' }
    )
    foreach ($required in $requiredFiles) {
        Assert-FileExists -Path $required.Path -Label $required.Label
    }
    Write-InfoLine ('Required bundle files verified: ' + $requiredFiles.Count)

    $configDir = Join-Path $bundleRoot 'config'
    $envPath = Join-Path $configDir 'server.env'
    $runtimeDir = Join-Path $bundleRoot 'runtime'
    $logsDir = Join-Path $runtimeDir 'logs'
    $pidsDir = Join-Path $runtimeDir 'pids'
    $mysqlDataDir = Join-Path $runtimeDir 'mysql-data'

    # Step 5: refuse to overwrite existing secrets without an explicit operator decision.
    if (Test-Path -LiteralPath $envPath -PathType Leaf) {
        throw ('Refusing to overwrite existing configuration file: ' + $envPath + '. Remove it first if you intend to reinstall.')
    }

    # Step 6: VC++ 2015-2022 x64 runtime registry check + bundled installer.
    $vcRuntimeKey = 'HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64'
    if (Test-Path -Path $vcRuntimeKey) {
        Write-InfoLine 'Visual C++ x64 runtime is already installed.'
    } else {
        $vcInstaller = Join-Path $bundleRoot 'installer/vc_redist.x64.exe'
        Assert-FileExists -Path $vcInstaller -Label 'installer/vc_redist.x64.exe'
        Write-InfoLine ('Visual C++ x64 runtime not detected; running installer: ' + $vcInstaller + ' /install /quiet /norestart')
        $vcStartParams = @{
            FilePath     = $vcInstaller
            ArgumentList = @('/install', '/quiet', '/norestart')
            Wait         = $true
            PassThru     = $true
        }
        if ($env:OS -eq 'Windows_NT') {
            $vcStartParams.WindowStyle = 'Hidden'
        }
        $vcProcess = Start-Process @vcStartParams
        $vcExit = $vcProcess.ExitCode
        if (@(0, 3010, 1638) -notcontains $vcExit) {
            throw ('VC++ x64 runtime installer failed with exit code ' + $vcExit + '. Expected 0, 3010, or 1638.')
        }
        Write-InfoLine ('Visual C++ x64 runtime installer completed with exit code ' + $vcExit + '.')
    }

    # Step 7: create runtime and writable app directories.
    $runtimeSubdirs = @('mysql-data', 'logs', 'sessions', 'temp', 'pids', 'backups')
    foreach ($subdir in $runtimeSubdirs) {
        New-Item -ItemType Directory -Path (Join-Path $runtimeDir $subdir) -Force | Out-Null
    }
    New-Item -ItemType Directory -Path (Join-Path $bundleRoot 'app/uploads') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $bundleRoot 'app/gauge_configs') -Force | Out-Null
    New-Item -ItemType Directory -Path $configDir -Force | Out-Null

    # Step 8: restrict ACLs (current user, SYSTEM, Administrators only).
    $restrictedDirs = @(
        $configDir,
        (Join-Path $runtimeDir 'backups'),
        $mysqlDataDir,
        (Join-Path $bundleRoot 'app/uploads'),
        (Join-Path $bundleRoot 'app/gauge_configs'),
        (Join-Path $runtimeDir 'sessions'),
        (Join-Path $runtimeDir 'temp'),
        $logsDir
    )
    foreach ($restrictedDir in $restrictedDirs) {
        Set-RestrictedAcl -Path $restrictedDir -Recurse -Rights Modify
    }

    # Step 9: generate secrets (CSPRNG) and render config templates.
    $dbPass = New-Base64UrlToken -ByteCount 24
    $mysqlRootPass = New-Base64UrlToken -ByteCount 24
    if ($dbPass.Length -ne 32 -or $mysqlRootPass.Length -ne 32) {
        throw 'Internal error: generated database password is not 32 characters.'
    }

    $edgeApiKeyGenerated = $false
    if (-not $edgeApiKeyProvided) {
        $EdgeApiKey = New-HexToken -ByteCount 32
        $edgeApiKeyGenerated = $true
    }
    if ($EdgeApiKey.Length -lt 32) {
        Write-WarnLine 'Warning: -EdgeApiKey is shorter than 32 characters.'
    }

    Add-SecretValue $dbPass
    Add-SecretValue $mysqlRootPass
    Add-SecretValue $EdgeApiKey

    $templateValues = @{
        BUNDLE_ROOT     = $bundleRoot
        DB_PASS          = $dbPass
        MYSQL_ROOT_PASS = $mysqlRootPass
        EDGE_API_KEY     = $EdgeApiKey
        EDGE_HOST        = $EdgeHost
    }

    $envPhpSource = Join-Path $templatesDir 'env.php'
    Copy-Item -LiteralPath $envPhpSource -Destination (Join-Path $configDir 'env.php') -Force

    $renderList = @(
        @{ Template = (Join-Path $templatesDir 'server.env.template'); Destination = $envPath },
        @{ Template = (Join-Path $templatesDir 'httpd.conf.template'); Destination = (Join-Path $configDir 'httpd.conf') },
        @{ Template = (Join-Path $templatesDir 'my.ini.template'); Destination = (Join-Path $configDir 'my.ini') },
        @{ Template = (Join-Path $templatesDir 'php.ini.template'); Destination = (Join-Path $bundleRoot 'php/php.ini') }
    )
    foreach ($item in $renderList) {
        $templateContent = [System.IO.File]::ReadAllText($item.Template, [System.Text.Encoding]::UTF8)
        $rendered = Replace-Placeholders -Content $templateContent -Values $templateValues
        Write-Utf8NoBom -Path $item.Destination -Content $rendered
    }
    # Re-apply the restricted ACL so the freshly written config files carry it.
    Set-RestrictedAcl -Path $configDir -Recurse -Rights Modify
    Write-InfoLine 'Configuration files written under config/ and php/php.ini.'

    # Step 10: initialize MySQL and import the seed dump (or skip when data exists).
    $mysqlMarker = Join-Path $mysqlDataDir 'mysql'
    $dataDirHasContent = $false
    if (Test-Path -LiteralPath $mysqlDataDir -PathType Container) {
        $existingItems = @(Get-ChildItem -LiteralPath $mysqlDataDir -Force -ErrorAction Stop)
        $dataDirHasContent = ($existingItems.Count -gt 0)
    }

    $initializeAndImport = $true
    $resetExistingData = $false
    if (-not $ResetData) {
        if (Test-Path -LiteralPath $mysqlMarker) {
            Write-InfoLine 'Existing MySQL data directory detected and -ResetData was not specified; skipping initialization and import.'
            $initializeAndImport = $false
        } elseif ($dataDirHasContent) {
            throw ('MySQL data directory is not empty but has no initialized mysql schema: ' + $mysqlDataDir + '. Remove it or re-run with -ResetData.')
        }
    } elseif ($dataDirHasContent -or (Test-Path -LiteralPath $mysqlMarker)) {
        $resetExistingData = $true
    }

    if ($resetExistingData) {
        Write-InfoLine ('-ResetData specified: resetting MySQL data directory ' + $mysqlDataDir)
        $stopScript = Join-Path $PSScriptRoot 'stop.ps1'
        if (Test-Path -LiteralPath $stopScript -PathType Leaf) {
            & $stopScript
            $stopExit = $LASTEXITCODE
            if ($stopExit -ne 0) {
                Write-WarnLine ('Warning: stop.ps1 exited with code ' + $stopExit + ' before data reset.')
            }
        }
        if (Wait-ForTcpPort -HostName '127.0.0.1' -Port 3310 -TimeoutSeconds 1 -PollMilliseconds 200) {
            throw 'MySQL is still listening on 127.0.0.1:3310; refusing to reset the data directory.'
        }
        if (Test-Path -LiteralPath $mysqlDataDir) {
            Remove-Item -LiteralPath $mysqlDataDir -Recurse -Force -ErrorAction Stop
        }
        New-Item -ItemType Directory -Path $mysqlDataDir -Force | Out-Null
        Set-RestrictedAcl -Path $mysqlDataDir -Rights Modify
    }

    if ($initializeAndImport) {
        $mysqldExe = Join-Path $bundleRoot 'mysql/bin/mysqld.exe'
        $mysqlExe = Join-Path $bundleRoot 'mysql/bin/mysql.exe'
        $myIniPath = Join-Path $configDir 'my.ini'
        $mysqlErrorLog = Join-Path $logsDir 'mysql-error.log'
        $sqlDumpPath = Join-Path $PSScriptRoot 'sql/fbd_storage.sql'
        $databaseName = 'ua1-1'

        Write-InfoLine 'Initializing MySQL data directory (mysqld --initialize)...'
        $initStartParams = @{
            FilePath     = $mysqldExe
            ArgumentList = ((Format-WindowsArgument -Argument ('--defaults-file=' + $myIniPath)) + ' --initialize')
            Wait         = $true
            PassThru     = $true
        }
        if ($env:OS -eq 'Windows_NT') {
            $initStartParams.WindowStyle = 'Hidden'
        }
        $initProcess = Start-Process @initStartParams
        $initExit = $initProcess.ExitCode
        if ($initExit -ne 0) {
            throw ('MySQL initialization failed with exit code ' + $initExit + '. See ' + $mysqlErrorLog + '.')
        }

        $tempRootPassword = ''
        if (Test-Path -LiteralPath $mysqlErrorLog -PathType Leaf) {
            $logText = [System.IO.File]::ReadAllText($mysqlErrorLog, [System.Text.Encoding]::UTF8)
            $logMatches = [System.Text.RegularExpressions.Regex]::Matches($logText, 'A temporary password is generated for root@localhost:\s*(\S+)')
            if ($logMatches.Count -gt 0) {
                $tempRootPassword = $logMatches[$logMatches.Count - 1].Groups[1].Value
            }
        }
        if ([string]::IsNullOrEmpty($tempRootPassword)) {
            throw ('Could not parse the temporary root password from ' + $mysqlErrorLog + '.')
        }
        Add-SecretValue $tempRootPassword

        # start.ps1 -MysqlOnly verifies SELECT 1 as the app user, which does not
        # exist yet on a first install, so start the bundled MySQL process here
        # and run start.ps1 -MysqlOnly once the accounts are created (below).
        Start-BootstrapMysql -BundleRoot $bundleRoot -MysqldExe $mysqldExe -MyIniPath $myIniPath -LogDir $logsDir -PidDir $pidsDir

        $bootstrapOptionFile = ''
        $rootOptionFile = ''
        $appOptionFile = ''
        try {
            $bootstrapOptionFile = New-TempClientOptionFile -User 'root' -Password $tempRootPassword -HostName '127.0.0.1' -Port 3310

            $rootLiteral = ConvertTo-SqlStringLiteral -Value $mysqlRootPass
            $appLiteral = ConvertTo-SqlStringLiteral -Value $dbPass
            $setupSql = @(
                "ALTER USER 'root'@'localhost' IDENTIFIED BY $rootLiteral;",
                "CREATE USER IF NOT EXISTS 'root'@'127.0.0.1' IDENTIFIED BY $rootLiteral;",
                "ALTER USER 'root'@'127.0.0.1' IDENTIFIED BY $rootLiteral;",
                "GRANT ALL PRIVILEGES ON *.* TO 'root'@'127.0.0.1' WITH GRANT OPTION;",
                'CREATE DATABASE IF NOT EXISTS `ua1-1` CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;',
                "CREATE USER IF NOT EXISTS 'uvls_app'@'127.0.0.1' IDENTIFIED BY $appLiteral;",
                "ALTER USER 'uvls_app'@'127.0.0.1' IDENTIFIED BY $appLiteral;",
                "CREATE USER IF NOT EXISTS 'uvls_app'@'localhost' IDENTIFIED BY $appLiteral;",
                "ALTER USER 'uvls_app'@'localhost' IDENTIFIED BY $appLiteral;",
                "GRANT ALL PRIVILEGES ON ``ua1-1``.* TO 'uvls_app'@'127.0.0.1';",
                "GRANT ALL PRIVILEGES ON ``ua1-1``.* TO 'uvls_app'@'localhost';",
                'FLUSH PRIVILEGES;'
            ) -join "`r`n"

            Write-InfoLine 'Configuring MySQL root and application accounts...'
            $setupResult = Invoke-MySqlScript -Executable $mysqlExe -OptionFile $bootstrapOptionFile -Sql ($setupSql + "`r`n") -ExtraArguments @('--connect-expired-password')
            if ($setupResult.ExitCode -ne 0) {
                throw ('MySQL account setup failed with exit code ' + $setupResult.ExitCode + ': ' + (Protect-Secrets -Text ($setupResult.StandardError + ' ' + $setupResult.StandardOutput)).Trim())
            }

            # The temporary password is now invalid; redact it from mysql-error.log.
            RedactTemporaryPasswordFromLog -LogPath $mysqlErrorLog

            $rootOptionFile = New-TempClientOptionFile -User 'root' -Password $mysqlRootPass -HostName '127.0.0.1' -Port 3310 -Database $databaseName
            Write-InfoLine 'Importing scripts/sql/fbd_storage.sql...'
            $sqlDumpText = [System.IO.File]::ReadAllText($sqlDumpPath, [System.Text.Encoding]::UTF8)
            $importResult = Invoke-MySqlScript -Executable $mysqlExe -OptionFile $rootOptionFile -Sql $sqlDumpText -ExtraArguments @('--default-character-set=utf8mb4', $databaseName)
            if ($importResult.ExitCode -ne 0) {
                throw ('MySQL import failed with exit code ' + $importResult.ExitCode + ': ' + (Protect-Secrets -Text ($importResult.StandardError + ' ' + $importResult.StandardOutput)).Trim())
            }

            $appOptionFile = New-TempClientOptionFile -User 'uvls_app' -Password $dbPass -HostName '127.0.0.1' -Port 3310 -Database $databaseName

            Write-InfoLine 'Verifying database structure and seed data...'
            $columnResult = Invoke-MySqlScript -Executable $mysqlExe -OptionFile $appOptionFile -Sql "SHOW COLUMNS FROM sheetsatu LIKE 'image_path';`r`n" -ExtraArguments @('-N', '-B')
            if ($columnResult.ExitCode -ne 0) {
                throw ('Could not inspect sheetsatu.image_path (mysql exit code ' + $columnResult.ExitCode + '): ' + (Protect-Secrets -Text ($columnResult.StandardError + ' ' + $columnResult.StandardOutput)).Trim())
            }
            $columnLines = @($columnResult.StandardOutput -split "\r?\n" | Where-Object { $_.Trim().Length -gt 0 })
            if ($columnLines.Count -ne 1) {
                throw ('Expected SHOW COLUMNS FROM sheetsatu LIKE ''image_path'' to return 1 row, got ' + $columnLines.Count + '.')
            }
            $firstColumnField = ($columnLines[0] -split "`t")[0]
            if ($firstColumnField -ne 'image_path') {
                throw ('Expected image_path column, got ' + $firstColumnField + '.')
            }

            $loginCountResult = Invoke-MySqlScript -Executable $mysqlExe -OptionFile $appOptionFile -Sql "SELECT COUNT(*) FROM login;`r`n" -ExtraArguments @('-N', '-B')
            if ($loginCountResult.ExitCode -ne 0) {
                throw ('Could not count login rows (mysql exit code ' + $loginCountResult.ExitCode + '): ' + (Protect-Secrets -Text ($loginCountResult.StandardError + ' ' + $loginCountResult.StandardOutput)).Trim())
            }
            $loginCount = $loginCountResult.StandardOutput.Trim()
            if ($loginCount -ne '4') {
                throw ('Expected SELECT COUNT(*) FROM login to return 4, got ' + $loginCount + '.')
            }
            Write-InfoLine 'Database assertions passed: sheetsatu.image_path exists and login has 4 rows.'

            # Verify MySQL + app credentials through the shared start script.
            $startScript = Join-Path $PSScriptRoot 'start.ps1'
            Write-InfoLine 'Verifying MySQL startup and app login with start.ps1 -MysqlOnly...'
            & $startScript -MysqlOnly
            $mysqlOnlyExit = $LASTEXITCODE
            if ($mysqlOnlyExit -ne 0) {
                throw ('start.ps1 -MysqlOnly failed with exit code ' + $mysqlOnlyExit + '.')
            }
            $script:BootstrapMysqlHandedOver = $true
        } finally {
            if (-not [string]::IsNullOrEmpty($bootstrapOptionFile)) {
                Remove-TempFile -Path $bootstrapOptionFile
            }
            if (-not [string]::IsNullOrEmpty($rootOptionFile)) {
                Remove-TempFile -Path $rootOptionFile
            }
            if (-not [string]::IsNullOrEmpty($appOptionFile)) {
                Remove-TempFile -Path $appOptionFile
            }
        }
    }

    # Step 11: fetch the edge certificate unless skipped.
    if (-not $SkipEdgeCert) {
        $fetchScript = Join-Path $PSScriptRoot 'fetch-edge-cert.ps1'
        Write-InfoLine ('Fetching edge certificate from {0}:{1}...' -f $EdgeHost, $EdgePort)
        & $fetchScript -EdgeHost $EdgeHost -EdgePort $EdgePort
        $fetchExit = $LASTEXITCODE
        if ($fetchExit -ne 0) {
            Write-WarnLine ('Warning: could not fetch the edge certificate from {0}:{1} (fetch-edge-cert.ps1 exit code {2}). Installation will continue; verify.ps1 will fail until config/edge-cert.pem exists.' -f $EdgeHost, $EdgePort, $fetchExit)
        }
    } else {
        Write-InfoLine 'Skipping edge certificate fetch (-SkipEdgeCert).'
    }

    # Step 12: Windows Firewall inbound rule.
    $firewallRuleName = 'UVLS Server HTTP 8082'
    if (-not $SkipFirewall) {
        Write-InfoLine ('Configuring Windows Firewall rule ''' + $firewallRuleName + ''' (TCP 8082, Profile Any, RemoteAddress LocalSubnet)...')
        try {
            $existingRule = Get-NetFirewallRule -DisplayName $firewallRuleName -ErrorAction SilentlyContinue
            if ($null -ne $existingRule) {
                Remove-NetFirewallRule -DisplayName $firewallRuleName -ErrorAction Stop
            }
            $null = New-NetFirewallRule -DisplayName $firewallRuleName -Direction Inbound -Action Allow -Protocol TCP -LocalPort 8082 -Profile Any -RemoteAddress LocalSubnet -Description 'UVLS Server HTTP 8082'
        } catch {
            throw ('Failed to configure Windows Firewall rule ''' + $firewallRuleName + ''': ' + $_.Exception.Message)
        }
    } else {
        Write-InfoLine 'Skipping Windows Firewall rule (-SkipFirewall).'
    }

    # Step 13: start the server unless -NoStart.
    if ($NoStart) {
        Write-InfoLine 'Skipping server start (-NoStart).'
    } else {
        Write-InfoLine 'Starting UVLS server...'
        $startScript = Join-Path $PSScriptRoot 'start.ps1'
        & $startScript
        $startExit = $LASTEXITCODE
        if ($startExit -ne 0) {
            throw ('start.ps1 failed with exit code ' + $startExit + '.')
        }
    }

    # Step 14: summary.
    Write-InfoLine ''
    Write-InfoLine 'UVLS installation completed successfully.'
    Write-InfoLine 'Server URL: http://127.0.0.1:8082/'
    Write-InfoLine 'Configuration files:'
    Write-InfoLine ('  ' + $envPath)
    Write-InfoLine ('  ' + (Join-Path $configDir 'env.php'))
    Write-InfoLine ('  ' + (Join-Path $configDir 'httpd.conf'))
    Write-InfoLine ('  ' + (Join-Path $configDir 'my.ini'))
    Write-InfoLine ('  ' + (Join-Path $bundleRoot 'php/php.ini'))
    if ($edgeApiKeyGenerated) {
        Write-InfoLine ('Generated EDGE_API_KEY: ' + $EdgeApiKey)
    }
    $edgeCertPath = Join-Path $configDir 'edge-cert.pem'
    if (Test-Path -LiteralPath $edgeCertPath -PathType Leaf) {
        $fingerprint = Get-CertificateFingerprintFromPem -Path $edgeCertPath
        Write-InfoLine ('Edge certificate: ' + $edgeCertPath)
        if ([string]::IsNullOrEmpty($fingerprint)) {
            Write-InfoLine 'Edge certificate SHA-256 fingerprint: (could not parse certificate)'
        } else {
            Write-InfoLine ('Edge certificate SHA-256 fingerprint: ' + $fingerprint)
        }
    } else {
        Write-InfoLine ('Edge certificate: not present at ' + $edgeCertPath)
    }
    Write-InfoLine 'WARNING: The seed database contains default demo login accounts (admin, ut1, ut2, guest). Change their passwords before production use.'
} catch {
    $originalErrorMessage = Protect-Secrets -Text $_.Exception.Message
    if ($script:BootstrapMysqlPid -gt 0 -and -not $script:BootstrapMysqlHandedOver) {
        $bootstrapPid = $script:BootstrapMysqlPid
        $stopHelperError = ''
        try {
            $null = Stop-BundledProcess -ProcessId $bootstrapPid -BundleRoot $bundleRoot
        } catch {
            $stopHelperError = Protect-Secrets -Text $_.Exception.Message
        }
        # Stop-BundledProcess runs taskkill without /F first; on Windows the hidden
        # console and the child mysqld process make taskkill fail before anything is
        # stopped. Force-stop only mysqld.exe processes located under this bundle root.
        $forceStopError = ''
        try {
            $bundlePrefix = [System.IO.Path]::GetFullPath($bundleRoot).Replace('\', '/').TrimEnd('/') + '/'
            $stopDeadline = (Get-Date).AddSeconds(10)
            while ($true) {
                $remaining = @(Get-Process -Name 'mysqld' -ErrorAction SilentlyContinue | Where-Object {
                    $candidatePath = ''
                    try {
                        $candidatePath = $_.Path
                    } catch {
                        $candidatePath = ''
                    }
                    (-not [string]::IsNullOrWhiteSpace($candidatePath)) -and ([System.IO.Path]::GetFullPath($candidatePath).Replace('\', '/')).StartsWith($bundlePrefix, [System.StringComparison]::OrdinalIgnoreCase)
                })
                if ($remaining.Count -eq 0) {
                    break
                }
                if ((Get-Date) -ge $stopDeadline) {
                    throw ('bundle mysqld.exe is still running (PID ' + (($remaining | ForEach-Object { [string]$_.Id }) -join ', ') + ')')
                }
                foreach ($bootstrapProcess in $remaining) {
                    Stop-Process -Id $bootstrapProcess.Id -Force -ErrorAction Stop
                }
                Start-Sleep -Milliseconds 200
            }
        } catch {
            $forceStopError = Protect-Secrets -Text $_.Exception.Message
        }
        if (-not [string]::IsNullOrEmpty($forceStopError)) {
            $cleanupDetail = $forceStopError
            if (-not [string]::IsNullOrEmpty($stopHelperError)) {
                $cleanupDetail = $cleanupDetail + ' (Stop-BundledProcess: ' + $stopHelperError + ')'
            }
            Write-WarnLine ('Warning: could not stop the bootstrap MySQL process (PID ' + $bootstrapPid + '): ' + $cleanupDetail)
        }
        try {
            $launchPidFile = Join-Path $bundleRoot 'runtime/pids/mysql-launch.pid'
            if (Test-Path -LiteralPath $launchPidFile -PathType Leaf) {
                $launchPidText = ([System.IO.File]::ReadAllText($launchPidFile, [System.Text.Encoding]::UTF8)).Trim()
                if ($launchPidText -eq [string]$bootstrapPid) {
                    Remove-Item -LiteralPath $launchPidFile -Force -ErrorAction Stop
                }
            }
        } catch {
            Write-WarnLine ('Warning: could not remove the bootstrap MySQL PID file: ' + (Protect-Secrets -Text $_.Exception.Message))
        }
    }
    Write-ErrorLine ('Installation failed: ' + $originalErrorMessage)
    exit 1
}

exit 0
