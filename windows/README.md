# UVLS Windows Native Server Bundle

This directory documents the native Windows 10/11 x64 deployment of the UVLS
(Utility Logsheet Monitoring System) server. The bundle runs Apache, PHP, and
MySQL directly on Windows without Docker, WSL, Hyper-V, Node.js, or an internet
connection.

The Orange Pi edge device at `192.168.127.227` runs the edge stack only. It
pushes readings to the native Windows server at `192.168.127.143:8082` and
serves gauge detection to it over the LAN. The edge upload settings
(`server_api_url`, `api_key`, `interval_seconds`, `automatic_reading`) have a
single source of truth: `edge/runtime/config.json` on the Orange Pi, edited
through the edge web UI.

> This document describes the commands and behavior of the scripts shipped in
> `windows/scripts/` and `windows/wrappers/`. Run `verify.cmd` on the Windows
> host to confirm the installed state.

## 1. Architecture and host split

| Host | Address | Role |
|------|---------|------|
| Edge (Orange Pi) | `192.168.127.227` | FastAPI + OpenCV gauge API on HTTPS `:8765`, nginx `:80` redirect, USB camera, scheduled pusher. Remains on the Orange Pi. |
| Windows app server | `192.168.127.143` | Bundle root `C:\opcv server\uvls-windows-1.0.0` (host `DESKTOP-FGJLA08`); Apache HTTP Server `0.0.0.0:8082` (PHP 8.5.14 TS), MySQL 8.4.13.1 on `127.0.0.1:3310`, database `ua1-1`. |

Data flow:

```
Orange Pi edge (192.168.127.227)                 Windows server (192.168.127.143)
---------------------------------                 --------------------------------
push_readings.py  --HTTP POST-->  http://192.168.127.143:8082/api/receive_reading.php
FastAPI :8765     <--HTTPS------  http://127.0.0.1:8082 (manual gauge test / check-edge.php)
  (self-signed cert)              Apache :8082  -> app/ (DocumentRoot)
                                    PHP -> MySQL 127.0.0.1:3310 -> database ua1-1
```

- The server bundle root is the directory containing `app/`, `apache/`, `php/`,
  `mysql/`, `scripts/`, `config/`, `runtime/`, `installer/`, the `.cmd`
  wrappers, `README.md`, and `VERSION.txt`.
- `DocumentRoot` is `<bundle>\app`. Configuration, logs, sessions, temp files,
  database data, and backups live outside the web root.
- The edge pusher posts to `/api/receive_reading.php` with
  `Authorization: Bearer <edge-api-key>`. The server calls the edge detection
  API at `https://edge-gauge:8765/detect` with a pinned CA file and a
  `CURLOPT_RESOLVE` mapping.

## 2. Requirements

- Windows 10 or Windows 11, 64-bit (x64).
- A user account in the local Administrators group to run `install.cmd`,
  `start.cmd`, and `stop.cmd`, to create/remove the Windows Firewall rule, to
  install the bundled Visual C++ x64 runtime, and to run service
  installation/uninstallation.
- At least 2 GB of free disk space for the bundle, MySQL data directory,
  uploads, and at least one backup (more is needed to retain backups).
- Built-in Windows PowerShell 5.1. No PowerShell 7 is required.
- OpenSSH client/server is optional. It is only useful for remote
  administration; it is not needed to run the server.
- No Docker, WSL, Hyper-V, Node.js, or internet access is required on the
  Windows target. The Visual C++ 2015-2022 x64 redistributable is bundled at
  `installer\vc_redist.x64.exe` and installed by `install.ps1` if missing.

## 3. Bundle contents

Top level of the extracted bundle:

```
install.cmd, start.cmd, stop.cmd, status.cmd, verify.cmd,
backup.cmd, restore.cmd, migrate.cmd,
install-services.cmd, uninstall-services.cmd
README.md                  (this document)
VERSION.txt                (bundle_version, build_utc, git_head, component URLs/SHA-256)
app\                        PHP web application (DocumentRoot)
apache\                     Apache HTTP Server 2.4.72 (Win64 VS18)
php\                        PHP 8.5.14 TS x64 (php8apache2_4.dll)
mysql\                      MySQL 8.4.13.1 Win64
installer\vc_redist.x64.exe
scripts\                    install/start/stop/status/verify/backup/restore/migrate/
                             service/fetch-edge-cert PowerShell scripts, lib.ps1,
                             check-edge.php, sql\fbd_storage.sql, fixtures\gauge.jpg,
                             templates\(env.php, server.env.template,
                             httpd.conf.template, my.ini.template, php.ini.template)
config\                     generated runtime configuration (secrets)
runtime\                    mysql-data, logs, sessions, temp, pids, backups
```

The `.cmd` wrappers are one-line PowerShell launchers. In the bundle they sit in
the bundle root and call `"%~dp0scripts\<script>.ps1" %*`:

```
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\<script>.ps1" %*
```

Because the wrapper uses `-NoProfile -ExecutionPolicy Bypass`, stock Windows
PowerShell execution policy does not block the scripts. The wrapper exit code
is the PowerShell script exit code.

## 4. Quick start

### 4.1 Unblock and unzip

If the zip was downloaded from the internet, unblock it first (Mark-of-the-Web
would otherwise mark every extracted file as untrusted):

```powershell
Unblock-File -Path C:\Downloads\uvls-windows-1.0.0.zip
Expand-Archive -Path C:\Downloads\uvls-windows-1.0.0.zip -DestinationPath 'C:\opcv server\uvls-windows-1.0.0'
```

If the archive was already extracted, unblock the extracted files instead:

```powershell
Get-ChildItem -Path 'C:\opcv server\uvls-windows-1.0.0' -Recurse | Unblock-File
```

You can verify the downloaded archive checksum before extracting:

```powershell
Get-FileHash C:\Downloads\uvls-windows-1.0.0.zip -Algorithm SHA256
Get-Content C:\Downloads\uvls-windows-1.0.0.zip.sha256
```

### 4.2 Choose a valid bundle path

The bundle root path must:

- contain only printable ASCII characters (`U+0020` through `U+007E`);
- be at most 100 characters long;
- have no trailing backslash or slash;
- may contain spaces (for example `C:\Program Files\uvls`), because all native
  arguments are quoted and forward slashes are used inside generated config.

`install.ps1` validates both the raw bundle root path and the resolved
`Get-BundleRoot` path and exits with code 2 if either fails. Examples of valid
paths: `C:\opcv server\uvls-windows-1.0.0`, `C:\Program Files\uvls`. Invalid: a path longer than 100
characters, a non-ASCII folder name, or a path ending with `\`.

### 4.3 Run the installer elevated

Open an elevated Command Prompt or PowerShell ("Run as administrator"), go to
the bundle root, and run `install.cmd`:

```cmd
cd /d "C:\opcv server\uvls-windows-1.0.0"
install.cmd
```

Common options (passed through the wrapper to `install.ps1`):

```cmd
install.cmd -EdgeHost 192.168.127.227 -EdgePort 8765
install.cmd -EdgeApiKey <edge-api-key>
install.cmd -SkipEdgeCert
install.cmd -SkipFirewall
install.cmd -NoStart
install.cmd -ResetData
```

Defaults: `-EdgeHost 192.168.127.227`, `-EdgePort 8765`. If `-EdgeApiKey` is
omitted, the installer generates a random 64-character hexadecimal key and
prints it once in the completion summary. Pass `-EdgeApiKey` to match an
existing edge key; a provided key shorter than 32 characters produces a
warning, and the known weak placeholder produces a warning too.

On success the installer prints:

```
UVLS installation completed successfully.
Server URL: http://127.0.0.1:8082/
Configuration files:
  <bundle>\config\server.env
  <bundle>\config\env.php
  <bundle>\config\httpd.conf
  <bundle>\config\my.ini
  <bundle>\php\php.ini
Generated EDGE_API_KEY: <key>          (only when generated)
Edge certificate: <bundle>\config\edge-cert.pem
Edge certificate SHA-256 fingerprint: <fingerprint>
WARNING: The seed database contains default demo login accounts (admin, ut1, ut2, guest). Change their passwords before production use.
```

If the edge certificate could not be fetched, installation prints a warning
and continues; `verify.ps1` fails until `config\edge-cert.pem` exists.

### 4.4 Open the application and change demo passwords

Open `http://127.0.0.1:8082/` on the Windows host or
`http://192.168.127.143:8082/` from the LAN. The login page is
`http://127.0.0.1:8082/login.php`.

