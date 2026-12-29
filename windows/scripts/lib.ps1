# UVLS shared PowerShell library.
# Target: Windows PowerShell 5.1 (ASCII only, no PowerShell 7-only syntax).
# Dot-source from scripts under windows/scripts/ (bundle: scripts/).
# Exported functions:
#   Get-BundleRoot            Returns the absolute bundle root with forward slashes, no trailing slash.
#   Read-EnvFile               Parses an env file (BOM/LF/CRLF/comments/first '=') into an ordered map.
#   Get-EnvValue               Looks up a key from an env file path or map, with an optional default.
#   Write-Utf8NoBom            Writes text as UTF-8 without BOM, creating parent directories.
#   Replace-Placeholders      Literal {{KEY}} replacement; throws if any {{...}} remains unresolved.
#   New-TempClientOptionFile  Writes an ACL-restricted MySQL client option file and returns its path.
#   Remove-TempFile            Deletes a temporary file if it exists.
#   Wait-ForTcpPort            Bounded-poll wait for a TCP port to accept connections; returns bool.
#   Wait-ForHttp               Bounded-poll wait for an HTTP status code; returns bool.
#   Get-PortOwner              Returns listening process info for a TCP port (or $null).
#   Start-BundledProcess       Starts a hidden process with stdout/stderr log files; returns Process.
#   Stop-BundledProcess        Stops a process tree, optionally refusing paths outside the bundle.
#   Set-RestrictedAcl          Replaces a path ACL with current user, SYSTEM, Administrators.
#   Assert-Admin                Throws UnauthorizedAccessException when not elevated; returns $true.

$script:UvlsLibDirectory = $PSScriptRoot

function Get-BundleRoot {
    [CmdletBinding()]
    param(
        [string]$ScriptDirectory = ''
    )

    if ([string]::IsNullOrWhiteSpace($ScriptDirectory)) {
        $ScriptDirectory = $script:UvlsLibDirectory
    }
    if ([string]::IsNullOrWhiteSpace($ScriptDirectory)) {
        throw 'Unable to determine the bundle root: script directory is unknown.'
    }

    $fullPath = [System.IO.Path]::GetFullPath((Join-Path $ScriptDirectory '..'))
    return $fullPath.Replace('\', '/').TrimEnd('/')
}

function Read-EnvFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Env file not found: $Path"
    }

    $content = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    if ($content.Length -gt 0 -and $content[0] -eq [char]0xFEFF) {
        $content = $content.Substring(1)
    }

    $values = [ordered]@{}
    $lineNumber = 0
    foreach ($rawLine in ($content -split "\r\n|\n|\r")) {
        $lineNumber++
        $line = $rawLine.Trim()
        if ($line.Length -eq 0) {
            continue
        }
        if ($line.StartsWith('#') -or $line.StartsWith(';')) {
            continue
        }

        $separator = $line.IndexOf('=')
        if ($separator -lt 0) {
            throw "Malformed env line $lineNumber in ${Path}: missing '='."
        }

        $key = $line.Substring(0, $separator).Trim()
        $value = $line.Substring($separator + 1).Trim()

        if ($key -notmatch '^[A-Za-z_][A-Za-z0-9_]*$') {
            throw "Invalid key on line $lineNumber in ${Path}."
        }

        $values[$key] = $value
    }

    return $values
}

function Get-EnvValue {
    [CmdletBinding(DefaultParameterSetName = 'Path')]
    param(
        [Parameter(ParameterSetName = 'Path', Mandatory = $true, Position = 0)]
        [string]$Path,

        [Parameter(ParameterSetName = 'Map', Mandatory = $true, Position = 0)]
        [System.Collections.IDictionary]$Values,

        [Parameter(Mandatory = $true, Position = 1)]
        [string]$Key,

        [Parameter(Position = 2)]
        [AllowEmptyString()]
        [string]$Default = ''
    )

    if ($PSCmdlet.ParameterSetName -eq 'Map') {
        $map = $Values
    } else {
        $map = Read-EnvFile -Path $Path
    }

    if ($map.Contains($Key)) {
        return [string]$map[$Key]
    }
    return $Default
}

function Write-Utf8NoBom {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Content
    )

    $parent = Split-Path -Parent $Path
    if (-not [string]::IsNullOrWhiteSpace($parent) -and -not (Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }

    $encoding = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, $Content, $encoding)
}

