# UVLS Windows verification script.
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
#
# Usage:
#   verify.ps1              Runs every check, including edge detection.
#   verify.ps1 -SkipEdge    Skips check-edge.php and runs everything else.
#
# Exit codes:
#   0 = every check passed
#   1 = one or more checks failed
#   2 = usage or configuration error

param(
    [switch]$SkipEdge,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$ExtraArguments
)

$ErrorActionPreference = 'Stop'

if ($null -ne $ExtraArguments -and $ExtraArguments.Count -gt 0) {
    [Console]::Error.WriteLine('Usage: verify.ps1 [-SkipEdge]')
    exit 2
}

$LibPath = Join-Path $PSScriptRoot 'lib.ps1'
if (-not (Test-Path -LiteralPath $LibPath -PathType Leaf)) {
    [Console]::Error.WriteLine("[ERROR] Shared library not found: $LibPath")
    exit 2
}
. $LibPath

try {
    $BundleRoot = Get-BundleRoot
} catch {
    [Console]::Error.WriteLine("[ERROR] Cannot determine bundle root: " + $_.Exception.Message)
    exit 2
}

$AppDir = $BundleRoot + '/app'
$ConfigDir = $BundleRoot + '/config'
$ServerEnvPath = $ConfigDir + '/server.env'
$EnvPhpPath = $ConfigDir + '/env.php'
$AppKoneksiPath = $AppDir + '/koneksi.php'
$PhpExePath = $BundleRoot + '/php/php.exe'
$PhpIniPath = $BundleRoot + '/php/php.ini'
$HttpdExePath = $BundleRoot + '/apache/bin/httpd.exe'
$HttpdConfPath = $ConfigDir + '/httpd.conf'
$MysqlExePath = $BundleRoot + '/mysql/bin/mysql.exe'
$StatusScriptPath = Join-Path $PSScriptRoot 'status.ps1'
$CheckEdgePath = Join-Path $PSScriptRoot 'check-edge.php'
$BaseUrl = 'http://127.0.0.1:8082'

if (-not (Test-Path -LiteralPath $ServerEnvPath -PathType Leaf)) {
    [Console]::Error.WriteLine("[ERROR] Configuration file not found: $ServerEnvPath")
    exit 2
}
try {
    $EnvValues = Read-EnvFile -Path $ServerEnvPath
} catch {
    [Console]::Error.WriteLine("[ERROR] Cannot read configuration file: " + $_.Exception.Message)
    exit 2
}

$script:PassCount = 0
$script:FailCount = 0
$script:SkipCount = 0
$script:WarnCount = 0
$script:MysqlExe = $MysqlExePath

function Format-Detail {
    param([string]$Detail = '')
    if ([string]::IsNullOrWhiteSpace($Detail)) {
        return ''
    }
    $oneLine = ($Detail -replace '\r?\n', ' | ').Trim()
    if ($oneLine.Length -gt 400) {
        $oneLine = $oneLine.Substring(0, 400) + '...'
    }
    return ' - ' + $oneLine
}

function Add-Pass {
    param([string]$Message, [string]$Detail = '')
    $script:PassCount++
    Write-Host ('PASS: ' + $Message + (Format-Detail -Detail $Detail))
}

function Add-Fail {
    param([string]$Message, [string]$Detail = '')
    $script:FailCount++
    Write-Host ('FAIL: ' + $Message + (Format-Detail -Detail $Detail))
}

function Add-Warn {
    param([string]$Message)
    $script:WarnCount++
    Write-Host ('WARN: ' + $Message)
}

function Add-Skip {
    param([string]$Message)
    $script:SkipCount++
    Write-Host ('SKIP: ' + $Message)
}

function New-CheckResult {
    param([bool]$Ok, [string]$Detail = '')
    return [ordered]@{ Ok = $Ok; Detail = $Detail }
}

function Invoke-Check {
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$Body
    )
    $ok = $false
    $detail = ''
    try {
        $result = & $Body
        if ($result -is [System.Collections.IDictionary]) {
            $ok = [bool]$result['Ok']
            if ($result.Contains('Detail')) {
                $detail = [string]$result['Detail']
            }
        } elseif ($result -is [bool]) {
            $ok = [bool]$result
        } else {
            $ok = $false
            $detail = 'check returned no boolean result'
        }
    } catch {
        $ok = $false
        $detail = $_.Exception.Message
    }
    if ($ok) {
        Add-Pass -Message $Name -Detail $detail
    } else {
        Add-Fail -Message $Name -Detail $detail
    }
}