The seed database (`scripts\sql\fbd_storage.sql`) contains four demo accounts:
`admin`, `ut1`, `ut2`, and `guest`. They have default demo passwords. Change
their passwords before production use and before exposing the server to the
LAN; see `server/README.md` ("Default Users") for their roles.

### 4.5 Verify the installation

```cmd
cd /d "C:\opcv server\uvls-windows-1.0.0"
verify.cmd
```

Use `verify.cmd -SkipEdge` to run every check except the live edge detection
check (for example before the edge is reachable or while cutting over). See
section 7.9 for the check list and exit codes.

### 4.6 Optional: run as Windows services

Once portable mode is verified:

```cmd
cd /d "C:\opcv server\uvls-windows-1.0.0"
install-services.cmd
```

See section 11 for service mode details.

## 5. Generated configuration, secrets, and ACLs

`install.ps1` creates the runtime directories and generates configuration from
`scripts\templates\`:

| File | Source | Purpose |
|------|--------|---------|
| `config\server.env` | `templates\server.env.template` | Runtime secrets and paths. Read by `config\env.php`. |
| `config\env.php` | copied from `templates\env.php` | Environment loader, registered as `auto_prepend_file` in `php\php.ini`. |
| `config\httpd.conf` | `templates\httpd.conf.template` | Apache listener, modules, DocumentRoot, deny rules, logs. |
| `config\my.ini` | `templates\my.ini.template` | MySQL 8.4 settings (port 3310, `127.0.0.1`, data dir, log/pid paths). |
| `php\php.ini` | `templates\php.ini.template` | PHP extensions, limits, timezone, session/temp paths, env autoloader. |
| `config\edge-cert.pem` | fetched from the edge | Edge self-signed TLS certificate used as `CURLOPT_CAINFO`. |

### 5.1 `config\server.env`

All values below are written by `install.ps1` (angle-bracket items are
placeholders replaced at install time; no literal secret appears in this
README):

```
APP_TIMEZONE=Asia/Jakarta
DB_HOST=127.0.0.1
DB_PORT=3310
DB_NAME=ua1-1
DB_USER=uvls_app
DB_PASS=<32-character random token>
MYSQL_ROOT_USER=root
MYSQL_ROOT_PASS=<32-character random token>
MYSQL_TIMEZONE=+07:00
GAUGE_API_URL=https://edge-gauge:8765/detect
GAUGE_API_RESOLVE=edge-gauge:8765:<EdgeHost>
GAUGE_API_CA_FILE=<bundle>\config\edge-cert.pem
EDGE_API_KEY=<64-hex-char key, or the value passed with -EdgeApiKey>
```

- `DB_PASS` and `MYSQL_ROOT_PASS` are 24 random bytes encoded as base64url
  (32 characters each).
- When `-EdgeApiKey` is not passed, `EDGE_API_KEY` is 32 random bytes as
  lowercase hex (64 characters), printed once by the installer.
- `config\env.php` applies only an allowlist of keys (`APP_TIMEZONE`,
  `MYSQL_TIMEZONE`, `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `DB_PASS`,
  `EDGE_API_KEY`, `GAUGE_API_URL`, `GAUGE_API_CA_FILE`, `GAUGE_API_RESOLVE`,
  `MYSQL_ROOT_USER`, `MYSQL_ROOT_PASS`). It never overwrites a process
  environment variable that is already set.
- Required keys (missing/empty fails closed): `APP_TIMEZONE`,
  `MYSQL_TIMEZONE`, `DB_HOST`, `DB_PORT`, `DB_NAME`, `DB_USER`, `DB_PASS`,
  `EDGE_API_KEY`, `GAUGE_API_URL`, `GAUGE_API_CA_FILE`. A missing or
  unreadable `config\server.env` makes web requests return HTTP 500
  `Server configuration error` (no database details) and CLI PHP print the
  same message on STDERR with exit code 1.
- `install.ps1` refuses to overwrite an existing `config\server.env` and
  exits 1 with: `Refusing to overwrite existing configuration file: <path>.
  Remove it first if you intend to reinstall.` Back up and remove the file (or
  use a fresh directory) to reinstall.

### 5.2 Secret lifecycle

- The MySQL temporary root password created by `mysqld --initialize` is read
  from `runtime\logs\mysql-error.log`. After the root and application accounts
  are configured, `install.ps1` replaces that line with
  `A temporary password is generated for root@localhost: [REDACTED]`.
- If the install is interrupted after initialization but before redaction, the
  temporary password can remain in `runtime\logs\mysql-error.log`. Treat that
  log as sensitive and re-run the install with `-ResetData` (which deletes and
  reinitializes `runtime\mysql-data`) if needed.
- Installer error messages are passed through a secret-redaction helper that
  replaces generated passwords and keys with `***` before printing.
- Temporary MySQL client option files (`%TEMP%\uvls-mysql-<guid>.cnf`) contain
  credentials for the duration of a command. They are ACL-restricted and
  removed in `finally` blocks.

### 5.3 ACLs and service accounts

`install.ps1` calls `Set-RestrictedAcl` (defined in `scripts\lib.ps1`) on
these directories:

- `config\` (and recursively, re-applied after config files are rendered)
- `runtime\backups\`
- `runtime\mysql-data\`
- `app\uploads\`
- `app\gauge_configs\`
- `runtime\sessions\`
- `runtime\temp\`
- `runtime\logs\`

`Set-RestrictedAcl` removes inheritance and all existing access rules, then
grants **Allow Modify** to exactly:

- the current user who ran the installer,
- `NT AUTHORITY\SYSTEM`,
- `BUILTIN\Administrators`.

`NT AUTHORITY\SYSTEM` is included specifically so the Windows services work.
`install-services.ps1` installs services using the default service accounts of
`mysqld.exe --install` and `httpd.exe -k install`, which is `LocalSystem`
(`NT AUTHORITY\SYSTEM`). Those services can therefore read/write `config\`,
`runtime\mysql-data\`, `runtime\logs\`, `runtime\sessions\`, `runtime\temp\`,
`app\uploads\`, and `app\gauge_configs\` without extra ACL changes. If you
change a service to run under a different account (for example a dedicated
low-privilege account or `LocalService`), grant that account Modify access to
those directories or the service will fail to write logs, uploads, sessions, or
MySQL data.

Backups created by `backup.ps1` also receive the same restricted ACL on the
backup directory tree. Other parts of the bundle (`app\` PHP files, `apache\`,
`php\`, `mysql\` binaries, `scripts\`) keep the file system's inherited ACLs.

### 5.4 Effective configuration details

`config\my.ini`:

```
[mysqld]
basedir=<bundle>/mysql
datadir=<bundle>/runtime/mysql-data
port=3310
bind-address=127.0.0.1
mysqlx=0
lower_case_table_names=1
character-set-server=utf8mb4
collation-server=utf8mb4_general_ci
default-time-zone='+07:00'
log-error=<bundle>/runtime/logs/mysql-error.log
pid-file=<bundle>/runtime/pids/mysql.pid
skip-log-bin
```

`php\php.ini` (key settings): `extension=mysqli`, `curl`, `fileinfo`,
`openssl`; `mysqli.default_port=3310`; `upload_max_filesize=10M`;
`post_max_size=12M`; `memory_limit=256M`; `max_execution_time=60`;
`date.timezone=Asia/Jakarta`; `session.save_path=<bundle>/runtime/sessions`;
`sys_temp_dir=<bundle>/runtime/temp`; `display_errors=Off`;
`error_log=<bundle>/runtime/logs/php-error.log`;
`auto_prepend_file=<bundle>/config/env.php`.

`config\httpd.conf` (key settings): `Listen 0.0.0.0:8082`,
`ServerName localhost:8082`, `DocumentRoot "<bundle>/app"`, `Options -Indexes`,
`AllowOverride None`. Directory `app/gauge_configs` is denied. `FilesMatch`
rules deny dotfiles, files ending in `.sql`, `.md`, `.log`, `.ini`, `.env`,
`.zip`, `.ps1`, `.json`, or containing `.bak`, and deny `phpinfo.php`.
`SetEnvIf Authorization` forwards the Bearer header as `HTTP_AUTHORIZATION`.
Error/access logs go to `runtime\logs\apache-error.log` and
`runtime\logs\apache-access.log`; PID file is `runtime\pids\httpd.pid`.

## 6. Ports and Windows Firewall

| Port | Bind address | Owner | Purpose |
|------|---------------|-------|---------|
| 8082 | `0.0.0.0` | `apache\bin\httpd.exe` | HTTP web UI and `/api/receive_reading.php` |
| 3310 | `127.0.0.1` | `mysql\bin\mysqld.exe` | MySQL 8.4 (database `ua1-1`) |

`install.ps1` creates an inbound Windows Firewall rule unless `-SkipFirewall`
is passed:

- Display name: `UVLS Server HTTP 8082`
- Direction: Inbound; Action: Allow; Protocol: TCP; Local port: 8082
- Profile: **Any**
- Remote address: **LocalSubnet**
- Description: `UVLS Server HTTP 8082`

If a rule with that display name already exists, the installer removes it and
recreates it. Because the rule applies to the **Any** profile with
`RemoteAddress LocalSubnet`, the edge on the same `/24` LAN can reach port
8082 even if Windows classifies the network as Public. However:

- Windows may show a network discovery/firewall notification the first time a
  Public network is used. Keep the network on Private where possible to avoid
  other Windows restrictions; the rule itself already covers the Public
  profile.
- A third-party firewall or a domain Group Policy can still block the port. If
  the edge cannot connect, check the rule and the network profile (see section
  12.6).
- MySQL port 3310 is bound to `127.0.0.1` only and is not exposed to the LAN;
  no firewall rule is created for it.
- `-SkipFirewall` skips the rule. If you use it, create the rule yourself (see
  section 11.6).

## 7. Scripts and wrappers reference

All scripts live in `windows\scripts\` in the source repository and in
`<bundle>\scripts\` in the bundle. All wrappers live in `windows\wrappers\` in
the repository and are copied to the bundle root.

### 7.1 Wrapper -> script map

Every wrapper is a single line: `powershell.exe -NoProfile -ExecutionPolicy
Bypass -File "%~dp0scripts\<name>.ps1" %*`. It forwards all arguments and
returns the script's exit code.

| Wrapper (bundle root) | PowerShell script | Purpose |
|-------------------------|--------------------|---------|
| `install.cmd` | `scripts\install.ps1` | First-time install / initialize |
| `start.cmd` | `scripts\start.ps1` | Start MySQL and Apache |
| `stop.cmd` | `scripts\stop.ps1` | Stop Apache then MySQL |
| `status.cmd` | `scripts\status.ps1` | Health status (optional `-Json`) |
| `verify.cmd` | `scripts\verify.ps1` | End-to-end verification (optional `-SkipEdge`) |
| `backup.cmd` | `scripts\backup.ps1` | Create backup |
| `restore.cmd` | `scripts\restore-backup.ps1` | Restore a backup (requires `-BackupPath` and `-Force`) |
| `migrate.cmd` | `scripts\migrate-data.ps1` | Import an SQL dump and uploads |
| `install-services.cmd` | `scripts\install-services.ps1` | Install optional Windows services |
| `uninstall-services.cmd` | `scripts\uninstall-services.ps1` | Remove Windows services |

There is no wrapper for `fetch-edge-cert.ps1`; call it through PowerShell (see
section 8.1).

### 7.2 Shared library: `scripts\lib.ps1`

`lib.ps1` is dot-sourced by every script; it has no CLI entry point and no exit
codes. It provides: `Get-BundleRoot`, `Read-EnvFile`, `Get-EnvValue`,
`Write-Utf8NoBom`, `Replace-Placeholders`, `Format-MySqlOptionValue`,
`New-TempClientOptionFile`, `Remove-TempFile`, `Wait-ForTcpPort`,
`Wait-ForHttp`, `Get-PortOwner`, `Format-WindowsArgument`,
`Start-BundledProcess`, `Stop-BundledProcess`, `Set-RestrictedAcl`, and
`Assert-Admin`.

### 7.3 `install.ps1` (`install.cmd`)

Parameters:

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `-EdgeHost <string>` | `192.168.127.227` | Edge host for TLS cert fetch and `GAUGE_API_RESOLVE` |
| `-EdgePort <int>` | `8765` | Edge HTTPS port for cert fetch (1-65535) |
| `-EdgeApiKey <string>` | (generated) | Set `EDGE_API_KEY` to an existing edge key |
| `-SkipEdgeCert` | off | Do not fetch `config\edge-cert.pem` |
| `-SkipFirewall` | off | Do not create the firewall rule |
| `-NoStart` | off | Do not start MySQL/Apache at the end |
| `-ResetData` | off | Delete and reinitialize `runtime\mysql-data` |

Exit codes: **0** success; **1** setup failure; **2** bad usage, invalid
bundle path, or not elevated.

Behavior (in order):

1. Requires Administrator (`Assert-Admin`); exits 2 otherwise.
2. Validates `-EdgeHost` (ASCII, no whitespace), `-EdgePort` (1-65535),
   `-EdgeApiKey` (non-empty when provided, single-line printable ASCII, no
   surrounding whitespace). Warnings for a key shorter than 32 characters or
   the known weak placeholder.
3. Validates the raw and resolved bundle root: ASCII only, at most 100
   characters, no trailing slash; exits 2 otherwise.
4. Verifies `VERSION.txt` contains `bundle_version:` and that required files
   exist (`app/index.php`, `apache/bin/httpd.exe`, `php/php.exe`,
   `mysql/bin/mysqld.exe`, `mysql/bin/mysql.exe`,
   `mysql/bin/mysqladmin.exe`, `scripts/start.ps1`, `scripts/stop.ps1`,
   `scripts/fetch-edge-cert.ps1`, `scripts/sql/fbd_storage.sql`, and the
   templates `env.php`, `server.env.template`, `httpd.conf.template`,
   `my.ini.template`, `php.ini.template`).
5. Refuses to overwrite an existing `config\server.env` (exit 1).
6. Checks `HKLM:\SOFTWARE\Microsoft\VisualStudio\14.0\VC\Runtimes\x64`; if
   absent, runs `installer\vc_redist.x64.exe /install /quiet /norestart` and
   accepts exit codes 0, 3010, or 1638; other codes fail with exit 1.
7. Creates `runtime\{mysql-data,logs,sessions,temp,pids,backups}`,
   `app\uploads`, `app\gauge_configs`, `config`; applies restricted ACLs.
8. Generates secrets, copies `env.php`, renders `server.env`, `httpd.conf`,
   `my.ini`, and `php\php.ini`; re-applies the `config\` ACL.
9. If `runtime\mysql-data\mysql` exists and `-ResetData` is not given, skips
   initialization and import. If the data directory is non-empty without an
   initialized `mysql` schema, fails with an error. `-ResetData` stops the
   server (warns if `stop.ps1` fails), refuses to reset if port 3310 is still
   listening, deletes and recreates `runtime\mysql-data`.
10. Otherwise: runs `mysqld --defaults-file=config\my.ini --initialize`,
    reads the temporary root password from
    `runtime\logs\mysql-error.log`, starts MySQL, creates `root@127.0.0.1`
    and `uvls_app@127.0.0.1` / `uvls_app@localhost`, creates database `ua1-1`,
    imports `scripts\sql\fbd_storage.sql`, verifies `sheetsatu.image_path`
    exists and `SELECT COUNT(*) FROM login` is 4, redacts the temporary
    password from the log, and runs `scripts\start.ps1 -MysqlOnly` to verify
    the app login (`SELECT 1`).
11. Runs `scripts\fetch-edge-cert.ps1 -EdgeHost <host> -EdgePort <port>` unless
    `-SkipEdgeCert`. On failure it prints a warning and continues.
12. Creates the firewall rule unless `-SkipFirewall`.
13. Runs `scripts\start.ps1` unless `-NoStart`.
14. Prints the summary, generated key (if generated), edge certificate
    fingerprint, and the demo-account warning.

### 7.4 `start.ps1` (`start.cmd`)

Parameters: `-MysqlOnly`, `-ApacheOnly` (cannot be combined).

Exit codes: **0** success; **1** failure; **2** not elevated, or both
`-MysqlOnly` and `-ApacheOnly` used together.

Behavior:

- Requires Administrator (`Assert-Admin`); exits 2 and changes nothing
  otherwise.
- Validates required config/executables first; missing files exit 1 with a
  message to run `install.ps1`.
- Preflights both ports before starting anything. If port 3310 or 8082 is held
  by a process outside this bundle, prints
  `Port <port> is in use by a foreign process for <Component>: PID <pid>, path '<path>'. Left untouched.`
  and exits 1.
- Uses service mode when the corresponding service exists (`UVLS-MySQL` /
  `UVLS-Apache`); otherwise starts bundled processes:
  `mysqld.exe --defaults-file=<bundle>/config/my.ini --console` and
  `httpd.exe -f <bundle>/config/httpd.conf`, logging under `runtime\logs\`
  and writing PID files `runtime\pids\mysql-launch.pid` and
  `runtime\pids\apache-launch.pid`.
- Idempotent: an already-running service or a bundle-owned listener is
  reported and skipped.
- Waits up to 60 seconds for `127.0.0.1:3310`, verifies `SELECT 1` as the app
  DB user, waits up to 60 seconds for
  `http://127.0.0.1:8082/login.php` to return HTTP 200.