function Replace-Placeholders {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Content,

        [Parameter(Mandatory = $true)]
        [System.Collections.IDictionary]$Values
    )

    $builder = New-Object System.Text.StringBuilder
    $position = 0
    $pattern = '\{\{([A-Za-z_][A-Za-z0-9_]*)\}\}'

    foreach ($match in [System.Text.RegularExpressions.Regex]::Matches($Content, $pattern)) {
        [void]$builder.Append($Content.Substring($position, $match.Index - $position))
        $name = $match.Groups[1].Value
        if ($Values.Contains($name)) {
            [void]$builder.Append([string]$Values[$name])
        } else {
            [void]$builder.Append($match.Value)
        }
        $position = $match.Index + $match.Length
    }
    [void]$builder.Append($Content.Substring($position))
    $result = $builder.ToString()

    $remaining = [System.Text.RegularExpressions.Regex]::Matches($result, '\{\{[^{}]*\}\}')
    if ($remaining.Count -gt 0) {
        $names = New-Object System.Collections.Generic.List[string]
        foreach ($match in $remaining) {
            if (-not $names.Contains($match.Value)) {
                $names.Add($match.Value)
            }
        }
        throw ("Unresolved placeholder(s): " + ($names -join ', '))
    }

    return $result
}

function Format-MySqlOptionValue {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value
    )

    if ($null -eq $Value) {
        $Value = ''
    }
    $escaped = $Value.Replace('\', '\\').Replace('"', '\"')
    return '"' + $escaped + '"'
}

function New-TempClientOptionFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$User,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Password,

        [string]$HostName = '127.0.0.1',

        [int]$Port = 3310,

        [string]$Database = ''
    )

    $fileName = 'uvls-mysql-' + [System.Guid]::NewGuid().ToString('N') + '.cnf'
    $optionPath = Join-Path ([System.IO.Path]::GetTempPath()) $fileName

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('[client]')
    $lines.Add('user=' + (Format-MySqlOptionValue -Value $User))
    $lines.Add('password=' + (Format-MySqlOptionValue -Value $Password))
    $lines.Add('host=' + (Format-MySqlOptionValue -Value $HostName))
    $lines.Add('port=' + [string]$Port)
    if (-not [string]::IsNullOrEmpty($Database)) {
        $lines.Add('database=' + (Format-MySqlOptionValue -Value $Database))
    }

    $content = ($lines -join "`r`n") + "`r`n"
    Write-Utf8NoBom -Path $optionPath -Content $content
    Set-RestrictedAcl -Path $optionPath
    return $optionPath
}

function Remove-TempFile {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return
    }
    if (Test-Path -LiteralPath $Path) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction Stop
    }
}

function Wait-ForTcpPort {
    [CmdletBinding()]
    param(
        [string]$HostName = '127.0.0.1',

        [Parameter(Mandatory = $true)]
        [int]$Port,

        [int]$TimeoutSeconds = 60,

        [int]$PollMilliseconds = 500
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $client = New-Object System.Net.Sockets.TcpClient
        try {
            $async = $client.BeginConnect($HostName, $Port, $null, $null)
            $waitMs = [int][Math]::Max(100, [Math]::Min($PollMilliseconds, ($deadline - (Get-Date)).TotalMilliseconds))
            if ($async.AsyncWaitHandle.WaitOne($waitMs)) {
                try {
                    $client.EndConnect($async)
                    return $true
                } catch {
                    # Connection was refused before the deadline; poll again.
                }
            }
        } catch {
            # Connection attempt failed before the deadline; poll again.
        } finally {
            $client.Close()
        }

        if ((Get-Date) -ge $deadline) {
            return $false
        }
        Start-Sleep -Milliseconds $PollMilliseconds
    }
}

function Wait-ForHttp {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Url,

        [int]$TimeoutSeconds = 60,

        [int[]]$ExpectedStatusCode = @(200),

        [int]$PollMilliseconds = 500
    )

    $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $statusCode = 0
        $remainingMs = [int][Math]::Max(100, [Math]::Min(5000, ($deadline - (Get-Date)).TotalMilliseconds))
        try {
            $request = [System.Net.WebRequest]::Create($Url)
            $request.Method = 'GET'
            $request.Timeout = $remainingMs
            $request.ReadWriteTimeout = $remainingMs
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
            }
        } catch {
            $statusCode = 0
        }

        if ($ExpectedStatusCode -contains $statusCode) {
            return $true
        }
        if ((Get-Date) -ge $deadline) {
            return $false
        }
        Start-Sleep -Milliseconds $PollMilliseconds
    }
}