function Invoke-Process {
    param(
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [AllowEmptyString()][string]$StandardInput = '',
        [hashtable]$EnvironmentOverrides = @{},
        [int]$TimeoutMilliseconds = 60000
    )

    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $FilePath
    if ($null -ne $ArgumentList -and $ArgumentList.Count -gt 0) {
        $quotedArguments = New-Object System.Collections.Generic.List[string]
        foreach ($argument in $ArgumentList) {
            $quotedArguments.Add((Format-WindowsArgument -Argument ([string]$argument)))
        }
        $startInfo.Arguments = ($quotedArguments -join ' ')
    }
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardInput = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    foreach ($key in $EnvironmentOverrides.Keys) {
        $startInfo.EnvironmentVariables[[string]$key] = [string]$EnvironmentOverrides[$key]
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    $started = $process.Start()
    if (-not $started) {
        throw ('Failed to start process: ' + $FilePath)
    }
    try {
        if ($StandardInput.Length -gt 0) {
            $encoding = New-Object System.Text.UTF8Encoding($false)
            $writer = New-Object System.IO.StreamWriter($process.StandardInput.BaseStream, $encoding)
            try {
                $writer.Write($StandardInput)
                $writer.Flush()
            } finally {
                $writer.Dispose()
            }
        } else {
            $process.StandardInput.Close()
        }

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()

        $exited = $process.WaitForExit($TimeoutMilliseconds)
        if (-not $exited) {
            try {
                $process.Kill()
            } catch {
            }
            throw ('Process timed out after ' + $TimeoutMilliseconds + ' ms: ' + $FilePath)
        }
        $process.WaitForExit()
        $stdout = $stdoutTask.Result
        $stderr = $stderrTask.Result
        $exitCode = $process.ExitCode
    } finally {
        $process.Dispose()
    }

    $text = ($stdout + "`n" + $stderr).Trim()
    return [pscustomobject]@{
        ExitCode = $exitCode
        StdOut   = $stdout
        StdErr   = $stderr
        Text     = $text
    }
}

function Invoke-PhpCode {
    param(
        [Parameter(Mandatory = $true)][string]$Code,
        [hashtable]$EnvironmentOverrides = @{},
        [switch]$DisableAutoPrepend
    )
    $arguments = @('-c', $PhpIniPath)
    if ($DisableAutoPrepend) {
        $arguments += @('-d', 'auto_prepend_file=')
    }
    return Invoke-Process -FilePath $PhpExePath -ArgumentList $arguments -StandardInput ('<?php ' + $Code) -EnvironmentOverrides $EnvironmentOverrides
}

function Invoke-UvlsHttp {
    param(
        [Parameter(Mandatory = $true)][string]$Method,
        [Parameter(Mandatory = $true)][string]$Url,
        [string]$Body = '',
        [string]$ContentType = '',
        [hashtable]$Headers = @{},
        [System.Net.CookieContainer]$Cookies = $null,
        [int]$TimeoutMilliseconds = 30000
    )

    $request = [System.Net.HttpWebRequest]::Create($Url)
    $request.Method = $Method
    $request.AllowAutoRedirect = $false
    $request.Timeout = $TimeoutMilliseconds
    $request.ReadWriteTimeout = $TimeoutMilliseconds
    $request.KeepAlive = $false
    $request.Proxy = $null
    if ($null -ne $Cookies) {
        $request.CookieContainer = $Cookies
    }
    foreach ($key in $Headers.Keys) {
        $request.Headers[[string]$key] = [string]$Headers[$key]
    }

    if ($Method -ne 'GET' -and $Method -ne 'HEAD') {
        if ($ContentType -ne '') {
            $request.ContentType = $ContentType
        }
        $bodyBytes = [System.Text.Encoding]::UTF8.GetBytes($Body)
        $request.ContentLength = $bodyBytes.Length
        $requestStream = $request.GetRequestStream()
        try {
            if ($bodyBytes.Length -gt 0) {
                $requestStream.Write($bodyBytes, 0, $bodyBytes.Length)
            }
        } finally {
            $requestStream.Close()
        }
    }

    $response = $null
    try {
        $response = [System.Net.HttpWebResponse]$request.GetResponse()
    } catch [System.Net.WebException] {
        if ($null -ne $_.Exception.Response) {
            $response = [System.Net.HttpWebResponse]$_.Exception.Response
        } else {
            throw
        }
    }

    try {
        $statusCode = [int]$response.StatusCode
        $location = ''
        if ($null -ne $response.Headers['Location']) {
            $location = [string]$response.Headers['Location']
        }
        $bodyText = ''
        $stream = $response.GetResponseStream()
        if ($null -ne $stream) {
            try {
                $memory = New-Object System.IO.MemoryStream
                try {
                    $stream.CopyTo($memory)
                    $bodyText = [System.Text.Encoding]::UTF8.GetString($memory.ToArray())
                } finally {
                    $memory.Dispose()
                }
            } finally {
                $stream.Dispose()
            }
        }
        return [pscustomobject]@{
            StatusCode = $statusCode
            Location   = $location
            Body       = $bodyText
        }
    } finally {
        $response.Close()
    }
}

function Invoke-MysqlQuery {
    param(
        [AllowNull()][AllowEmptyString()][string]$OptionFile,
        [AllowEmptyString()][string]$Sql = '',
        [int]$TimeoutMilliseconds = 60000
    )
    if ([string]::IsNullOrWhiteSpace($OptionFile)) {
        $message = 'Temporary MySQL option file is unavailable.'
        return [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = $message; Text = $message }
    }
    $defaultsArgument = '--defaults-extra-file=' + $OptionFile
    $arguments = @($defaultsArgument, '--connect-timeout=5', '-N', '-B')
    return Invoke-Process -FilePath $script:MysqlExe -ArgumentList $arguments -StandardInput $Sql -TimeoutMilliseconds $TimeoutMilliseconds
}

function ConvertTo-SqlLiteral {
    param([AllowNull()][AllowEmptyString()][string]$Value)
    if ($null -eq $Value) {
        $Value = ''
    }
    return "'" + $Value.Replace('\', '\\').Replace("'", "''") + "'"
}

function Get-ShiftInfo {
    $jakartaNow = [DateTime]::UtcNow.AddHours(7)
    $hourMinute = [int]$jakartaNow.ToString('HHmm')
    $shift = 3
    $column = 'shift_tiga'
    if ($hourMinute -ge 700 -and $hourMinute -lt 1500) {
        $shift = 1
        $column = 'shift_satu'
    } elseif ($hourMinute -ge 1500 -and $hourMinute -lt 2300) {
        $shift = 2
        $column = 'shift_dua'
    }
    return [ordered]@{
        Shift       = $shift
        Column      = $column
        Today       = $jakartaNow.ToString('yyyy-MM-dd')
        HourMinute = $hourMinute
    }
}

function Test-NumericValue {
    param($Value)
    if ($null -eq $Value) {
        return $false
    }
    return ($Value -is [int] -or $Value -is [long] -or $Value -is [double] -or $Value -is [decimal] -or $Value -is [single])
}

function Test-FailClosedBehavior {
    param([string]$TargetServerEnvPath, [string]$TargetBaseUrl)

    $hiddenPath = $TargetServerEnvPath + '.verify-hidden-' + [System.Guid]::NewGuid().ToString('N')
    $moved = $false
    $statusCode = 0
    $leak = ''
    $requestError = ''
    $restoreError = ''

    try {
        [System.IO.File]::Move($TargetServerEnvPath, $hiddenPath)
        $moved = $true

        $response = Invoke-UvlsHttp -Method 'GET' -Url ($TargetBaseUrl + '/login.php')
        $statusCode = [int]$response.StatusCode
        $pattern = '(?i)(mysqli|SQLSTATE|Access denied|Unknown database|Database connection failed|Database configuration error|DB_HOST|DB_USER|DB_PASS|DB_NAME)'
        $match = [System.Text.RegularExpressions.Regex]::Match($response.Body, $pattern)
        if ($match.Success) {
            $leak = $match.Value
        }
    } catch {
        $requestError = $_.Exception.Message
    } finally {
        if ($moved) {
            try {
                if (Test-Path -LiteralPath $hiddenPath -PathType Leaf) {
                    [System.IO.File]::Move($hiddenPath, $TargetServerEnvPath)
                }
            } catch {
                $restoreError = $_.Exception.Message
            }
        }
    }

    if ($restoreError -ne '') {
        if ($requestError -ne '') {
            return New-CheckResult -Ok $false -Detail ('request error: ' + $requestError + '; restore error: ' + $restoreError)
        }
        return New-CheckResult -Ok $false -Detail ('status=' + $statusCode + '; restore error: ' + $restoreError)
    }
    if ($requestError -ne '') {
        return New-CheckResult -Ok $false -Detail ('request error: ' + $requestError)
    }
    if ($statusCode -ne 500) {
        return New-CheckResult -Ok $false -Detail ('status=' + $statusCode + ' (expected 500)')
    }
    if ($leak -ne '') {
        return New-CheckResult -Ok $false -Detail ('status=500 but database error detail leaked: ' + $leak)
    }
    return New-CheckResult -Ok $true -Detail 'status=500, no database error details; server.env restored'
}

$TempToken = [System.Guid]::NewGuid().ToString('N').Substring(0, 8)
$TempUser = 'QA_WIN_' + $TempToken
$TempPassword = [System.Guid]::NewGuid().ToString('N') + [System.Guid]::NewGuid().ToString('N')
$TempPoint = 'QA_WIN_PT_' + $TempToken
$GaugeConfigPath = $AppDir + '/gauge_configs/' + $TempUser + '.json'
$ExtProbePath = $AppDir + '/__uvls_verify_ext_' + $TempToken + '.php'
$UploadPaths = New-Object System.Collections.Generic.List[string]
$AppOptionFile = ''
$FatalError = ''
$CleanupFailures = New-Object System.Collections.Generic.List[string]

Write-Host ('UVLS Windows verification - bundle: ' + $BundleRoot)
Write-Host ('Temporary QA user: ' + $TempUser + ', temporary point: ' + $TempPoint)

try {
    Invoke-Check -Name 'Bundle required files are present' -Body {
        $requiredDirectories = @(
            'app',
            'apache',
            'php',
            'mysql',
            'config',
            'runtime',
            'runtime/mysql-data',
            'runtime/logs',
            'runtime/sessions',
            'runtime/temp',
            'runtime/pids',
            'runtime/backups',
            'scripts',
            'scripts/sql',
            'scripts/fixtures',
            'scripts/templates',
            'installer'
        )
        $requiredFiles = @(
            'VERSION.txt',
            'app/gauge_api.php',
            'app/koneksi.php',
            'app/login.php',
            'app/proses-login.php',
            'app/index.php',
            'app/testing.php',
            'app/data-readings.php',
            'app/data-templates.php',
            'app/rekapdata.php',
            'app/inputdata.php',
            'app/save_gauge_config.php',
            'app/load_gauge_config.php',
            'app/api/receive_reading.php',
            'app/export_bydate_excel.php',
            'app/export_by_point_excel.php',
            'app/export_recent_excel.php',
            'app/get_chart_data.php',
            'config/env.php',
            'config/server.env',
            'config/my.ini',
            'config/httpd.conf',
            'config/edge-cert.pem',
            'php/php.exe',
            'php/php.ini',
            'apache/bin/httpd.exe',
            'mysql/bin/mysqld.exe',
            'mysql/bin/mysql.exe',
            'mysql/bin/mysqladmin.exe',
            'scripts/lib.ps1',
            'scripts/start.ps1',
            'scripts/stop.ps1',
            'scripts/status.ps1',
            'scripts/verify.ps1',
            'scripts/check-edge.php',
            'scripts/sql/fbd_storage.sql',
            'scripts/fixtures/gauge.jpg',
            'scripts/templates/env.php',
            'scripts/templates/server.env.template',
            'scripts/templates/httpd.conf.template',
            'scripts/templates/my.ini.template',
            'scripts/templates/php.ini.template'
        )

        $missing = @()
        foreach ($relativeDir in $requiredDirectories) {
            if (-not (Test-Path -LiteralPath ($BundleRoot + '/' + $relativeDir) -PathType Container)) {
                $missing += ($relativeDir + '/')
            }
        }
        foreach ($relativeFile in $requiredFiles) {
            if (-not (Test-Path -LiteralPath ($BundleRoot + '/' + $relativeFile) -PathType Leaf)) {
                $missing += $relativeFile
            }
        }
        if ($missing.Count -gt 0) {
            return New-CheckResult -Ok $false -Detail ('missing: ' + ($missing -join ', '))
        }
        return New-CheckResult -Ok $true -Detail ('directories=' + $requiredDirectories.Count + ', files=' + $requiredFiles.Count)
    }

    Invoke-Check -Name 'Forbidden app files are absent (app/.env, app/phpinfo.php, app/*.bak*)' -Body {
        $found = @()
        if (Test-Path -LiteralPath ($AppDir + '/.env')) {
            $found += 'app/.env'
        }
        if (Test-Path -LiteralPath ($AppDir + '/phpinfo.php')) {
            $found += 'app/phpinfo.php'
        }
        if (Test-Path -LiteralPath $AppDir -PathType Container) {
            $bakFiles = @(Get-ChildItem -LiteralPath $AppDir -Filter '*.bak*' -File -Recurse -Force -ErrorAction SilentlyContinue)
            foreach ($bakFile in $bakFiles) {
                $relative = $bakFile.FullName.Replace('\', '/')
                $prefix = $AppDir.Replace('\', '/') + '/'
                if ($relative.StartsWith($prefix)) {
                    $found += $relative.Substring($prefix.Length)
                } else {
                    $found += $bakFile.Name
                }
            }
        }
        if ($found.Count -gt 0) {
            return New-CheckResult -Ok $false -Detail ('forbidden files present: ' + ($found -join ', '))
        }
        return New-CheckResult -Ok $true -Detail 'app/.env, app/phpinfo.php, app/*.bak* not present'
    }

    $RequiredEnvKeys = @('DB_HOST', 'DB_PORT', 'DB_NAME', 'DB_USER', 'DB_PASS', 'EDGE_API_KEY', 'GAUGE_API_URL', 'GAUGE_API_CA_FILE')

    Invoke-Check -Name 'config/server.env has non-empty required keys' -Body {
        $missingKeys = @()
        foreach ($keyName in $RequiredEnvKeys) {
            $keyValue = Get-EnvValue -Values $EnvValues -Key $keyName
            if ([string]::IsNullOrWhiteSpace($keyValue)) {
                $missingKeys += $keyName
            }
        }
        if ($missingKeys.Count -gt 0) {
            return New-CheckResult -Ok $false -Detail ('empty or missing: ' + ($missingKeys -join ', '))
        }
        return New-CheckResult -Ok $true -Detail ($RequiredEnvKeys -join ', ')
    }

    Invoke-Check -Name 'config/server.env sets DB_PORT=3310' -Body {
        $dbPortValue = Get-EnvValue -Values $EnvValues -Key 'DB_PORT'
        if ($dbPortValue -ne '3310') {
            return New-CheckResult -Ok $false -Detail ('DB_PORT=' + $dbPortValue + ' (expected 3310)')
        }
        return New-CheckResult -Ok $true -Detail 'DB_PORT=3310'
    }

    Invoke-Check -Name 'GAUGE_API_CA_FILE exists' -Body {
        $caFileValue = Get-EnvValue -Values $EnvValues -Key 'GAUGE_API_CA_FILE'
        if ([string]::IsNullOrWhiteSpace($caFileValue)) {
            return New-CheckResult -Ok $false -Detail 'GAUGE_API_CA_FILE is empty'
        }
        if (-not (Test-Path -LiteralPath $caFileValue -PathType Leaf)) {
            return New-CheckResult -Ok $false -Detail ('file not found: ' + $caFileValue)
        }
        return New-CheckResult -Ok $true -Detail $caFileValue
    }

    $edgeKeyValue = Get-EnvValue -Values $EnvValues -Key 'EDGE_API_KEY'
    if ($edgeKeyValue -eq 'changeme') {
        Add-Warn -Message 'EDGE_API_KEY is the default value changeme; replace it before production use'
    }

    Invoke-Check -Name 'Fail-closed: missing config/server.env returns HTTP 500 without database error details' -Body {
        return Test-FailClosedBehavior -TargetServerEnvPath $ServerEnvPath -TargetBaseUrl $BaseUrl
    }

    Invoke-Check -Name 'php.exe -c php.ini -m loads mysqli, curl, fileinfo, openssl' -Body {
        $moduleResult = Invoke-Process -FilePath $PhpExePath -ArgumentList @('-c', $PhpIniPath, '-m')
        $moduleLines = @($moduleResult.StdOut -split '\r?\n' | ForEach-Object { $_.Trim() })
        $missingModules = @()
        foreach ($moduleName in @('mysqli', 'curl', 'fileinfo', 'openssl')) {
            if (-not ($moduleLines -contains $moduleName)) {
                $missingModules += $moduleName
            }
        }
        if ($moduleResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('php.exe exit code ' + $moduleResult.ExitCode + ': ' + $moduleResult.Text)
        }
        if ($missingModules.Count -gt 0) {
            return New-CheckResult -Ok $false -Detail ('missing modules: ' + ($missingModules -join ', '))
        }
        return New-CheckResult -Ok $true -Detail 'mysqli, curl, fileinfo, openssl'
    }

    Invoke-Check -Name 'Apache SAPI HTTP probe loads mysqli, curl, fileinfo, openssl and curl_init()' -Body {
        $probePhp = @'
<?php
header('Content-Type: application/json');
echo json_encode(array(
    'sapi' => php_sapi_name(),
    'mysqli' => extension_loaded('mysqli'),
    'curl' => extension_loaded('curl'),
    'fileinfo' => extension_loaded('fileinfo'),
    'openssl' => extension_loaded('openssl'),
    'curl_init' => function_exists('curl_init')
));
'@
        try {
            [System.IO.File]::WriteAllText($ExtProbePath, $probePhp, (New-Object System.Text.ASCIIEncoding))
            $probeResponse = Invoke-UvlsHttp -Method 'GET' -Url ($BaseUrl + '/__uvls_verify_ext_' + $TempToken + '.php')
            $probeStatus = [string]$probeResponse.StatusCode
            $probeBody = [string]$probeResponse.Body
            if ($probeResponse.StatusCode -ne 200) {
                return New-CheckResult -Ok $false -Detail ('status=' + $probeStatus + '; body=' + $probeBody)
            }
            $probeJson = $null
            try {
                $probeJson = $probeBody | ConvertFrom-Json
            } catch {
                return New-CheckResult -Ok $false -Detail ('invalid JSON; status=' + $probeStatus + '; body=' + $probeBody)
            }
            if ($null -eq $probeJson -or -not ($probeJson -is [System.Management.Automation.PSCustomObject])) {
                return New-CheckResult -Ok $false -Detail ('JSON is not an object; status=' + $probeStatus + '; body=' + $probeBody)
            }
            $probeProblems = @()
            if ([string]$probeJson.sapi -ne 'apache2handler') {
                $probeProblems += ('sapi=' + [string]$probeJson.sapi)
            }
            foreach ($probeExt in @('mysqli', 'curl', 'fileinfo', 'openssl')) {
                if ($probeJson.$probeExt -ne $true) {
                    $probeProblems += ($probeExt + '=' + [string]$probeJson.$probeExt)
                }
            }
            if ($probeJson.curl_init -ne $true) {
                $probeProblems += ('curl_init=' + [string]$probeJson.curl_init)
            }
            if ($probeProblems.Count -gt 0) {
                return New-CheckResult -Ok $false -Detail ('status=' + $probeStatus + '; body=' + $probeBody + '; problems=' + ($probeProblems -join ', '))
            }
            return New-CheckResult -Ok $true -Detail ('status=200; body=' + $probeBody)
        } finally {
            Remove-TempFile -Path $ExtProbePath
        }
    }

    Invoke-Check -Name 'PHP timezone is Asia/Jakarta' -Body {
        $valueResult = Invoke-PhpCode -Code 'echo date_default_timezone_get();' -DisableAutoPrepend
        if ($valueResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('php.exe exit code ' + $valueResult.ExitCode + ': ' + $valueResult.Text)
        }
        $timezoneValue = $valueResult.StdOut.Trim()
        if ($timezoneValue -ne 'Asia/Jakarta') {
            return New-CheckResult -Ok $false -Detail ('value=' + $timezoneValue + ' (expected Asia/Jakarta)')
        }
        return New-CheckResult -Ok $true -Detail 'Asia/Jakarta'
    }

    Invoke-Check -Name 'PHP mysqli.default_port is 3310' -Body {
        $valueResult = Invoke-PhpCode -Code "echo ini_get('mysqli.default_port');" -DisableAutoPrepend
        if ($valueResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('php.exe exit code ' + $valueResult.ExitCode + ': ' + $valueResult.Text)
        }
        $portValue = $valueResult.StdOut.Trim()
        if ($portValue -ne '3310') {
            return New-CheckResult -Ok $false -Detail ('value=' + $portValue + ' (expected 3310)')
        }
        return New-CheckResult -Ok $true -Detail '3310'
    }

    Invoke-Check -Name 'PHP upload_max_filesize is 10M' -Body {
        $valueResult = Invoke-PhpCode -Code "echo ini_get('upload_max_filesize');" -DisableAutoPrepend
        if ($valueResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('php.exe exit code ' + $valueResult.ExitCode + ': ' + $valueResult.Text)
        }
        $settingValue = $valueResult.StdOut.Trim()
        if ($settingValue -ne '10M') {
            return New-CheckResult -Ok $false -Detail ('value=' + $settingValue + ' (expected 10M)')
        }
        return New-CheckResult -Ok $true -Detail '10M'
    }

    Invoke-Check -Name 'PHP post_max_size is 12M' -Body {
        $valueResult = Invoke-PhpCode -Code "echo ini_get('post_max_size');" -DisableAutoPrepend
        if ($valueResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('php.exe exit code ' + $valueResult.ExitCode + ': ' + $valueResult.Text)
        }
        $settingValue = $valueResult.StdOut.Trim()
        if ($settingValue -ne '12M') {
            return New-CheckResult -Ok $false -Detail ('value=' + $settingValue + ' (expected 12M)')
        }
        return New-CheckResult -Ok $true -Detail '12M'
    }

    Invoke-Check -Name 'PHP max_execution_time is 60' -Body {
        if (-not (Test-Path -LiteralPath $PhpIniPath -PathType Leaf)) {
            return New-CheckResult -Ok $false -Detail ('not found: ' + $PhpIniPath)
        }
        $iniContent = [System.IO.File]::ReadAllText($PhpIniPath, [System.Text.Encoding]::UTF8)
        $matches = [System.Text.RegularExpressions.Regex]::Matches($iniContent, '(?im)^\s*max_execution_time\s*=\s*"?([0-9]+)"?')
        if ($matches.Count -eq 0) {
            return New-CheckResult -Ok $false -Detail 'max_execution_time setting not found in php.ini'
        }
        $settingValue = $matches[$matches.Count - 1].Groups[1].Value
        if ($settingValue -ne '60') {
            return New-CheckResult -Ok $false -Detail ('value=' + $settingValue + ' (expected 60)')
        }
        return New-CheckResult -Ok $true -Detail '60 (from php.ini; PHP CLI SAPI forces runtime max_execution_time=0)'
    }

    Invoke-Check -Name 'httpd.exe -t -f config/httpd.conf exits 0' -Body {
        $httpdResult = Invoke-Process -FilePath $HttpdExePath -ArgumentList @('-t', '-f', $HttpdConfPath)
        if ($httpdResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('exit code ' + $httpdResult.ExitCode + ': ' + $httpdResult.Text)
        }
        return New-CheckResult -Ok $true -Detail ('exit code 0: ' + $httpdResult.Text)
    }

    Invoke-Check -Name 'status.ps1 exits 0' -Body {
        if (-not (Test-Path -LiteralPath $StatusScriptPath -PathType Leaf)) {
            return New-CheckResult -Ok $false -Detail ('not found: ' + $StatusScriptPath)
        }
        $statusOutput = ''
        $statusExitCode = 1
        $previousErrorAction = $ErrorActionPreference
        try {
            $ErrorActionPreference = 'Continue'
            $statusOutput = (& $StatusScriptPath 2>&1 | Out-String)
            $statusExitCode = $LASTEXITCODE
        } catch {
            return New-CheckResult -Ok $false -Detail ('exception: ' + $_.Exception.Message)
        } finally {
            $ErrorActionPreference = $previousErrorAction
        }
        if ($statusExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('exit code ' + $statusExitCode + ': ' + $statusOutput.Trim())
        }
        return New-CheckResult -Ok $true -Detail 'exit code 0'
    }

    Invoke-Check -Name 'MySQL listens only on 127.0.0.1:3310' -Body {
        $owners = @()
        $probeError = ''
        try {
            $ownerResult = Get-PortOwner -Port 3310
            if ($null -ne $ownerResult) {
                $owners = @($ownerResult)
            }
        } catch {
            $probeError = $_.Exception.Message
        }
        if ($probeError -ne '') {
            return New-CheckResult -Ok $false -Detail ('probe error: ' + $probeError)
        }
        if ($owners.Count -eq 0) {
            return New-CheckResult -Ok $false -Detail 'no listener found on port 3310'
        }
        $addresses = @()
        $unexpected = @()
        foreach ($owner in $owners) {
            $entry = [string]$owner.LocalAddress + ':' + [string]$owner.LocalPort
            $addresses += $entry
            if ([string]$owner.LocalAddress -ne '127.0.0.1' -or [int]$owner.LocalPort -ne 3310) {
                $unexpected += $entry
            }
        }
        $uniqueAddresses = @($addresses | Select-Object -Unique)
        if ($unexpected.Count -gt 0) {
            return New-CheckResult -Ok $false -Detail ('listeners=' + ($uniqueAddresses -join ', ') + '; unexpected=' + ($unexpected -join ', '))
        }
        return New-CheckResult -Ok $true -Detail ('listeners=' + ($uniqueAddresses -join ', '))
    }

    Invoke-Check -Name 'MySQL root login with default password is rejected' -Body {
        $tempOptionFile = ''
        try {
            $tempOptionFile = New-TempClientOptionFile -User 'root' -Password 'uvls123' -HostName '127.0.0.1' -Port 3310
            $loginResult = Invoke-MysqlQuery -OptionFile $tempOptionFile -Sql 'SELECT 1;'
            if ($loginResult.ExitCode -eq 0) {
                return New-CheckResult -Ok $false -Detail 'root login with default password succeeded'
            }
            $connectError = ($loginResult.StdOut + "`n" + $loginResult.StdErr) -match "(?i)(can't connect|cannot connect|connection refused|unknown mysql server host|timed out)"
            if ($connectError) {
                return New-CheckResult -Ok $false -Detail 'MySQL was not reachable while testing root login'
            }
            return New-CheckResult -Ok $true -Detail ('rejected; mysql exit code ' + $loginResult.ExitCode)
        } finally {
            Remove-TempFile -Path $tempOptionFile
        }
    }

    Invoke-Check -Name 'MySQL root login with empty password is rejected' -Body {
        $tempOptionFile = ''
        try {
            $tempOptionFile = New-TempClientOptionFile -User 'root' -Password '' -HostName '127.0.0.1' -Port 3310
            $loginResult = Invoke-MysqlQuery -OptionFile $tempOptionFile -Sql 'SELECT 1;'
            if ($loginResult.ExitCode -eq 0) {
                return New-CheckResult -Ok $false -Detail 'root login with empty password succeeded'
            }
            $connectError = ($loginResult.StdOut + "`n" + $loginResult.StdErr) -match "(?i)(can't connect|cannot connect|connection refused|unknown mysql server host|timed out)"
            if ($connectError) {
                return New-CheckResult -Ok $false -Detail 'MySQL was not reachable while testing root login'
            }
            return New-CheckResult -Ok $true -Detail ('rejected; mysql exit code ' + $loginResult.ExitCode)
        } finally {
            Remove-TempFile -Path $tempOptionFile
        }
    }

    try {
        $AppOptionFile = New-TempClientOptionFile -User (Get-EnvValue -Values $EnvValues -Key 'DB_USER') -Password (Get-EnvValue -Values $EnvValues -Key 'DB_PASS') -HostName '127.0.0.1' -Port 3310 -Database (Get-EnvValue -Values $EnvValues -Key 'DB_NAME')
    } catch {
        $AppOptionFile = ''
        Add-Fail -Message 'Temporary MySQL option file created for app connection' -Detail $_.Exception.Message
    }

    Invoke-Check -Name 'MySQL sheetsatu.image_path column exists' -Body {
        $columnResult = Invoke-MysqlQuery -OptionFile $AppOptionFile -Sql "SHOW COLUMNS FROM sheetsatu LIKE 'image_path';"
        if ($columnResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('mysql exit code ' + $columnResult.ExitCode + ': ' + $columnResult.Text)
        }
        $hasColumn = ($columnResult.StdOut -match '(?m)^image_path(\t|\r?$)')
        if (-not $hasColumn) {
            return New-CheckResult -Ok $false -Detail 'image_path column not found in sheetsatu'
        }
        return New-CheckResult -Ok $true -Detail 'sheetsatu.image_path found'
    }

    Invoke-Check -Name 'App DB connection SELECT @@session.time_zone returns +07:00' -Body {
        $appTimezoneCode = @'
$envFile = getenv('UVLS_VERIFY_ENV');
$koneksiFile = getenv('UVLS_VERIFY_KONEKSI');
require $envFile;
require $koneksiFile;
$result = mysqli_query($koneksi, 'SELECT @@session.time_zone');
if (!$result) {
    fwrite(STDERR, 'query failed: ' . mysqli_error($koneksi));
    exit(1);
}
$row = mysqli_fetch_row($result);
echo (string) $row[0];
'@
        $timezoneResult = Invoke-PhpCode -Code $appTimezoneCode -DisableAutoPrepend -EnvironmentOverrides @{ UVLS_VERIFY_ENV = $EnvPhpPath; UVLS_VERIFY_KONEKSI = $AppKoneksiPath }
        if ($timezoneResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('php.exe exit code ' + $timezoneResult.ExitCode + ': ' + $timezoneResult.Text)
        }
        $sessionTimezone = $timezoneResult.StdOut.Trim()
        if ($sessionTimezone -ne '+07:00') {
            return New-CheckResult -Ok $false -Detail ('value=' + $sessionTimezone + ' (expected +07:00)')
        }
        return New-CheckResult -Ok $true -Detail '+07:00'
    }

    Invoke-Check -Name 'HTTP GET /login.php returns 200 containing Masukan Username' -Body {
        $loginPage = Invoke-UvlsHttp -Method 'GET' -Url ($BaseUrl + '/login.php')
        if ($loginPage.StatusCode -ne 200) {
            return New-CheckResult -Ok $false -Detail ('status=' + $loginPage.StatusCode + ' (expected 200)')
        }
        if (-not $loginPage.Body.Contains('Masukan Username')) {
            return New-CheckResult -Ok $false -Detail 'status=200 but marker Masukan Username not found'
        }
        return New-CheckResult -Ok $true -Detail 'status=200, marker Masukan Username found'
    }

    foreach ($assetPath in @('vendor/fontawesome-free/css/all.min.css', 'css/sb-admin-2.min.css', 'js/sb-admin-2.min.js')) {
        Invoke-Check -Name ('HTTP asset /' + $assetPath + ' returns 200 with nonempty body') -Body {
            $assetResponse = Invoke-UvlsHttp -Method 'GET' -Url ($BaseUrl + '/' + $assetPath)
            if ($assetResponse.StatusCode -ne 200) {
                return New-CheckResult -Ok $false -Detail ('status=' + $assetResponse.StatusCode + ' (expected 200)')
            }
            if ($assetResponse.Body.Length -le 0) {
                return New-CheckResult -Ok $false -Detail 'status=200 but body is empty'
            }
            return New-CheckResult -Ok $true -Detail ('status=200, bytes=' + $assetResponse.Body.Length)
        }
    }

    Invoke-Check -Name 'Temporary Admin login row created' -Body {
        $insertUserSql = 'INSERT INTO login (username, password, level) VALUES (' + (ConvertTo-SqlLiteral $TempUser) + ', ' + (ConvertTo-SqlLiteral $TempPassword) + ", 'Admin');"
        $insertUserResult = Invoke-MysqlQuery -OptionFile $AppOptionFile -Sql $insertUserSql
        if ($insertUserResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('mysql exit code ' + $insertUserResult.ExitCode + ': ' + $insertUserResult.Text)
        }
        return New-CheckResult -Ok $true -Detail ('username=' + $TempUser)
    }

    $SessionCookies = New-Object System.Net.CookieContainer

    Invoke-Check -Name 'POST /proses-login.php logs in the temporary Admin user' -Body {
        $loginBody = 'username=' + [System.Uri]::EscapeDataString($TempUser) + '&password=' + [System.Uri]::EscapeDataString($TempPassword) + '&login=Login'
        $loginResponse = Invoke-UvlsHttp -Method 'POST' -Url ($BaseUrl + '/proses-login.php') -Body $loginBody -ContentType 'application/x-www-form-urlencoded' -Cookies $SessionCookies
        $location = [string]$loginResponse.Location
        if ($loginResponse.StatusCode -ne 302 -and $loginResponse.StatusCode -ne 303) {
            return New-CheckResult -Ok $false -Detail ('status=' + $loginResponse.StatusCode + ' (expected 302)')
        }
        if (-not ($location -match 'index\.php')) {
            return New-CheckResult -Ok $false -Detail ('status=' + $loginResponse.StatusCode + ', unexpected Location=' + $location)
        }
        return New-CheckResult -Ok $true -Detail ('status=' + $loginResponse.StatusCode + ', Location=' + $location)
    }

    foreach ($pagePath in @('/index.php', '/testing.php', '/data-readings.php', '/data-templates.php', '/rekapdata.php', '/inputdata.php')) {
        Invoke-Check -Name ('HTTP GET ' + $pagePath + ' returns 200 with Admin session') -Body {
            $pageResponse = Invoke-UvlsHttp -Method 'GET' -Url ($BaseUrl + $pagePath) -Cookies $SessionCookies
            if ($pageResponse.StatusCode -ne 200) {
                return New-CheckResult -Ok $false -Detail ('status=' + $pageResponse.StatusCode + ' (expected 200)')
            }
            return New-CheckResult -Ok $true -Detail 'status=200'
        }
    }

    Invoke-Check -Name 'save_gauge_config.php/load_gauge_config.php round-trip JSON and create app/gauge_configs/<tempuser>.json' -Body {
        $probeJson = '{"qa_probe":"' + $TempUser + '","value":42}'
        $saveResponse = Invoke-UvlsHttp -Method 'POST' -Url ($BaseUrl + '/save_gauge_config.php') -Body $probeJson -ContentType 'application/json' -Cookies $SessionCookies
        if ($saveResponse.StatusCode -ne 200) {
            return New-CheckResult -Ok $false -Detail ('save status=' + $saveResponse.StatusCode + ' (expected 200)')
        }
        $saveJson = $null
        try {
            $saveJson = $saveResponse.Body | ConvertFrom-Json
        } catch {
            return New-CheckResult -Ok $false -Detail ('save response is not JSON: ' + $saveResponse.Body)
        }
        if ($saveJson.saved -ne $true) {
            return New-CheckResult -Ok $false -Detail ('save response saved=' + [string]$saveJson.saved)
        }
        if (-not (Test-Path -LiteralPath $GaugeConfigPath -PathType Leaf)) {
            return New-CheckResult -Ok $false -Detail ('config file not found: ' + $GaugeConfigPath)
        }
        $savedContent = [System.IO.File]::ReadAllText($GaugeConfigPath).Trim()
        if ($savedContent -ne $probeJson) {
            return New-CheckResult -Ok $false -Detail 'saved file content does not match posted JSON'
        }
        $loadResponse = Invoke-UvlsHttp -Method 'GET' -Url ($BaseUrl + '/load_gauge_config.php') -Cookies $SessionCookies
        if ($loadResponse.StatusCode -ne 200) {
            return New-CheckResult -Ok $false -Detail ('load status=' + $loadResponse.StatusCode + ' (expected 200)')
        }
        if ($loadResponse.Body.Trim() -ne $probeJson) {
            return New-CheckResult -Ok $false -Detail 'load response does not match posted JSON'
        }
        return New-CheckResult -Ok $true -Detail ('file=' + $GaugeConfigPath + ', round-trip matched')
    }

    Invoke-Check -Name 'POST /api/receive_reading.php with wrong Bearer returns 401' -Body {
        $body = '{"point":"' + $TempPoint + '","value":1.5}'
        $response = Invoke-UvlsHttp -Method 'POST' -Url ($BaseUrl + '/api/receive_reading.php') -Headers @{ Authorization = 'Bearer invalid-qa-key' } -Body $body -ContentType 'application/json'
        if ($response.StatusCode -ne 401) {
            return New-CheckResult -Ok $false -Detail ('status=' + $response.StatusCode + ' (expected 401)')
        }
        return New-CheckResult -Ok $true -Detail 'status=401'
    }

    Invoke-Check -Name 'POST /api/receive_reading.php with missing Bearer returns 401' -Body {
        $body = '{"point":"' + $TempPoint + '","value":1.5}'
        $response = Invoke-UvlsHttp -Method 'POST' -Url ($BaseUrl + '/api/receive_reading.php') -Body $body -ContentType 'application/json'
        if ($response.StatusCode -ne 401) {
            return New-CheckResult -Ok $false -Detail ('status=' + $response.StatusCode + ' (expected 401)')
        }
        return New-CheckResult -Ok $true -Detail 'status=401'
    }

    $EdgeKey = Get-EnvValue -Values $EnvValues -Key 'EDGE_API_KEY'

    Invoke-Check -Name 'GET /api/receive_reading.php with valid Bearer returns 405' -Body {
        $response = Invoke-UvlsHttp -Method 'GET' -Url ($BaseUrl + '/api/receive_reading.php') -Headers @{ Authorization = ('Bearer ' + $EdgeKey) }
        if ($response.StatusCode -ne 405) {
            return New-CheckResult -Ok $false -Detail ('status=' + $response.StatusCode + ' (expected 405)')
        }
        return New-CheckResult -Ok $true -Detail 'status=405'
    }

    Invoke-Check -Name 'POST /api/receive_reading.php with malformed JSON returns 400' -Body {
        $response = Invoke-UvlsHttp -Method 'POST' -Url ($BaseUrl + '/api/receive_reading.php') -Headers @{ Authorization = ('Bearer ' + $EdgeKey) } -Body ('{"point":"' + $TempPoint + '","value":') -ContentType 'application/json'
        if ($response.StatusCode -ne 400) {
            return New-CheckResult -Ok $false -Detail ('status=' + $response.StatusCode + ' (expected 400)')
        }
        return New-CheckResult -Ok $true -Detail 'status=400'
    }

    $script:ValidReadingJson = $null
    $ShiftBeforeIngest = Get-ShiftInfo

    Invoke-Check -Name 'POST /api/receive_reading.php with valid Bearer and base64 fixture JPEG returns status=ok with shift, point, value, image' -Body {
        $fixtureFile = $BundleRoot + '/scripts/fixtures/gauge.jpg'
        if (-not (Test-Path -LiteralPath $fixtureFile -PathType Leaf)) {
            return New-CheckResult -Ok $false -Detail ('fixture not found: ' + $fixtureFile)
        }
        $fixtureBase64 = [Convert]::ToBase64String([System.IO.File]::ReadAllBytes($fixtureFile))
        $readingBody = '{"point":"' + $TempPoint + '","value":5.25,"angle":123.4,"unit":"bar","min":0,"max":10,"annotated_image":"' + $fixtureBase64 + '"}'
        $response = Invoke-UvlsHttp -Method 'POST' -Url ($BaseUrl + '/api/receive_reading.php') -Headers @{ Authorization = ('Bearer ' + $EdgeKey) } -Body $readingBody -ContentType 'application/json'
        if ($response.StatusCode -ne 200) {
            return New-CheckResult -Ok $false -Detail ('status=' + $response.StatusCode + ' (expected 200): ' + $response.Body)
        }
        $json = $null
        try {
            $json = $response.Body | ConvertFrom-Json
        } catch {
            return New-CheckResult -Ok $false -Detail ('response is not JSON: ' + $response.Body)
        }
        $script:ValidReadingJson = $json
        if ([string]$json.status -ne 'ok') {
            return New-CheckResult -Ok $false -Detail ('status=' + [string]$json.status + ' (expected ok)')
        }
        if (-not (Test-NumericValue $json.shift)) {
            return New-CheckResult -Ok $false -Detail 'shift is not numeric'
        }
        $shiftNow = Get-ShiftInfo
        $expectedShifts = @($ShiftBeforeIngest.Shift, $shiftNow.Shift) | Select-Object -Unique
        if (-not ($expectedShifts -contains [int]$json.shift)) {
            return New-CheckResult -Ok $false -Detail ('shift=' + [string]$json.shift + ' does not match expected Asia/Jakarta shift ' + ($expectedShifts -join '/'))
        }
        if ([string]$json.point -ne $TempPoint) {
            return New-CheckResult -Ok $false -Detail ('point=' + [string]$json.point + ' (expected ' + $TempPoint + ')')
        }
        if (-not (Test-NumericValue $json.value) -or [Math]::Abs([double]$json.value - 5.25) -gt 0.001) {
            return New-CheckResult -Ok $false -Detail ('value=' + [string]$json.value + ' (expected 5.25)')
        }
        $imagePath = [string]$json.image
        if ($imagePath -notmatch '^uploads/[A-Za-z0-9._-]+$') {
            return New-CheckResult -Ok $false -Detail ('unexpected image path: ' + $imagePath)
        }
        if (-not $UploadPaths.Contains($imagePath)) {
            $UploadPaths.Add($imagePath)
        }
        return New-CheckResult -Ok $true -Detail ('status=ok, shift=' + [string]$json.shift + ', point=' + [string]$json.point + ', value=' + [string]$json.value + ', image=' + $imagePath)
    }

    Invoke-Check -Name 'Edge ingestion saved the uploads/ file' -Body {
        if ($null -eq $script:ValidReadingJson) {
            return New-CheckResult -Ok $false -Detail 'no valid ingestion response was recorded'
        }
        $imagePath = [string]$script:ValidReadingJson.image
        $fullUploadPath = $AppDir + '/' + $imagePath
        if (-not (Test-Path -LiteralPath $fullUploadPath -PathType Leaf)) {
            return New-CheckResult -Ok $false -Detail ('file not found: ' + $fullUploadPath)
        }
        $fileLength = (Get-Item -LiteralPath $fullUploadPath).Length
        if ($fileLength -le 0) {
            return New-CheckResult -Ok $false -Detail ('file is empty: ' + $fullUploadPath)
        }
        return New-CheckResult -Ok $true -Detail ('file=' + $imagePath + ', bytes=' + $fileLength)
    }

    Invoke-Check -Name 'Edge ingestion recorded row with image_path and matches Asia/Jakarta shift' -Body {
        if ($null -eq $script:ValidReadingJson) {
            return New-CheckResult -Ok $false -Detail 'no valid ingestion response was recorded'
        }
        $imagePath = [string]$script:ValidReadingJson.image
        $shiftInfo = Get-ShiftInfo
        $rowResult = Invoke-MysqlQuery -OptionFile $AppOptionFile -Sql ("SELECT IFNULL(shift_satu,'NULL'), IFNULL(shift_dua,'NULL'), IFNULL(shift_tiga,'NULL'), IFNULL(image_path,'NULL'), IFNULL(tanggal,'NULL') FROM sheetsatu WHERE point = " + (ConvertTo-SqlLiteral $TempPoint) + ' ORDER BY id DESC LIMIT 1;')
        if ($rowResult.ExitCode -ne 0) {
            return New-CheckResult -Ok $false -Detail ('mysql exit code ' + $rowResult.ExitCode + ': ' + $rowResult.Text)
        }
        $rowLines = @($rowResult.StdOut -split '\r?\n' | Where-Object { $_.Trim().Length -gt 0 })
        if ($rowLines.Count -eq 0) {
            return New-CheckResult -Ok $false -Detail ('no row found for point ' + $TempPoint)
        }
        $parts = $rowLines[0] -split "`t"
        if ($parts.Count -lt 5) {
            return New-CheckResult -Ok $false -Detail ('unexpected row columns: ' + $rowLines[0])
        }
        if ($parts[4] -ne $shiftInfo.Today) {
            return New-CheckResult -Ok $false -Detail ('tanggal=' + $parts[4] + ' (expected ' + $shiftInfo.Today + ')')
        }
        if ($parts[3] -ne $imagePath) {
            return New-CheckResult -Ok $false -Detail ('image_path=' + $parts[3] + ' (expected ' + $imagePath + ')')
        }
        $expectedIndex = [int]$shiftInfo.Shift - 1
        $shiftValue = $parts[$expectedIndex]
        $numericOk = $false
        if ($shiftValue -ne 'NULL') {
            $parsedValue = 0.0
            if ([double]::TryParse($shiftValue, [System.Globalization.NumberStyles]::Any, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsedValue)) {
                if ([Math]::Abs($parsedValue - 5.25) -lt 0.001) {
                    $numericOk = $true
                }
            }
        }
        if (-not $numericOk) {
            return New-CheckResult -Ok $false -Detail ('shift=' + $shiftInfo.Shift + ' column value=' + $shiftValue + ' (expected 5.25)')
        }
        return New-CheckResult -Ok $true -Detail ('shift=' + $shiftInfo.Shift + ', column=' + $shiftInfo.Column + ', value=' + $shiftValue + ', image_path=' + $parts[3] + ', tanggal=' + $parts[4])
    }

    $TodayValue = (Get-ShiftInfo).Today

    foreach ($exportCheck in @(
        @{ Name = 'HTTP GET export_bydate_excel.php?tanggal_filter=<today> returns 200'; Url = $BaseUrl + '/export_bydate_excel.php?tanggal_filter=' + [System.Uri]::EscapeDataString($TodayValue) },
        @{ Name = 'HTTP GET export_by_point_excel.php?point_filter=<temp>&from_date=<today>&to_date=<today> returns 200'; Url = $BaseUrl + '/export_by_point_excel.php?point_filter=' + [System.Uri]::EscapeDataString($TempPoint) + '&from_date=' + [System.Uri]::EscapeDataString($TodayValue) + '&to_date=' + [System.Uri]::EscapeDataString($TodayValue) },
        @{ Name = 'HTTP GET export_recent_excel.php returns 200'; Url = $BaseUrl + '/export_recent_excel.php' },
        @{ Name = 'HTTP GET get_chart_data.php?start_date=<today>&end_date=<today>&point=<temp> returns 200'; Url = $BaseUrl + '/get_chart_data.php?start_date=' + [System.Uri]::EscapeDataString($TodayValue) + '&end_date=' + [System.Uri]::EscapeDataString($TodayValue) + '&point=' + [System.Uri]::EscapeDataString($TempPoint) }
    )) {
        Invoke-Check -Name $exportCheck.Name -Body {
            $exportResponse = Invoke-UvlsHttp -Method 'GET' -Url $exportCheck.Url -Cookies $SessionCookies
            if ($exportResponse.StatusCode -ne 200) {
                return New-CheckResult -Ok $false -Detail ('status=' + $exportResponse.StatusCode + ' (expected 200)')
            }
            return New-CheckResult -Ok $true -Detail ('status=200, bytes=' + $exportResponse.Body.Length)
        }
    }

    if ($SkipEdge) {
        Add-Skip -Message 'Edge check (check-edge.php) skipped because -SkipEdge was passed'
    } else {
        Invoke-Check -Name 'check-edge.php exits 0 with numeric value and angle' -Body {
            if (-not (Test-Path -LiteralPath $CheckEdgePath -PathType Leaf)) {
                return New-CheckResult -Ok $false -Detail ('not found: ' + $CheckEdgePath)
            }
            $edgeResult = Invoke-Process -FilePath $PhpExePath -ArgumentList @('-c', $PhpIniPath, $CheckEdgePath)
            if ($edgeResult.ExitCode -ne 0) {
                return New-CheckResult -Ok $false -Detail ('exit code ' + $edgeResult.ExitCode + ': ' + $edgeResult.Text)
            }
            $edgeJson = $null
            try {
                $edgeJson = $edgeResult.StdOut.Trim() | ConvertFrom-Json
            } catch {
                return New-CheckResult -Ok $false -Detail ('output is not JSON: ' + $edgeResult.StdOut)
            }
            if ($edgeJson.ok -ne $true) {
                return New-CheckResult -Ok $false -Detail ('ok=' + [string]$edgeJson.ok + ', error=' + [string]$edgeJson.error)
            }
            if (-not (Test-NumericValue $edgeJson.value)) {
                return New-CheckResult -Ok $false -Detail 'value is not numeric'
            }
            if (-not (Test-NumericValue $edgeJson.angle)) {
                return New-CheckResult -Ok $false -Detail 'angle is not numeric'
            }
            return New-CheckResult -Ok $true -Detail ('exit code 0, value=' + [string]$edgeJson.value + ', angle=' + [string]$edgeJson.angle + ', http_code=' + [string]$edgeJson.http_code)
        }
    }

    foreach ($blockedPath in @('/phpinfo.php', '/.env', '/fbd_storage.sql', '/api/receive_reading.php.bak-before-shifts', '/proses_testing.php.bak-before-shifts', '/gauge_configs/admin.json')) {
        $blockedName = 'HTTP GET ' + $blockedPath + ' returns 403 or 404'
        if ($blockedPath -eq '/phpinfo.php') {
            $blockedName = 'HTTP GET /phpinfo.php returns 403 or 404 (never 200)'
        }
        Invoke-Check -Name $blockedName -Body {
            $blockedResponse = Invoke-UvlsHttp -Method 'GET' -Url ($BaseUrl + $blockedPath)
            if ($blockedResponse.StatusCode -ne 403 -and $blockedResponse.StatusCode -ne 404) {
                return New-CheckResult -Ok $false -Detail ('status=' + $blockedResponse.StatusCode + ' (expected 403 or 404)')
            }
            return New-CheckResult -Ok $true -Detail ('status=' + $blockedResponse.StatusCode)
        }
    }

    foreach ($outsidePath in @('/config/server.env', '/scripts/sql/fbd_storage.sql', '/VERSION.txt')) {
        Invoke-Check -Name ('HTTP GET ' + $outsidePath + ' returns 404') -Body {
            $outsideResponse = Invoke-UvlsHttp -Method 'GET' -Url ($BaseUrl + $outsidePath)
            if ($outsideResponse.StatusCode -ne 404) {
                return New-CheckResult -Ok $false -Detail ('status=' + $outsideResponse.StatusCode + ' (expected 404)')
            }
            return New-CheckResult -Ok $true -Detail 'status=404'
        }
    }
} catch {
    $FatalError = $_.Exception.Message
} finally {
    try {
        if (-not [string]::IsNullOrWhiteSpace($AppOptionFile) -and (Test-Path -LiteralPath $AppOptionFile -PathType Leaf)) {
            $uploadSql = "SELECT IFNULL(image_path, '') FROM sheetsatu WHERE point = " + (ConvertTo-SqlLiteral $TempPoint) + ';'
            $uploadResult = Invoke-MysqlQuery -OptionFile $AppOptionFile -Sql $uploadSql
            if ($uploadResult.ExitCode -eq 0) {
                foreach ($line in ($uploadResult.StdOut -split '\r?\n')) {
                    $candidate = $line.Trim()
                    if ($candidate.Length -gt 0 -and -not $UploadPaths.Contains($candidate)) {
                        $UploadPaths.Add($candidate)
                    }
                }
            }
        }
    } catch {
        $CleanupFailures.Add('upload lookup: ' + $_.Exception.Message)
    }

    foreach ($relativeUpload in $UploadPaths) {
        if ($relativeUpload -match '^uploads/[A-Za-z0-9._-]+$') {
            $fullUploadPath = $AppDir + '/' + $relativeUpload
            try {
                if (Test-Path -LiteralPath $fullUploadPath -PathType Leaf) {
                    Remove-Item -LiteralPath $fullUploadPath -Force -ErrorAction Stop
                }
            } catch {
                $CleanupFailures.Add('remove ' + $relativeUpload + ': ' + $_.Exception.Message)
            }
        } else {
            $CleanupFailures.Add('unexpected upload path: ' + $relativeUpload)
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($AppOptionFile) -and (Test-Path -LiteralPath $AppOptionFile -PathType Leaf)) {
        try {
            $deleteRowsSql = 'DELETE FROM sheetsatu WHERE point = ' + (ConvertTo-SqlLiteral $TempPoint) + ';'
            $deleteRowsResult = Invoke-MysqlQuery -OptionFile $AppOptionFile -Sql $deleteRowsSql
            if ($deleteRowsResult.ExitCode -ne 0) {
                $CleanupFailures.Add('delete sheetsatu rows: mysql exit code ' + $deleteRowsResult.ExitCode)
            }
        } catch {
            $CleanupFailures.Add('delete sheetsatu rows: ' + $_.Exception.Message)
        }
        try {
            $deleteUserSql = 'DELETE FROM login WHERE username = ' + (ConvertTo-SqlLiteral $TempUser) + ';'
            $deleteUserResult = Invoke-MysqlQuery -OptionFile $AppOptionFile -Sql $deleteUserSql
            if ($deleteUserResult.ExitCode -ne 0) {
                $CleanupFailures.Add('delete login row: mysql exit code ' + $deleteUserResult.ExitCode)
            }
        } catch {
            $CleanupFailures.Add('delete login row: ' + $_.Exception.Message)
        }
    }

    try {
        if (Test-Path -LiteralPath $GaugeConfigPath -PathType Leaf) {
            Remove-Item -LiteralPath $GaugeConfigPath -Force -ErrorAction Stop
        }
    } catch {
        $CleanupFailures.Add('remove gauge config: ' + $_.Exception.Message)
    }

    try {
        if (-not [string]::IsNullOrWhiteSpace($AppOptionFile) -and (Test-Path -LiteralPath $AppOptionFile -PathType Leaf)) {
            $rowCountResult = Invoke-MysqlQuery -OptionFile $AppOptionFile -Sql ('SELECT COUNT(*) FROM sheetsatu WHERE point = ' + (ConvertTo-SqlLiteral $TempPoint) + ';')
            $userCountResult = Invoke-MysqlQuery -OptionFile $AppOptionFile -Sql ('SELECT COUNT(*) FROM login WHERE username = ' + (ConvertTo-SqlLiteral $TempUser) + ';')
            if ($rowCountResult.ExitCode -ne 0 -or $rowCountResult.StdOut.Trim() -ne '0') {
                $CleanupFailures.Add('QA sheetsatu row still present or count query failed')
            }
            if ($userCountResult.ExitCode -ne 0 -or $userCountResult.StdOut.Trim() -ne '0') {
                $CleanupFailures.Add('QA login user still present or count query failed')
            }
        }
    } catch {
        $CleanupFailures.Add('post-cleanup verification: ' + $_.Exception.Message)
    }

    if (Test-Path -LiteralPath $GaugeConfigPath -PathType Leaf) {
        $CleanupFailures.Add('QA gauge config file still present')
    }
    if (-not [string]::IsNullOrWhiteSpace($ExtProbePath) -and (Test-Path -LiteralPath $ExtProbePath -PathType Leaf)) {
        $CleanupFailures.Add('temporary extension probe file still present: ' + $ExtProbePath)
    }
    foreach ($relativeUpload in $UploadPaths) {
        if ($relativeUpload -match '^uploads/[A-Za-z0-9._-]+$' -and (Test-Path -LiteralPath ($AppDir + '/' + $relativeUpload) -PathType Leaf)) {
            $CleanupFailures.Add('QA upload file still present: ' + $relativeUpload)
        }
    }

    try {
        Remove-TempFile -Path $AppOptionFile
    } catch {
        $CleanupFailures.Add('remove temporary option file: ' + $_.Exception.Message)
    }
    if (-not [string]::IsNullOrWhiteSpace($AppOptionFile) -and (Test-Path -LiteralPath $AppOptionFile)) {
        $CleanupFailures.Add('temporary option file still present')
    }
}

if ($FatalError -ne '') {
    Add-Fail -Message 'Unexpected verification error' -Detail $FatalError
}

if ($CleanupFailures.Count -gt 0) {
    Add-Fail -Message 'QA cleanup left no temporary rows, login user, gauge config, upload, probe, or option file behind' -Detail ($CleanupFailures -join '; ')
} else {
    Add-Pass -Message 'QA cleanup left no temporary rows, login user, gauge config, upload, probe, or option file behind' -Detail ('user=' + $TempUser + ', point=' + $TempPoint + ', probe=__uvls_verify_ext_' + $TempToken + '.php')
}

$totalChecks = $script:PassCount + $script:FailCount + $script:SkipCount
Write-Host ('SUMMARY: ' + $script:PassCount + ' passed, ' + $script:FailCount + ' failed, ' + $script:SkipCount + ' skipped, ' + $script:WarnCount + ' warnings, ' + $totalChecks + ' total')
if ($script:FailCount -eq 0) {
    Write-Host 'RESULT: PASS'
    exit 0
}
Write-Host 'RESULT: FAIL'
exit 1