- On failure, rolls back only the components it started and exits 1. MySQL is
  stopped gracefully, never force-killed.

### 7.5 `stop.ps1` (`stop.cmd`)

Parameters: none.

Exit codes: **0** success (including already stopped); **1** failure; **2** not
elevated.

Behavior:

- Requires Administrator (`Assert-Admin`); exits 2 and changes nothing
  otherwise.
- Stops Apache first:
  - service mode: `Stop-Service UVLS-Apache` (waits up to 60 seconds);
  - portable mode: verifies any process on port 8082 belongs to this bundle's
    `httpd.exe`; console-started Apache cannot use `httpd -k stop`, so it uses
    `taskkill /PID <pid> /T` and `Stop-Process -Force` only if still alive,
    then waits up to 10 seconds for port 8082 to close;
  - foreign process on port 8082: prints
    `Port 8082 is in use by a foreign process (PID <pid>, path '<path>'). Refusing to stop it.`
    and exits 1.
- Stops MySQL:
  - service mode: `Stop-Service UVLS-MySQL`, waits up to 60 seconds for the
    service to stop and port 3310 to close;
  - portable mode: runs `mysqladmin.exe shutdown` with a temporary restricted
    option file and waits up to 60 seconds for port 3310 to close and no
    bundled `mysqld.exe` to remain. **MySQL is never force-killed.** If
    `mysqladmin shutdown` fails, the script prints the error and exits 1.
- Stale PID files are removed only if the PID is gone or belongs to a
  different executable.

### 7.6 `status.ps1` (`status.cmd`)

Parameters: `-Json`.

Exit codes: **0** only when all four checks pass; **1** otherwise.

Checks (all must pass):

1. MySQL is listening on port 3310 and the listener is this bundle's
   `mysql\bin\mysqld.exe`.
2. Apache is listening on port 8082 and the listener is this bundle's
   `apache\bin\httpd.exe`.
3. `GET http://127.0.0.1:8082/login.php` returns HTTP 200.
4. Database `SELECT 1` succeeds as `DB_USER` from `config\server.env`.

Human output format:

```
UVLS status (bundle: <path>)
  MySQL    [portable|service]: LISTENING on port 3310 (PID <pid>, bundle-owned=True, path='<path>') - OK
  Apache   [portable|service]: LISTENING on port 8082 (PID <pid>, bundle-owned=True, path='<path>') - OK
  HTTP     : http://127.0.0.1:8082/login.php -> status 200 - OK
  Database : REACHABLE (SELECT 1 as app user) - OK
Overall: OK
```

With `-Json`, prints one JSON object with keys `mode` (`portable`, `service`,
or `mixed`), `ok`, `mysql`, `apache`, `http`, and `database`.

### 7.7 `fetch-edge-cert.ps1`

Parameters:

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `-EdgeHost <string>` | `192.168.127.227` | Edge host to connect to |
| `-EdgePort <int>` | `8765` | Edge HTTPS port (1-65535) |
| `-ExpectedSha256 <string>` | `''` | Optional expected SHA-256 fingerprint (64 hex chars; colons/whitespace allowed and normalized) |

Exit codes: **0** success; **1** TLS, connection, or certificate failure
(including fingerprint mismatch); **2** bad usage (empty/invalid host, invalid
port, invalid `-ExpectedSha256`).

Behavior: connects with `TcpClient` + `SslStream` (15-second connect, receive,
and send timeouts), completes the TLS handshake only (no HTTP request is
sent), accepts the presented certificate for this fetch only (trust on first
use; never adds it to the Windows certificate store), computes its SHA-256
fingerprint, optionally compares it to `-ExpectedSha256`, and writes the PEM
certificate to `<bundle>\config\edge-cert.pem`. Output:

```
Connecting to <host>:<port> for the TLS handshake only...
Edge certificate saved to: <bundle>\config\edge-cert.pem
Edge certificate SHA-256 fingerprint: <64 lowercase hex chars>
```

### 7.8 `check-edge.php`

Not a PowerShell script; invoked by `verify.ps1` as
`php.exe -c php\php.ini scripts\check-edge.php`, or manually:

```cmd
cd /d "C:\opcv server\uvls-windows-1.0.0"
.\php\php.exe -c .\php\php.ini .\scripts\check-edge.php
```

Exit codes: **0** edge check succeeded; **1** failure.

Behavior: loads `app\gauge_api.php`, reads `GAUGE_API_URL` through
`gauge_api_default_url()` (from `config\server.env` via `auto_prepend_file`),
and POSTs the fixture `scripts\fixtures\gauge.jpg` as multipart form data with
the same fields as `app\proses_testing.php` (`min_angle=45.0`,
`max_angle=315.0`, `min_value=0.0`, `max_value=10.0`, `center_offset_y=0`,
`inner_ratio=0.60`, `outer_ratio=0.80`, `blur_kernel=5`,
`threshold_block=0`, `threshold_c=5`, `need_annotation=true`) with a
60-second timeout. It validates HTTP 200, valid JSON, no `error` field, numeric
`value` and `angle`, and a non-empty base64 `annotated_image`. It prints one
JSON line:

```json
{"ok":true,"url":"https://edge-gauge:8765/detect","fixture":"scripts/fixtures/gauge.jpg","http_code":200,"value":5.0,"angle":123.4,"annotated_image_bytes":12345,"error":""}
```

It never writes to the database or to disk.

### 7.9 `verify.ps1` (`verify.cmd`)

Parameters: `-SkipEdge`. Any extra argument prints
`Usage: verify.ps1 [-SkipEdge]` and exits 2.

Exit codes: **0** every check passed; **1** one or more checks failed; **2**
usage or configuration error (extra arguments, missing `scripts\lib.ps1`,
cannot determine bundle root, missing/unreadable `config\server.env`).

Behavior: runs a comprehensive end-to-end check set and prints `PASS:`,
`FAIL:`, `WARN:`, or `SKIP:` lines per check, followed by:

```
SUMMARY: <passed> passed, <failed> failed, <skipped> skipped, <warnings> warnings, <total> total
RESULT: PASS
```

(or `RESULT: FAIL` and exit 1). It creates a temporary Admin user
`QA_WIN_<8 hex chars>` with a random password and a temporary point
`QA_WIN_PT_<8 hex chars>`, then checks (among others):

- required bundle directories/files exist; `app/.env`, `app/phpinfo.php`, and
  `app/*.bak*` are absent;
- required `config/server.env` keys are non-empty and `DB_PORT=3310`;
- `GAUGE_API_CA_FILE` exists;
- fail-closed behavior: temporarily moves `config/server.env` away, expects
  HTTP 500 without database error details, restores it;
- `php.exe -c php.ini -m` loads `mysqli`, `curl`, `fileinfo`, `openssl`;
  timezone `Asia/Jakarta`, `mysqli.default_port=3310`,
  `upload_max_filesize=10M`, `post_max_size=12M`, `max_execution_time=60`;