function Get-PortOwner {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [int]$Port
    )

    $owners = @()
    $usedNetTcp = $false
    try {
        $connections = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction Stop
        $usedNetTcp = $true
        foreach ($connection in $connections) {
            $processId = [int]$connection.OwningProcess
            $processName = $null
            $imagePath = ''
            $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
            if ($null -ne $process) {
                $processName = $process.ProcessName
                try {
                    $imagePath = $process.Path
                } catch {
                    $imagePath = ''
                }
            }
            $owners += [pscustomobject]@{
                LocalAddress = [string]$connection.LocalAddress
                LocalPort    = [int]$connection.LocalPort
                ProcessId    = $processId
                ProcessName  = $processName
                ImagePath    = $imagePath
            }
        }
    } catch {
        $usedNetTcp = $false
    }

    if (-not $usedNetTcp) {
        $lines = @(& netstat.exe -ano -p tcp 2>$null)
        foreach ($line in $lines) {
            if ($line -match '^\s*TCP\s+(\S+):(\d+)\s+(\S+)\s+LISTENING\s+(\d+)\s*$') {
                if ([int]$matches[2] -ne $Port) {
                    continue
                }
                $processId = [int]$matches[4]
                $processName = $null
                $imagePath = ''
                $process = Get-Process -Id $processId -ErrorAction SilentlyContinue
                if ($null -ne $process) {
                    $processName = $process.ProcessName
                    try {
                        $imagePath = $process.Path
                    } catch {
                        $imagePath = ''
                    }
                }
                $owners += [pscustomobject]@{
                    LocalAddress = [string]$matches[1]
                    LocalPort    = $Port
                    ProcessId    = $processId
                    ProcessName  = $processName
                    ImagePath    = $imagePath
                }
            }
        }
    }

    if ($owners.Count -eq 0) {
        return $null
    }
    return $owners
}

function Format-WindowsArgument {
    param(
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Argument
    )

    if ($null -eq $Argument) {
        $Argument = ''
    }
    if ($Argument.Length -eq 0) {
        return '""'
    }
    if ($Argument -notmatch '[\s"]') {
        return $Argument
    }
    $escaped = $Argument -replace '(\\*)"', '$1$1\"'
    $escaped = $escaped -replace '(\\+)$', '$1$1'
    return '"' + $escaped + '"'
}

function Start-BundledProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [string[]]$ArgumentList = @(),

        [Parameter(Mandatory = $true)]
        [string]$LogPath,

        [string]$ErrorLogPath = '',

        [string]$WorkingDirectory = ''
    )

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
        throw "Executable not found: $FilePath"
    }
    if ([string]::IsNullOrWhiteSpace($ErrorLogPath)) {
        $ErrorLogPath = $LogPath + '.err.log'
    }

    foreach ($logFile in @($LogPath, $ErrorLogPath)) {
        $logDir = Split-Path -Parent $logFile
        if (-not [string]::IsNullOrWhiteSpace($logDir) -and -not (Test-Path -LiteralPath $logDir)) {
            New-Item -ItemType Directory -Path $logDir -Force | Out-Null
        }
    }

    $startParams = @{
        FilePath               = $FilePath
        WindowStyle            = 'Hidden'
        RedirectStandardOutput = $LogPath
        RedirectStandardError  = $ErrorLogPath
        PassThru               = $true
    }
    if ($ArgumentList.Count -gt 0) {
        $quoted = @()
        foreach ($argument in $ArgumentList) {
            $quoted += (Format-WindowsArgument -Argument $argument)
        }
        $startParams.ArgumentList = ($quoted -join ' ')
    }
    if (-not [string]::IsNullOrWhiteSpace($WorkingDirectory)) {
        $startParams.WorkingDirectory = $WorkingDirectory
    }

    $process = Start-Process @startParams
    if ($null -eq $process) {
        throw "Failed to start process: $FilePath"
    }
    return $process
}