- Apache-side HTTP probe `GET /__uvls_verify_ext_<token>.php` (temporary PHP
  file under `app\`) returns 200 JSON from `apache2handler` proving `mysqli`,
  `curl`, `fileinfo`, `openssl` are loaded and `curl_init()` exists; the
  temporary probe file is removed afterwards;
- `httpd.exe -t -f config\httpd.conf` exits 0;
- `status.ps1` exits 0;
- MySQL listens on `127.0.0.1:3310` only; root login with the default/weak and
  empty passwords is rejected; `sheetsatu.image_path` exists;
- DB session timezone is `+07:00`;
- `GET /login.php` returns 200 containing `Masukan Username`, and the built
  assets (`/vendor/fontawesome-free/css/all.min.css`,
  `/css/sb-admin-2.min.css`, `/js/sb-admin-2.min.js`) return 200 with
  non-empty bodies;
- temporary Admin can log in via `POST /proses-login.php` and open
  `/index.php`, `/testing.php`, `/data-readings.php`, `/data-templates.php`,
  `/rekapdata.php`, `/inputdata.php`;
- `save_gauge_config.php` / `load_gauge_config.php` round-trip JSON and write
  `app/gauge_configs/<tempuser>.json`;
- `/api/receive_reading.php`: wrong Bearer -> 401, missing Bearer -> 401,
  GET with valid Bearer -> 405, malformed JSON -> 400, valid Bearer with a
  base64 fixture JPEG -> 200 with `status=ok` and shift/point/value/image;
  upload file is saved and the DB row matches the Asia/Jakarta shift;
- exports and chart data return 200:
  `export_bydate_excel.php?tanggal_filter=<today>`,
  `export_by_point_excel.php?point_filter=<temp>&from_date=<today>&to_date=<today>`,
  `export_recent_excel.php`,
  `get_chart_data.php?start_date=<today>&end_date=<today>&point=<temp>`;
- `check-edge.php` exits 0 with numeric `value` and `angle` (skipped with a
  `SKIP:` line when `-SkipEdge` is passed);
- blocked paths return 403 or 404: `/phpinfo.php` (never 200), `/.env`,
  `/fbd_storage.sql`, `/api/receive_reading.php.bak-before-shifts`,
  `/proses_testing.php.bak-before-shifts`, `/gauge_configs/admin.json`;
- outside paths return 404: `/config/server.env`,
  `/scripts/sql/fbd_storage.sql`, `/VERSION.txt`;
- temporary QA rows, login user, gauge config, upload files, temporary
  extension probe file, and temporary option files are cleaned up.

If `EDGE_API_KEY` equals the known weak placeholder, `verify.ps1` emits a
`WARN:` line (not a failure). The shift boundary helper used by verification is
`07:00-14:59` (shift 1 / `shift_satu`), `15:00-22:59` (shift 2 /
`shift_dua`), `23:00-06:59` (shift 3 / `shift_tiga`), matching
`server/proses_testing.php` and `server/api/receive_reading.php`.

### 7.10 `backup.ps1` (`backup.cmd`)

Parameters: none.

Exit codes: **0** success; **1** failure (including MySQL not running on
`127.0.0.1:3310`; start the server first).

Creates `runtime\backups\backup-YYYYMMDD-HHMMSS\` containing:

- `ua1-1.sql` - `mysqldump --single-transaction --routines --triggers
  --no-tablespaces --default-character-set=utf8mb4`;
- `uploads\` - copy of `app\uploads`;
- `gauge_configs\` - copy of `app\gauge_configs`;
- `reference\config\server.env`, `reference\config\my.ini`,
  `reference\config\httpd.conf`, `reference\php\php.ini`,
  `reference\VERSION.txt` - reference copies only;
- `manifest.json` - format 1; fields: `timestamp`, `bundle_version`,
  `bundle_root`, `database` (`ua1-1`), `dump_file`, `row_counts` for `login`,
  `logsheet`, `sheetsatu`, `sheetsatu_ignore`, `image_paths`,
  `missing_images`, `reference_files`, and `files` (each with `path`, `size`,
  `sha256`).

It prints `BACKUP_DIR=<absolute path>` (used by `restore-backup.ps1` and
`migrate-data.ps1`), warns about any `sheetsatu.image_path` reference whose
file is missing under `app\uploads`, applies the restricted ACL to the backup
tree, and removes an incomplete backup directory on failure.

**Secret warning:** the backup contains the full database data and reference
copies of configuration files that include credentials and the edge API key.
Protect backup directories with the same care as `config\server.env`.

### 7.11 `restore-backup.ps1` (`restore.cmd`)

Parameters:

| Parameter | Meaning |
|-----------|---------|
| `-BackupPath <dir>` | Backup directory created by `backup.ps1` (required) |
| `-Force` | Required confirmation |
| `-NoStart` | Do not start the server after restore |

Exit codes: **0** success; **1** failure; **2** usage error (missing `-Force`,
missing or invalid `-BackupPath`).

Behavior:

1. Validates `manifest.json`: every listed file's relative path (no absolute
   paths, `..`, or escapes), existence, size, and SHA-256, and that
   `ua1-1.sql`, `uploads\`, `gauge_configs\`, and `row_counts` for the four
   required tables are present. Any mismatch aborts with exit 1 before touching
   data.
2. **Takes a pre-restore backup first** by running `backup.ps1`, and prints
   `Pre-restore backup: <path>`. Because `backup.ps1` requires MySQL on
   `127.0.0.1:3310`, the server (or at least MySQL) must be running when
   restore starts; otherwise restore aborts before changing anything.
3. Stops the server (`stop.ps1`), starts MySQL only (`start.ps1 -MysqlOnly`),
   drops and recreates database `ua1-1`, imports `ua1-1.sql`, replaces the
   contents of `app\uploads` and `app\gauge_configs`, verifies row counts
   against the manifest, and starts the server again unless `-NoStart`.
4. **Does not overwrite current configuration.** `config\server.env`,
   `config\my.ini`, `config\httpd.conf`, and `php\php.ini` are left untouched;
   the backup's copies under `reference\` are for reference only. On success the
   script prints:

   ```
   Restore completed from: <backup path>
   Pre-restore backup: <pre-restore backup path>
   Configuration files (config/server.env, config/my.ini, config/httpd.conf, php/php.ini) were NOT overwritten; reference copies in the backup are under reference/.
   UVLS restore completed successfully.
   ```

Example:

```cmd
cd /d "C:\opcv server\uvls-windows-1.0.0"
restore.cmd -BackupPath "C:\opcv server\uvls-windows-1.0.0\runtime\backups\backup-20261228-120000" -Force
```

### 7.12 `migrate-data.ps1` (`migrate.cmd`)

Parameters:

| Parameter | Default | Meaning |
|-----------|---------|---------|
| `-DbDumpPath <sql>` | (required) | SQL dump from the earlier server |
| `-UploadsPath <dir>` | (required) | Directory with the old `uploads/` files |
| `-GaugeConfigsPath <dir>` | `''` | Optional old `gauge_configs/` directory; when given, replaces `app\gauge_configs` |
| `-EdgeApiKey <key>` | `''` | Optional; atomically updates `EDGE_API_KEY` in `config\server.env` |
| `-Force` | off | Required confirmation |
| `-SkipBackup` | off | Skip the pre-migration backup of current Windows data |
| `-NoStart` | off | Do not start the server after migration |
| `-AllowMissingImages` | off | Continue even if some `image_path` files are missing |

Exit codes: **0** success; **1** failure; **2** usage/input error (for example
missing `-Force`, missing `-DbDumpPath`/`-UploadsPath`, invalid `-EdgeApiKey`,
or a dump/uploads/gauge-configs path that does not exist or is the wrong type).

Behavior:

1. Requires `-Force`.
2. Validates inputs: dump is a file, uploads is a directory, optional gauge
   configs is a directory, `-EdgeApiKey` has no line breaks or null characters.
3. Validates the bundle environment (`config\server.env`, `mysql.exe`,
   `scripts\stop.ps1`, `scripts\start.ps1`, and `scripts\backup.ps1` unless
   `-SkipBackup`).
4. Stops the server, starts MySQL only, and takes a pre-migration backup unless
   `-SkipBackup` (prints `Pre-migration backup: <path>`).
5. Drops and recreates database `ua1-1` and imports the dump.
6. Checks `INFORMATION_SCHEMA.COLUMNS` for `sheetsatu.image_path`; if missing,
   runs `ALTER TABLE sheetsatu ADD COLUMN image_path ...` and rechecks.
7. Replaces `app\uploads` contents from `-UploadsPath`. Replaces
   `app\gauge_configs` contents only when `-GaugeConfigsPath` is provided.
8. Verifies every non-null/non-empty `sheetsatu.image_path` file exists under
   `app\uploads`; if any are missing, fails with exit 1 unless
   `-AllowMissingImages` is passed.
9. Prints row counts for `login`, `logsheet`, `sheetsatu`, `sheetsatu_ignore`.
10. If `-EdgeApiKey` is provided, updates `EDGE_API_KEY` in `config\server.env`
    atomically (UTF-8 without BOM).
11. Starts the server unless `-NoStart`.

### 7.13 `install-services.ps1` (`install-services.cmd`)

Parameters: none.

Exit codes: **0** success (including idempotent "already installed and
running"); **1** failure; **2** not elevated.

Behavior:

- Requires Administrator; exits 2 and changes nothing otherwise.
- Requires an existing installation (`config\my.ini`, `config\httpd.conf`,
  `config\server.env`, `mysql\bin\mysqld.exe`, `apache\bin\httpd.exe`,
  `scripts\stop.ps1`, `scripts\status.ps1`); exits 1 if missing.
- Refuses to overwrite an existing `UVLS-MySQL` or `UVLS-Apache` service if
  its executable path is outside this bundle (exit 1).
- Stops the portable server via `stop.ps1` unless both services are already
  installed and running.
- Installs only missing services:
  - `mysqld.exe --install UVLS-MySQL --defaults-file=<bundle>\config\my.ini`
  - `httpd.exe -k install -n UVLS-Apache -f <bundle>\config\httpd.conf`
- Sets both services to `start= auto` with `sc.exe config`, and makes
  `UVLS-Apache` depend on `UVLS-MySQL`.
- Starts both services, waits up to 60 seconds for `127.0.0.1:3310` and
  `http://127.0.0.1:8082/login.php` HTTP 200, then runs `status.ps1`.
- On failure, shows component logs, rolls back services started in that run,
  and exits 1.
- Services run under the default `LocalSystem` account used by these
  install commands; see section 5.3.

### 7.14 `uninstall-services.ps1` (`uninstall-services.cmd`)

Parameters: none.

Exit codes: **0** success (idempotent: missing services are treated as already
removed); **1** failure; **2** not elevated.

Behavior: requires Administrator; stops `UVLS-Apache` first, then
`UVLS-MySQL` (bounded waits); deletes both with `sc.exe delete` and waits until
they are gone; leaves `runtime\mysql-data`, `app\uploads`, `app\gauge_configs`,
and `config\` untouched.

## 8. Edge connection settings

The edge remains on the Orange Pi at `192.168.127.227`. The edge upload
settings have **one source of truth**: `edge/runtime/config.json` on the
Orange Pi (mode 600, mounted at `/app/runtime/config.json` in the `api` and
`pusher` containers). Both the edge web UI / FastAPI (`GET/POST /api/config`)
and the scheduled pusher (`push_readings.py`) read that file; container
environment variables are not consulted for `server_api_url` or `api_key`.

The pusher writes a heartbeat at most every 5 seconds, reloads
`runtime/config.json` on every heartbeat tick, and reads immediately when
`automatic_reading` is enabled or when the interval has elapsed. Interval and
toggle changes therefore take effect within one heartbeat tick without waiting
out the previous interval. `GET /api/pusher-status` returns `heartbeat`,
`last_attempt`, `last_success`, `last_value`, `last_error`, `running` (true
when the last heartbeat is younger than 20 seconds) and `enabled`.

| Key in `edge/runtime/config.json` | Value |
|---|---|
| `server_api_url` | `http://192.168.127.143:8082/api/receive_reading.php` |
| `api_key` | The `EDGE_API_KEY` value from `config\server.env` in this Windows bundle |
| `interval_seconds` | Minimum 30; web UI slider 30..86400 step 30; shipped example/live default 300; code fallback 3600 |
| `automatic_reading` | `true` to enable scheduled automatic reads |

Read the matching key on Windows (requires admin or the installing user):

```powershell
Select-String -Path 'C:\opcv server\uvls-windows-1.0.0\config\server.env' -Pattern '^EDGE_API_KEY='
```

Set the values on the Orange Pi in the edge web UI at
`https://192.168.127.227:8765` (Config -> server URL / API key / interval /
automatic reading) or by editing `edge/runtime/config.json` while the API is not
writing it. Keep the JSON valid and all other keys unchanged. The `api_key` must
match the Windows `config\server.env` value; the pusher picks up the change on
its next heartbeat tick.

Verify the edge and Windows server side:

```bash
# On the Orange Pi
docker logs --tail 100 uvls-edge-pusher
curl -sk https://192.168.127.227:8765/api/config
curl -sk https://192.168.127.227:8765/api/pusher-status
```

```cmd
cd /d "C:\opcv server\uvls-windows-1.0.0"
verify.cmd
```

Wait for at least one push cycle (or run a one-shot capture from the edge web UI)
and confirm the reading appears in the Windows server's `sheetsatu` / data
readings pages.

### 8.1 Edge CA certificate fetch and verification

The Windows server connects to `https://edge-gauge:8765/detect` using the CA
file `config\edge-cert.pem` (`GAUGE_API_CA_FILE`) and
`GAUGE_API_RESOLVE=edge-gauge:8765:<EdgeHost>`. The edge uses a self-signed
certificate (`O=edge-gauge`, `CN=edge-gauge`, SAN `DNS:edge-gauge`, RSA 2048,
3650 days) generated by `edge/Dockerfile.edge` lines 9-13 (the
`RUN openssl req -x509 ...` is lines 10-13).

Fetch options:

**Option A - `fetch-edge-cert.ps1`** (recommended; trust on first use with
fingerprint display):

```powershell
cd "C:\opcv server\uvls-windows-1.0.0"
.\scripts\fetch-edge-cert.ps1 -EdgeHost 192.168.127.227 -EdgePort 8765
```

Optional fingerprint pin:

```powershell
.\scripts\fetch-edge-cert.ps1 -EdgeHost 192.168.127.227 -EdgePort 8765 -ExpectedSha256 <64-hex-sha256>
```

**Option B - `docker cp` from the edge container** (copy the certificate file
directly):

On the Orange Pi:

```bash
docker cp uvls-edge:/app/cert.pem /tmp/edge-cert.pem
```

Then copy `/tmp/edge-cert.pem` to `C:\opcv server\uvls-windows-1.0.0\config\edge-cert.pem` on Windows
(for example with `scp`). The container name is `uvls-edge` (see
`edge/docker-compose.yml` line 8); if your deployment renamed it, use that
container name instead.

**Verify SAN, fingerprint, and expiry.** The Apache bundle includes
`apache\bin\openssl.exe`:

```cmd
cd /d "C:\opcv server\uvls-windows-1.0.0"
.\apache\bin\openssl.exe x509 -in .\config\edge-cert.pem -noout -subject -issuer -dates -ext subjectAltName -fingerprint -sha256
```

Expected certificate properties:

- Subject/issuer: `O = edge-gauge`, `CN = edge-gauge`
- SAN: `DNS:edge-gauge`
- Validity: 3650 days from image build (check `notBefore` and `notAfter`)
- SHA-256 fingerprint: compare with the installer/fetch output, the edge
  container's `/app/cert.pem`, or `-ExpectedSha256` on a later fetch.

Equivalent PowerShell check:

```powershell
$cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2((Resolve-Path .\config\edge-cert.pem).Path)
$cert.Subject
$cert.NotBefore
$cert.NotAfter
$sha256 = [System.Security.Cryptography.SHA256]::Create().ComputeHash($cert.RawData)
([System.BitConverter]::ToString($sha256) -replace '-','').ToLower()
```

**Mandatory re-fetch after any edge image rebuild.** `edge/Dockerfile.edge`
lines 9-13 (specifically the `RUN openssl req -x509 ...` at lines 10-13) run
during the image build, so every image
rebuild (`docker compose up -d --build`, `docker build`, or the edge
auto-update cron that rebuilds) creates a **new** self-signed certificate and
private key. After any edge rebuild:

1. Re-run `fetch-edge-cert.ps1` (or `docker cp` again) and replace
   `config\edge-cert.pem` on Windows.
2. Run `check-edge.php` (or `verify.cmd`) to confirm the TLS handshake
   succeeds.

If the CA file is stale, `check-edge.php` fails with a cURL TLS error (for
example certificate verify failed / unable to get local issuer certificate)
and `verify.ps1` reports FAIL for the check-edge check.

## 9. Backup, restore, and migration summary

- **Backup** (`backup.cmd` -> `backup.ps1`) requires MySQL running. It dumps
  `ua1-1` and copies `uploads\` and `gauge_configs\` plus reference copies of
  `config\server.env`, `config\my.ini`, `config\httpd.conf`, `php\php.ini`,
  and `VERSION.txt` into `runtime\backups\backup-YYYYMMDD-HHMMSS\`, with
  `manifest.json` (sizes and SHA-256 for every file). The backup contains
  database data and secrets; protect it. The backup directory gets the
  restricted ACL (current user, `SYSTEM`, `Administrators`).
- **Restore** (`restore.cmd` -> `restore-backup.ps1`) requires `-BackupPath`
  and `-Force`. It validates the manifest and every file hash before changing
  anything, takes a pre-restore backup automatically, and prints its path. It
  restores the database, `app\uploads`, and `app\gauge_configs`, verifies row
  counts, and starts the server unless `-NoStart`. It does **not** overwrite
  the current `config\server.env`, `config\my.ini`, `config\httpd.conf`, or
  `php\php.ini`; reference copies from the backup are under `reference\` and
  are not applied.
- **Migration** (`migrate.cmd` -> `migrate-data.ps1`) takes an SQL dump,
  uploads directory, optional gauge configs directory, optional edge API key,
  and `-Force`. It stops the server, starts MySQL only, optionally takes a
  pre-migration backup, drops/recreates `ua1-1`, imports the dump, ensures
  `sheetsatu.image_path`, replaces uploads and optionally gauge configs,
  verifies `image_path` files, prints row counts, optionally updates
  `EDGE_API_KEY`, and starts the server unless `-NoStart`.

Do not reuse a backup's `reference\config\server.env` to overwrite a working
configuration unless you intend to restore those credentials and keys; if you
do, copy it manually and verify afterwards.

## 10. Service mode

Windows services are optional. Portable mode (default, started by
`start.cmd`) is fully functional; service mode adds automatic startup at boot.

To install services after a working portable install:

```cmd
cd /d "C:\opcv server\uvls-windows-1.0.0"
install-services.cmd
```

- Services created: `UVLS-MySQL` (MySQL, `--defaults-file` points to this
  bundle's `config\my.ini`) and `UVLS-Apache` (Apache, `-f` points to this
  bundle's `config\httpd.conf`).
- Both are set to automatic startup (`start= auto`); `UVLS-Apache` depends on
  `UVLS-MySQL`.
- Services run as `LocalSystem` (`NT AUTHORITY\SYSTEM`), which is why the
  restricted ACLs include `NT AUTHORITY\SYSTEM`.
- `install-services.ps1` refuses to overwrite an existing service with the same
  name that points outside this bundle.
- `start.ps1`, `stop.ps1`, and `status.ps1` detect services per component. If
  only one of the two services exists, `status.ps1` reports `mixed`. The same
  scripts operate the services instead of portable processes when the service
  exists.

To remove the services:

```cmd
cd /d "C:\opcv server\uvls-windows-1.0.0"
uninstall-services.cmd
```

`uninstall-services.ps1` stops Apache then MySQL, deletes both services via
`sc.exe delete`, and leaves data and configuration untouched. After uninstall
you can return to portable mode with `start.cmd`.

## 11. Troubleshooting

### 11.1 Port 8082 or 3310 is busy

Symptom: `start.ps1` / `stop.ps1` prints a message such as
`Port 8082 is in use by a foreign process (PID <pid>, path '<path>'). Refusing to stop it.`
or `Port <port> is in use by a foreign process for <Component>: PID <pid>, path '<path>'. Left untouched.`
and exits 1.

Cause: another process (IIS, another web server, a previous bundle copy, or a
stale PHP/MySQL process) owns the port. Scripts never kill foreign processes.

Fix:

```cmd
netstat -ano | findstr :8082
netstat -ano | findstr :3310
tasklist /FI "PID eq <pid>"
```

Stop the conflicting service/process yourself, or change the port in
`config\httpd.conf` (`Listen 0.0.0.0:8082`) or `config\my.ini` (`port=3310`)
together with the references in `php\php.ini` (`mysqli.default_port`),
`config\server.env` (`DB_PORT`), and `install.ps1`'s firewall rule, then rerun
`start.cmd`. Check `status.cmd` afterwards.

### 11.2 HTTP 401 from `/api/receive_reading.php`

Cause: the edge's `Authorization: Bearer <key>` does not match
`EDGE_API_KEY` in the Windows bundle's `config\server.env`.

Fix:

- Read the Windows key:
  `Select-String -Path 'C:\opcv server\uvls-windows-1.0.0\config\server.env' -Pattern '^EDGE_API_KEY='`
- Set `api_key` in `edge/runtime/config.json` to match it through the edge web
  UI (`POST /api/config`); the pusher picks it up within one heartbeat tick
  (<= 5 seconds) and no container recreate is required.
- Alternatively, edit `EDGE_API_KEY` in `config\server.env` and restart
  (`stop.cmd` then `start.cmd`); `migrate-data.ps1 -EdgeApiKey <key>` also
  updates it atomically during migration.
- `verify.ps1` explicitly tests: wrong Bearer -> 401, missing Bearer -> 401.

Also check the request URL ends in `/api/receive_reading.php` and the method is
POST (GET with a valid key returns 405).

### 11.3 TLS / CA / edge certificate errors

Symptoms: `check-edge.php` reports `ok:false` with a cURL error such as
`SSL certificate problem: self signed certificate` or `unable to get local
issuer certificate`; `verify.ps1` fails the check-edge check.

Causes and fixes:

- `config\edge-cert.pem` is missing: run
  `.\scripts\fetch-edge-cert.ps1 -EdgeHost 192.168.127.227 -EdgePort 8765`.
- The edge image was rebuilt and the self-signed certificate changed: re-fetch
  the certificate as above (this is mandatory after any edge rebuild; see
  section 8.1).
- `GAUGE_API_RESOLVE` does not match `-EdgeHost`: confirm
  `GAUGE_API_RESOLVE=edge-gauge:8765:<edge-ip>` in `config\server.env`.
- The certificate cannot be reached because the edge IP changed: update
  `-EdgeHost` and the `GAUGE_API_RESOLVE` value, then re-fetch.
- Edge is down or port 8765 unreachable: check on the Orange Pi with
  `docker ps`, `docker logs uvls-edge`, and `curl -k https://127.0.0.1:8765/health`
  (expected `{"status": "ok"}`).

To verify the certificate's SAN, dates, and fingerprint:

```cmd
.\apache\bin\openssl.exe x509 -in .\config\edge-cert.pem -noout -subject -issuer -dates -ext subjectAltName -fingerprint -sha256
```

Expected SAN is `DNS:edge-gauge` and the subject/issuer is `O=edge-gauge`,
`CN=edge-gauge`.

### 11.4 Uploads are unwritable

Symptoms: readings save to the database but images are missing; PHP logs
permission errors for `app\uploads`; `verify.ps1` fails the image check.

Fix:

- Confirm the current user, `NT AUTHORITY\SYSTEM`, and
  `BUILTIN\Administrators` have Modify access:
  `icacls "C:\opcv server\uvls-windows-1.0.0\app\uploads"`
- Re-apply ACLs by re-running the installer's ACL step or restoring the ACL
  manually, for example:
  ```cmd
  icacls "C:\opcv server\uvls-windows-1.0.0\app\uploads" /inheritance:r /grant:r "%USERNAME%:(OI)(CI)M" "NT AUTHORITY\SYSTEM:(OI)(CI)M" "BUILTIN\Administrators:(OI)(CI)M"
  ```
- If you changed the service account from `LocalSystem` to another account,
  grant that account Modify access to `app\uploads`, `app\gauge_configs`,
  `config`, `runtime\logs`, `runtime\sessions`, `runtime\temp`, and
  `runtime\mysql-data`.
- Check `runtime\logs\php-error.log` and `runtime\logs\apache-error.log`.

### 11.5 MySQL authentication or initialization fails

Symptoms: `install.ps1` fails while reading the temporary password or creating
accounts; `status.ps1` reports `Database : ... FAIL`; `backup.ps1` reports
MySQL not reachable.

Checks:

- Read `runtime\logs\mysql-error.log`. If the install was interrupted, the
  temporary root password line may still be present; re-run `install.cmd
  -ResetData` to reinitialize `runtime\mysql-data` (this deletes the existing
  database data in that directory).
- Confirm no other MySQL is listening on `127.0.0.1:3310`
  (`netstat -ano | findstr :3310`) and that a foreign process is not occupying
  the port.
- Confirm the config values match: `DB_HOST=127.0.0.1`, `DB_PORT=3310`,
  `DB_NAME=ua1-1`, `DB_USER=uvls_app` in `config\server.env` and
  `port=3310`, `bind-address=127.0.0.1` in `config\my.ini`.
- Verify the server is running with `mysqladmin ping` via the bundled client,
  or simply run `status.cmd`.
- If `runtime\mysql-data` exists but is corrupted or uninitialized, back up
  what you need, then re-run `install.cmd -ResetData`.
- `verify.ps1` rejects the default/empty root password and confirms the DB
  session timezone is `+07:00`.

### 11.6 Firewall / edge cannot reach port 8082

Symptoms: the edge pusher logs connection timeouts or `Connection refused` /
`No route to host` when pushing to `http://192.168.127.143:8082/api/receive_reading.php`.

Checks:

- On Windows:
  ```cmd
  netsh advfirewall firewall show rule name="UVLS Server HTTP 8082"
  ```
  The rule should be enabled, inbound, TCP, local port 8082, Profile Any,
  RemoteIP LocalSubnet.
- If the rule is missing (for example `-SkipFirewall` was used), create it:
  ```cmd
  netsh advfirewall firewall add rule name="UVLS Server HTTP 8082" dir=in action=allow protocol=TCP localport=8082 profile=any remoteip=localsubnet
  ```
- Public network profile: the installer's rule already includes the Any
  profile, so a network marked Public should not block port 8082. Still prefer
  setting the LAN adapter to Private; other Windows firewall rules and network
  discovery may behave differently on Public.
- Test from the Orange Pi:
  ```bash
  curl -i http://192.168.127.143:8082/login.php
  ```
  A 200 response means the network and firewall are fine; a timeout points to
  firewall/network, while `Connection refused` means Apache is not listening
  on `0.0.0.0:8082` (check `status.cmd`, `config\httpd.conf`).
- Confirm Windows network type: `Get-NetConnectionProfile`.
- If a third-party firewall or domain policy is active, allow TCP 8082 from the
  edge LAN (`192.168.127.0/24`).

### 11.7 Other useful checks

- `status.cmd` output with `-Json`: run
  `powershell.exe -NoProfile -ExecutionPolicy Bypass -File
  .\scripts\status.ps1 -Json`.
- `verify.cmd`: full end-to-end verification, including fail-closed behavior,
  auth, uploads, exports, and blocked paths.
- Logs: `runtime\logs\apache-error.log`,
  `runtime\logs\apache-access.log`, `runtime\logs\php-error.log`,
  `runtime\logs\mysql-error.log`.
- Apache configuration test:
  `.\apache\bin\httpd.exe -t -f .\config\httpd.conf`.
- PHP modules:
  `.\php\php.exe -c .\php\php.ini -m | findstr /i "mysqli curl fileinfo openssl"`.

### 11.8 Gauge image upload errors

Symptom: uploading a gauge image on the `testing.php` page redirects back with
`testing.php?error=<message>` and the error text is one of the messages below.
They come from `app\proses_testing.php` (bundle path for the repository's
`server/proses_testing.php`), which redirects with the URL-encoded message:

- `Gagal mengunggah gambar.` (source lines 17-20): `gauge_image` is missing or
  PHP reported a file-upload error (`$_FILES['gauge_image']['error'] !== UPLOAD_ERR_OK`),
  for example PHP's `upload_max_filesize` / `post_max_size` limits were hit.
  Check `app\php\php.ini` and retry with the image selected.
- `Folder uploads tidak dapat ditulis.` (source lines 31-35): `app\uploads` is
  missing or not writable. Fix the ACLs as described in section 11.4.
- `File bukan gambar.` (source lines 37-41): `getimagesize()` rejected the
  uploaded file, so it is not a valid image (a text file renamed to `.jpg`
  also fails here). Upload a real JPEG/PNG gauge photo.
- `Ukuran gambar terlalu besar. Maks 5MB.` (source lines 42-45): the file is
  larger than 5,000,000 bytes (`$image["size"] > 5000000`). Resize or compress
  the image to 5 MB or less and retry.
- `Gagal menyimpan file.` (source lines 53-56): `move_uploaded_file()` could
  not write the file into `app\uploads`. Check free disk space and the
  `app\uploads` ACLs (section 11.4), then check
  `runtime\logs\php-error.log`.

The redirect uses PHP `urlencode()`, so spaces appear as `+` in the browser
URL (for example `testing.php?error=File+bukan+gambar.`); the page displays
the decoded message above.

## 12. Security notes

- **Pre-existing application issues remain.** The PHP application has known
  SQL injection in multiple files (raw `$_POST`/`$_GET`) and seed passwords
  stored in plaintext in `scripts\sql\fbd_storage.sql`. This bundle does not
  fix them. Restrict LAN access, change the demo account passwords, and plan
  the follow-up application hardening separately.
- **Demo accounts.** The seed database creates `admin`, `ut1`, `ut2`, and
  `guest` with default demo passwords. Change them before production use; the
  installer prints a warning about this.
- **`phpinfo.php` is not shipped.** The build excludes `phpinfo.php` from the
  bundle entirely (`windows/build_bundle.py`, `EXCLUDED_FILES`), and
  `config\httpd.conf` also denies it with a `FilesMatch` rule
  (`^phpinfo\.php$` -> 403) if it is added later. `verify.ps1` checks that
  `/phpinfo.php` never returns 200.
- **Web root isolation.** `DocumentRoot` is `app\`; `config\`, `scripts\`,
  `runtime\`, `apache\`, `php\`, and `mysql\` are outside it. Apache denies
  dotfiles, `.sql`, `.md`, `.log`, `.ini`, `.env`, `.zip`, `.ps1`, `.json`,
  and `.bak` files under `app\`, and denies the whole `app/gauge_configs`
  directory. MySQL listens on `127.0.0.1:3310` only.
- **Secrets.** `config\server.env` contains database passwords and
  `EDGE_API_KEY`. It is ACL-restricted to the installing user,
  `NT AUTHORITY\SYSTEM`, and `BUILTIN\Administrators`. Backups contain copies
  under `reference\` and the full database dump; protect them equally.
- **Temporary passwords.** `install.ps1` redacts the initialization
  temporary root password in `runtime\logs\mysql-error.log` after use, and
  redacts generated secrets from error output.
- **Edge TLS trust.** `fetch-edge-cert.ps1` performs trust on first use and
  never installs the certificate into the Windows trust store. Always verify
  the displayed SHA-256 fingerprint against the edge certificate when it
  changes (for example after an edge rebuild).
- **Services.** `UVLS-MySQL` and `UVLS-Apache` run as `LocalSystem` by
  default. That account has full local privileges; if you need least
  privilege, change the service account and update directory ACLs as
  described in section 5.3.
- **No credentials in this README.** All examples use the deployment address
  or placeholders (`192.168.127.143`, `<edge-api-key>`, `<64-hex-sha256>`, dump
  paths) and read passwords from existing environment variables or config files.
  Never paste real credentials into documentation, chat, or shell history.