function Stop-BundledProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [int]$ProcessId,

        [string]$BundleRoot = '',

        [int]$GraceSeconds = 2,

        [int]$TimeoutSeconds = 10,

        [int]$PollMilliseconds = 200
    )

    $process = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
    if ($null -eq $process) {
        return $true
    }

    if (-not [string]::IsNullOrWhiteSpace($BundleRoot)) {
        $root = [System.IO.Path]::GetFullPath($BundleRoot).Replace('\', '/').TrimEnd('/')
        $imagePath = ''
        try {
            $imagePath = $process.Path
        } catch {
            $imagePath = ''
        }
        if ([string]::IsNullOrWhiteSpace($imagePath)) {
            throw "Refusing to stop PID ${ProcessId}: unable to determine the executable path."
        }
        $normalizedImage = [System.IO.Path]::GetFullPath($imagePath).Replace('\', '/')
        $insideBundle = $normalizedImage.StartsWith($root + '/', [System.StringComparison]::OrdinalIgnoreCase) -or $normalizedImage.Equals($root, [System.StringComparison]::OrdinalIgnoreCase)
        if (-not $insideBundle) {
            throw "Refusing to stop PID ${ProcessId}: executable '$imagePath' is outside bundle root '$root'."
        }
    }

    $previousErrorAction = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $null = & taskkill.exe /PID $ProcessId /T 2>&1
    } finally {
        $ErrorActionPreference = $previousErrorAction
    }
    $graceDeadline = (Get-Date).AddSeconds($GraceSeconds)
    while ($true) {
        $alive = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        if ($null -eq $alive) {
            return $true
        }
        if ((Get-Date) -ge $graceDeadline) {
            break
        }
        Start-Sleep -Milliseconds $PollMilliseconds
    }

    Stop-Process -Id $ProcessId -Force -ErrorAction SilentlyContinue
    $forceDeadline = (Get-Date).AddSeconds($TimeoutSeconds)
    while ($true) {
        $alive = Get-Process -Id $ProcessId -ErrorAction SilentlyContinue
        if ($null -eq $alive) {
            return $true
        }
        if ((Get-Date) -ge $forceDeadline) {
            break
        }
        Start-Sleep -Milliseconds $PollMilliseconds
    }

    throw "Process $ProcessId did not stop within ${TimeoutSeconds}s."
}

function Set-RestrictedAcl {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [switch]$Recurse,

        [System.Security.AccessControl.FileSystemRights]$Rights = [System.Security.AccessControl.FileSystemRights]::Modify,

        [string[]]$ExtraPrincipal = @()
    )

    $resolved = [System.IO.Path]::GetFullPath($Path)
    if (-not (Test-Path -LiteralPath $resolved)) {
        throw "Path not found: $resolved"
    }

    $candidates = @([System.Security.Principal.WindowsIdentity]::GetCurrent().Name, 'NT AUTHORITY\SYSTEM', 'BUILTIN\Administrators')
    foreach ($extra in $ExtraPrincipal) {
        if (-not [string]::IsNullOrWhiteSpace($extra)) {
            $candidates += $extra
        }
    }
    $principals = @($candidates | Select-Object -Unique)

    $targets = New-Object System.Collections.Generic.List[string]
    $targets.Add($resolved)
    $rootItem = Get-Item -LiteralPath $resolved -Force
    if ($Recurse -and $rootItem.PSIsContainer) {
        foreach ($child in (Get-ChildItem -LiteralPath $resolved -Recurse -Force -ErrorAction Stop)) {
            $targets.Add($child.FullName)
        }
    }

    foreach ($target in $targets) {
        $targetItem = Get-Item -LiteralPath $target -Force
        $acl = Get-Acl -LiteralPath $target
        $acl.SetAccessRuleProtection($true, $false)
        foreach ($existingRule in @($acl.Access)) {
            [void]$acl.RemoveAccessRuleSpecific($existingRule)
        }

        $inheritance = [System.Security.AccessControl.InheritanceFlags]::None
        if ($targetItem.PSIsContainer) {
            $inheritance = [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
        }

        foreach ($principalName in $principals) {
            $account = New-Object System.Security.Principal.NTAccount($principalName)
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule($account, $Rights, $inheritance, [System.Security.AccessControl.PropagationFlags]::None, [System.Security.AccessControl.AccessControlType]::Allow)
            $acl.AddAccessRule($rule)
        }

        Set-Acl -LiteralPath $target -AclObject $acl
    }
}

function Assert-Admin {
    [CmdletBinding()]
    param()

    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw (New-Object System.UnauthorizedAccessException('Administrator privileges are required. Run this script from an elevated PowerShell prompt.'))
    }
    return $true
}
