# home-quiz v1.0.1 end-to-end smoke test (Windows PowerShell 5.1 compatible)
# Extracts the release zip (or copies -PackageDir) into a clean ASCII temp directory under
# C:\Users\Public, starts the packaged launcher on high ports (default 19000/19080, never
# 3308/8000), validates HTTP/DB/login/idempotency/backup/stop/restart, writes a markdown
# report and always cleans up its own processes and temp directory.
[CmdletBinding()]
param(
    [string]$ZipPath = '',
    [string]$PackageDir = '',
    [string]$CredentialsPath = '',
    [string]$ReportPath = '',
    [int]$WebPort = 19000,
    [int]$MySqlPort = 19080,
    [int]$StartTimeoutSec = 300,
    [string]$WorkRoot = '',
    [switch]$UseExpandArchive,
    [switch]$KeepWork
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch {}

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition }
$repo = [IO.Path]::GetFullPath((Join-Path $scriptDir '..'))
if (-not $ReportPath) { $ReportPath = Join-Path $repo 'release\smoke-report.md' }
if (-not $CredentialsPath) { $CredentialsPath = Join-Path $repo 'build-artifacts\seed\seed-credentials.json' }

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$peImportsHelper = Join-Path $scriptDir 'Pe-Imports.ps1'
if (-not (Test-Path -LiteralPath $peImportsHelper -PathType Leaf)) {
    Write-Host ("[smoke] Missing helper script: " + $peImportsHelper)
    exit 1
}
. $peImportsHelper

$script:pkgRoot = ''
$script:artifactsDir = ''
$script:psExePath = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
if (-not (Test-Path -LiteralPath $script:psExePath -PathType Leaf)) { $script:psExePath = 'powershell.exe' }

$script:results = New-Object System.Collections.Generic.List[object]
$script:failCount = 0
$script:passCount = 0
$script:lastCheckOk = $false
$script:reportExtra = New-Object System.Collections.Generic.List[string]

function Write-Log([string]$Message) { Write-Host $Message }

function Invoke-ProcessCaptured {
    param(
        [string]$FilePath,
        [string]$Arguments,
        [string]$WorkingDirectory,
        [int]$TimeoutMs,
        [switch]$MinimalPath
    )
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $FilePath
    $psi.Arguments = $Arguments
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $psi.StandardOutputEncoding = $utf8
    $psi.StandardErrorEncoding = $utf8
    if ($MinimalPath) { $psi.EnvironmentVariables['PATH'] = 'C:\Windows\System32' }
    $p = [System.Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutMs)) {
        try { $p.Kill() } catch {}
        try { $p.Dispose() } catch {}
        return [pscustomobject]@{ ExitCode = -999; Out = ''; Err = 'timeout' }
    }
    $p.WaitForExit()
    $out = ''
    $err = ''
    try { $out = $outTask.GetAwaiter().GetResult() } catch {}
    try { $err = $errTask.GetAwaiter().GetResult() } catch {}
    $code = $p.ExitCode
    $p.Dispose()
    return [pscustomobject]@{ ExitCode = $code; Out = $out; Err = $err }
}

function Check([string]$Name, [bool]$Condition, [string]$Detail) {
    $status = 'FAIL'
    if ($Condition) { $status = 'PASS'; $script:passCount++ } else { $script:failCount++ }
    $script:results.Add([pscustomobject]@{ Result = $status; Name = $Name; Detail = $Detail }) | Out-Null
    Write-Log ("[" + $status + "] " + $Name + " :: " + $Detail)
    $script:lastCheckOk = [bool]$Condition
}

# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
function Get-Sha256([string]$Path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = [System.IO.File]::OpenRead($Path)
    try { $hash = $sha.ComputeHash($stream) } finally { $stream.Dispose(); $sha.Dispose() }
    return ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
}

function Test-NoBom([string]$Path) {
    $fs = [System.IO.File]::OpenRead($Path)
    try {
        $b = New-Object byte[] 3
        $n = $fs.Read($b, 0, 3)
        return (-not ($n -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF))
    } finally { $fs.Dispose() }
}

function Read-TextFileRetry([string]$Path) {
    # Start-Process redirection files can briefly stay locked/empty right after exit;
    # open with FileShare.ReadWrite and retry briefly.
    for ($i = 0; $i -lt 40; $i++) {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            try {
                $fs = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
                try {
                    $sr = New-Object System.IO.StreamReader($fs, [Text.Encoding]::UTF8, $true)
                    try { return $sr.ReadToEnd() } finally { $sr.Close() }
                } finally { $fs.Close() }
            } catch {}
        }
        Start-Sleep -Milliseconds 150
    }
    return ''
}

function Read-Props([string]$Path) {
    $map = @{}
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $map }
    foreach ($line in [IO.File]::ReadAllLines($Path, [Text.Encoding]::UTF8)) {
        $t = $line.Trim()
        if ($t.Length -eq 0 -or $t.StartsWith('#') -or $t.StartsWith('!')) { continue }
        $idx = $t.IndexOf('=')
        if ($idx -lt 1) { continue }
        $map[$t.Substring(0, $idx).Trim()] = $t.Substring($idx + 1).Trim()
    }
    return $map
}

function Read-Ini([string]$Path) {
    $map = @{}
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $map }
    foreach ($line in [IO.File]::ReadAllLines($Path, [Text.Encoding]::UTF8)) {
        $t = $line.Trim()
        if ($t.Length -eq 0 -or $t.StartsWith('[') -or $t.StartsWith(';') -or $t.StartsWith('#')) { continue }
        $idx = $t.IndexOf('=')
        if ($idx -lt 1) { continue }
        $map[$t.Substring(0, $idx).Trim().ToLowerInvariant()] = $t.Substring($idx + 1).Trim()
    }
    return $map
}

function Get-Listeners([int]$Port) {
    try {
        return @(Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue)
    } catch {
        $list = New-Object System.Collections.Generic.List[object]
        try {
            $props = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
            foreach ($ep in $props.GetActiveTcpListeners()) {
                if ($ep.Port -eq $Port) {
                    $list.Add([pscustomobject]@{ LocalAddress = $ep.Address; LocalPort = $ep.Port; OwningProcess = 0 }) | Out-Null
                }
            }
        } catch {}
        return $list.ToArray()
    }
}

function Get-ProcInfo([int]$ProcessId) {
    if ($ProcessId -le 0) { return $null }
    try { return (Get-CimInstance Win32_Process -Filter ("ProcessId=" + $ProcessId) -ErrorAction Stop) } catch { return $null }
}

function Get-PackageProcesses([string]$PkgRoot) {
    $items = @()
    try {
        $procs = @(Get-CimInstance Win32_Process -Filter "Name='java.exe' OR Name='mysqld.exe' OR Name='mysql.exe' OR Name='mysqldump.exe'" -ErrorAction SilentlyContinue)
        foreach ($p in $procs) {
            $cl = [string]$p.CommandLine
            if ($cl -and $cl.IndexOf($PkgRoot, [StringComparison]::OrdinalIgnoreCase) -ge 0) { $items += $p }
        }
    } catch {}
    return $items
}

function Wait-PortClosed([int]$Port, [int]$TimeoutSec) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (@(Get-Listeners $Port).Count -eq 0) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return (@(Get-Listeners $Port).Count -eq 0)
}

function Wait-PortListening([int]$Port, [int]$TimeoutSec) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (@(Get-Listeners $Port).Count -gt 0) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return (@(Get-Listeners $Port).Count -gt 0)
}

function Get-HttpStatus([string]$Url) {
    $req = $null
    try {
        $req = [System.Net.HttpWebRequest]::Create($Url)
        $req.Proxy = $null
        $req.Timeout = 10000
        $req.ReadWriteTimeout = 10000
        $req.AllowAutoRedirect = $false
        $resp = $req.GetResponse()
        try {
            $code = [int]$resp.StatusCode
            $len = $resp.ContentLength
            return [pscustomobject]@{ Status = $code; Length = $len; Error = '' }
        } finally { $resp.Close() }
    } catch [System.Net.WebException] {
        if ($_.Exception.Response) {
            try {
                $r = $_.Exception.Response
                $code = [int]$r.StatusCode
                $r.Close()
                return [pscustomobject]@{ Status = $code; Length = -1; Error = '' }
            } catch {}
        }
        return [pscustomobject]@{ Status = 0; Length = -1; Error = $_.Exception.Message }
    } catch {
        return [pscustomobject]@{ Status = 0; Length = -1; Error = $_.Exception.Message }
    }
}

function Invoke-JsonPost([string]$Url, [string]$Body, [System.Net.CookieContainer]$Cookies) {
    $bytes = [Text.Encoding]::UTF8.GetBytes($Body)
    $req = [System.Net.HttpWebRequest]::Create($Url)
    $req.Method = 'POST'
    $req.Proxy = $null
    $req.Timeout = 20000
    $req.ReadWriteTimeout = 20000
    $req.ContentType = 'application/json;charset=UTF-8'
    $req.Accept = 'application/json'
    $req.AllowAutoRedirect = $false
    if ($Cookies) { $req.CookieContainer = $Cookies }
    $req.ContentLength = $bytes.Length
    $s = $req.GetRequestStream()
    try { $s.Write($bytes, 0, $bytes.Length) } finally { $s.Close() }
    $resp = $null
    try {
        $resp = $req.GetResponse()
    } catch [System.Net.WebException] {
        if ($_.Exception.Response) { $resp = $_.Exception.Response } else { return [pscustomobject]@{ Status = 0; Body = ''; Error = $_.Exception.Message } }
    }
    try {
        $code = [int]$resp.StatusCode
        $sr = New-Object System.IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        try { $text = $sr.ReadToEnd() } finally { $sr.Close() }
        return [pscustomobject]@{ Status = $code; Body = $text; Error = '' }
    } finally { $resp.Close() }
}

function Get-LanIPv4 {
    $list = New-Object System.Collections.Generic.List[string]
    try {
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ($nic.OperationalStatus -ne [System.Net.NetworkInformation.OperationalStatus]::Up) { continue }
            if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Loopback) { continue }
            if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Tunnel) { continue }
            $props = $nic.GetIPProperties()
            $hasGateway = $false
            foreach ($gw in $props.GatewayAddresses) {
                if ($gw.Address -and $gw.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and $gw.Address.ToString() -ne '0.0.0.0') { $hasGateway = $true }
            }
            if (-not $hasGateway) { continue }
            foreach ($ua in $props.UnicastAddresses) {
                if ($ua.Address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { continue }
                $ip = $ua.Address.ToString()
                if ($ip -like '127.*' -or $ip -like '169.254.*') { continue }
                if (-not $list.Contains($ip)) { $list.Add($ip) | Out-Null }
            }
        }
    } catch {}
    return $list.ToArray()
}

$script:pkgRoot = ''
$script:artifactsDir = ''

function Invoke-ScriptProcess {
    param(
        [string]$ScriptPath,
        [string]$Arguments,
        [string]$OutFile,
        [string]$ErrFile,
        [int]$TimeoutMs
    )
    # Use file redirection (not pipes): packaged background daemons may inherit stdout
    # handles, which would keep redirected pipes open forever after the launcher exits.
    $argLine = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $ScriptPath + '"'
    if ($Arguments) { $argLine = $argLine + ' ' + $Arguments }
    $savedPath = $env:PATH
    try {
        $env:PATH = 'C:\Windows\System32'
        $p = Start-Process -FilePath $script:psExePath -ArgumentList $argLine -WorkingDirectory $script:pkgRoot -RedirectStandardOutput $OutFile -RedirectStandardError $ErrFile -WindowStyle Hidden -PassThru
    } finally {
        $env:PATH = $savedPath
    }
    $null = $p.Handle
    if (-not $p.WaitForExit($TimeoutMs)) {
        try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch {}
        return [pscustomobject]@{ ExitCode = -999; Out = ''; Err = 'timeout' }
    }
    $p.Refresh()
    $exitCode = $p.ExitCode
    $out = Read-TextFileRetry $OutFile
    $err = Read-TextFileRetry $ErrFile
    return [pscustomobject]@{ ExitCode = $exitCode; Out = $out; Err = $err }
}

function Invoke-Start([string]$Label) {
    $outFile = Join-Path $script:artifactsDir ($Label + '-start-out.txt')
    $errFile = Join-Path $script:artifactsDir ($Label + '-start-err.txt')
    $startPs1 = Join-Path $script:pkgRoot 'xzs-local\Start-Xzs.ps1'
    $argsPart = '-NoOpenBrowser -NoPause -SkipFirewall -MysqlStartPort ' + $MySqlPort + ' -WebStartPort ' + $WebPort
    $r = Invoke-ScriptProcess -ScriptPath $startPs1 -Arguments $argsPart -OutFile $outFile -ErrFile $errFile -TimeoutMs ($StartTimeoutSec * 1000)
    if ($r.ExitCode -eq -999) { throw ("Start-Xzs.ps1 (" + $Label + ") did not finish within " + $StartTimeoutSec + "s") }
    return [pscustomobject]@{ ExitCode = $r.ExitCode; Out = $r.Out; Err = $r.Err; Label = $Label }
}

function Invoke-Stop([string]$Label) {
    $outFile = Join-Path $script:artifactsDir ($Label + '-stop-out.txt')
    $errFile = Join-Path $script:artifactsDir ($Label + '-stop-err.txt')
    $stopPs1 = Join-Path $script:pkgRoot 'xzs-local\Stop-Xzs.ps1'
    $r = Invoke-ScriptProcess -ScriptPath $stopPs1 -Arguments '' -OutFile $outFile -ErrFile $errFile -TimeoutMs 60000
    if ($r.ExitCode -eq -999) {
        return [pscustomobject]@{ ExitCode = -999; Out = ''; Err = 'Stop-Xzs.ps1 timeout'; Label = $Label }
    }
    return [pscustomobject]@{ ExitCode = $r.ExitCode; Out = $r.Out; Err = $r.Err; Label = $Label }
}

function Invoke-Backup([string]$BackupDir) {
    $outFile = Join-Path $script:artifactsDir 'backup-out.txt'
    $errFile = Join-Path $script:artifactsDir 'backup-err.txt'
    $backupPs1 = Join-Path $script:pkgRoot 'xzs-local\Backup-Xzs.ps1'
    $r = Invoke-ScriptProcess -ScriptPath $backupPs1 -Arguments ('-BackupDir "' + $BackupDir + '"') -OutFile $outFile -ErrFile $errFile -TimeoutMs 120000
    if ($r.ExitCode -eq -999) {
        return [pscustomobject]@{ ExitCode = -999; Out = ''; Err = 'Backup-Xzs.ps1 timeout' }
    }
    return [pscustomobject]@{ ExitCode = $r.ExitCode; Out = $r.Out; Err = $r.Err }
}

function Invoke-Sql([string]$Sql, [string]$Tag, [string]$PkgRoot, [string]$IniPath, [int]$MysqlPort) {
    $sqlFile = Join-Path $script:artifactsDir ('sql-' + $Tag + '.sql')
    $outFile = Join-Path $script:artifactsDir ('sql-' + $Tag + '-out.txt')
    $errFile = Join-Path $script:artifactsDir ('sql-' + $Tag + '-err.txt')
    [IO.File]::WriteAllText($sqlFile, $Sql, (New-Object System.Text.UTF8Encoding($false)))
    $mysqlExe = Join-Path $PkgRoot 'xzs-local\mysql-8.4.13-winx64\bin\mysql.exe'
    $argLine = '--defaults-extra-file="' + $IniPath + '" --host=127.0.0.1 --port=' + $MysqlPort + ' --protocol=TCP --default-character-set=utf8mb4 --database=xzs --batch --skip-column-names'
    $p = Start-Process -FilePath $mysqlExe -ArgumentList $argLine -WorkingDirectory $PkgRoot -RedirectStandardInput $sqlFile -RedirectStandardOutput $outFile -RedirectStandardError $errFile -WindowStyle Hidden -PassThru
    $null = $p.Handle
    $exited = $p.WaitForExit(60000)
    if (-not $exited) {
        try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch {}
        throw ("mysql client timeout (" + $Tag + ")")
    }
    $p.Refresh()
    $sqlExit = $p.ExitCode
    $sqlErr = ''
    if (Test-Path -LiteralPath $errFile) { $sqlErr = [IO.File]::ReadAllText($errFile, [Text.Encoding]::UTF8).Trim() }
    if ($sqlExit -ne 0) { throw ("mysql client failed (" + $Tag + ", exit " + $sqlExit + "): " + $sqlErr) }
    $lines = @()
    if (Test-Path -LiteralPath $outFile) {
        $lines = @([IO.File]::ReadAllLines($outFile, [Text.Encoding]::UTF8) | Where-Object { $_.Length -gt 0 })
    }
    $map = @{}
    foreach ($line in $lines) {
        $parts = $line -split "`t", 2
        if ($parts.Count -eq 2) { $map[$parts[0]] = $parts[1] }
    }
    return [pscustomobject]@{ Lines = $lines; Map = $map; Error = $sqlErr }
}

function Test-SqlDumpFile([string]$Path) {
    $hasCreate = $false
    $hasInsert = $false
    $hasUse = $false
    $reader = New-Object System.IO.StreamReader($Path, [Text.Encoding]::UTF8, $true)
    try {
        $buf = New-Object char[] 65536
        $carry = ''
        while (($n = $reader.Read($buf, 0, $buf.Length)) -gt 0) {
            $text = $carry + [string]::new($buf, 0, $n)
            if (-not $hasCreate -and $text.IndexOf('CREATE TABLE', [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hasCreate = $true }
            if (-not $hasInsert -and $text.IndexOf('INSERT INTO', [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hasInsert = $true }
            if (-not $hasUse -and $text.IndexOf('USE `xzs`', [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hasUse = $true }
            if ($hasCreate -and $hasInsert -and $hasUse) { break }
            if ($text.Length -ge 32) { $carry = $text.Substring($text.Length - 32) } else { $carry = $text }
        }
    } finally { $reader.Dispose() }
    return [pscustomobject]@{ HasCreate = $hasCreate; HasInsert = $hasInsert; HasUse = $hasUse }
}

function Stop-PackageFallback([string]$PkgRoot) {
    try {
        $procs = @(Get-CimInstance Win32_Process -Filter "Name='java.exe' OR Name='mysqld.exe'" -ErrorAction SilentlyContinue)
        foreach ($p in $procs) {
            $cl = [string]$p.CommandLine
            if ($cl -and $cl.IndexOf($PkgRoot, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                try { Stop-Process -Id ([int]$p.ProcessId) -Force -ErrorAction SilentlyContinue } catch {}
            }
        }
    } catch {}
}

# ---------------------------------------------------------------------------
# Validation of script parameters before touching anything
# ---------------------------------------------------------------------------
$exitCode = 0
$workRootCreated = $false
$firstStartOutput = ''
$secondStartOutput = ''
$startPs1Exists = $false

try {
    if (-not $ZipPath -and -not $PackageDir) { throw 'Provide -ZipPath or -PackageDir.' }
    if ($WebPort -eq $MySqlPort) { throw 'WebPort and MySqlPort must differ.' }
    if ($WebPort -le 1024 -or $MySqlPort -le 1024 -or $WebPort -gt 65535 -or $MySqlPort -gt 65535) { throw 'Ports must be in 1025..65535.' }
    if ($WebPort -eq 3308 -or $MySqlPort -eq 3308 -or $WebPort -eq 8000 -or $MySqlPort -eq 8000) { throw 'Smoke test refuses to use master ports 3308/8000.' }
    if (-not $WorkRoot) { $WorkRoot = Join-Path $env:PUBLIC ("hq-smoke-" + (Get-Date -Format 'yyyyMMdd-HHmmss') + "-" + $PID) }
    $WorkRoot = [IO.Path]::GetFullPath($WorkRoot)
    if ($WorkRoot -match '[^\x20-\x7E]' -or $WorkRoot.Contains(' ')) { throw ('WorkRoot must be an ASCII path without spaces: ' + $WorkRoot) }
    if ($WorkRoot.Length -lt 10) { throw ('Unsafe WorkRoot: ' + $WorkRoot) }
    if (-not (Test-Path -LiteralPath $CredentialsPath -PathType Leaf)) { throw ('Missing credentials JSON: ' + $CredentialsPath) }
    $cred = Get-Content -LiteralPath $CredentialsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $adminUser = [string]$cred.admin.username
    $adminPass = [string]$cred.admin.password
    $studentUser = [string]$cred.student.username
    $studentPass = [string]$cred.student.password
    if (-not $adminUser -or -not $adminPass -or -not $studentUser -or -not $studentPass) { throw 'Credentials JSON missing admin/student username/password.' }

    if (Test-Path -LiteralPath $WorkRoot) { Remove-Item -LiteralPath $WorkRoot -Recurse -Force }
    New-Item -ItemType Directory -Path $WorkRoot -Force | Out-Null
    $workRootCreated = $true
    $script:artifactsDir = Join-Path $WorkRoot 'artifacts'
    New-Item -ItemType Directory -Path $script:artifactsDir -Force | Out-Null

    # -----------------------------------------------------------------------
    # 0. Extract / copy package
    # -----------------------------------------------------------------------
    $sourceInfo = ''
    if ($ZipPath) {
        $ZipPath = [IO.Path]::GetFullPath($ZipPath)
        if (-not (Test-Path -LiteralPath $ZipPath -PathType Leaf)) { throw ('Missing zip: ' + $ZipPath) }
        $zipInfo = Get-Item -LiteralPath $ZipPath
        $sourceInfo = 'ZipPath=' + $ZipPath + ' size=' + $zipInfo.Length + ' sha256=' + (Get-Sha256 $ZipPath)
        $extractDir = Join-Path $WorkRoot 'unzipped'
        New-Item -ItemType Directory -Path $extractDir -Force | Out-Null
        if ($UseExpandArchive) {
            Expand-Archive -LiteralPath $ZipPath -DestinationPath $extractDir -Force
        } else {
            [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $extractDir)
        }
        $candidates = @($extractDir) + @(Get-ChildItem -LiteralPath $extractDir -Directory | ForEach-Object { $_.FullName })
        $found = $null
        foreach ($c in $candidates) {
            if (Test-Path -LiteralPath (Join-Path $c '启动家庭刷题.cmd') -PathType Leaf) { $found = $c; break }
        }
        if (-not $found) { throw 'Extracted package root not found (missing 启动家庭刷题.cmd).' }
        $script:pkgRoot = [IO.Path]::GetFullPath($found)
    } else {
        $PackageDir = [IO.Path]::GetFullPath($PackageDir)
        if (-not (Test-Path -LiteralPath $PackageDir -PathType Container)) { throw ('Missing PackageDir: ' + $PackageDir) }
        $sourceInfo = 'PackageDir=' + $PackageDir
        $copyDest = Join-Path $WorkRoot 'home-quiz-1.0.1'
        Copy-Item -LiteralPath $PackageDir -Destination $copyDest -Recurse -Force
        $script:pkgRoot = [IO.Path]::GetFullPath($copyDest)
    }
    $pkgRoot = $script:pkgRoot
    Write-Log ("[smoke] WorkRoot: " + $WorkRoot)
    Write-Log ("[smoke] Package root: " + $pkgRoot)
    Write-Log ("[smoke] Ports: web=" + $WebPort + " mysql=" + $MySqlPort)

    # -----------------------------------------------------------------------
    # 1. Package layout & clean initial state
    # -----------------------------------------------------------------------
    Check 'workroot_ascii_no_spaces' ($WorkRoot -notmatch '[^\x20-\x7E]' -and -not $WorkRoot.Contains(' ')) ('WorkRoot=' + $WorkRoot)
    $layoutItems = @('启动家庭刷题.cmd', '停止家庭刷题.cmd', '备份数据.cmd', 'Start-Local.cmd', 'Stop-All.cmd', '使用说明.txt', '初始账号密码.txt', 'VERSION', 'CHECKSUMS.sha256',
        'xzs-local\Start-Xzs.ps1', 'xzs-local\Start-Xzs.cmd', 'xzs-local\Stop-Xzs.ps1', 'xzs-local\Backup-Xzs.ps1', 'xzs-local\Ensure-Network.ps1',
        'xzs-local\jre\bin\java.exe', 'xzs-local\mysql-8.4.13-winx64\bin\mysqld.exe',
        'xzs-mysql\docker\release\xzs-3.9.0.jar', 'seed\xzs-seed.sql', 'licenses\xzs-AGPLv3.txt', 'licenses\xzs-SOURCE-OFFER.txt')
    $missingLayout = @()
    foreach ($it in $layoutItems) { if (-not (Test-Path -LiteralPath (Join-Path $pkgRoot $it) -PathType Leaf)) { $missingLayout += $it } }
    Check 'package_layout_chinese_names' ($missingLayout.Count -eq 0) ('checked=' + $layoutItems.Count + ' missing=' + $missingLayout.Count)
    $forbiddenLayout = @('.git', '.gitignore', 'AGENTS.md', 'README.md', 'Check-GoStatus.cmd', 'Check-GoStatus.ps1', 'Start-Tunnel.cmd', 'xzs-local\cloudflared.exe', 'xzs-local\mysql-data', 'xzs-local\logs', 'xzs-local\application-local.properties', 'xzs-local\mysql-root.ini', 'xzs-local\mysql-8.4.13-winx64.zip')
    $presentForbidden = @()
    foreach ($it in $forbiddenLayout) { if (Test-Path -LiteralPath (Join-Path $pkgRoot $it)) { $presentForbidden += $it } }
    Check 'package_forbidden_absent' ($presentForbidden.Count -eq 0) ('forbiddenPresent=' + $presentForbidden.Count)
    $preProps = Join-Path $pkgRoot 'xzs-local\application-local.properties'
    $preIni = Join-Path $pkgRoot 'xzs-local\mysql-root.ini'
    $preData = Join-Path $pkgRoot 'xzs-local\mysql-data'
    Check 'fresh_package_no_runtime_files' (-not (Test-Path -LiteralPath $preProps) -and -not (Test-Path -LiteralPath $preIni) -and -not (Test-Path -LiteralPath $preData)) 'no application-local.properties / mysql-root.ini / mysql-data before first start'
    Check 'ports_free_before_start' ((@(Get-Listeners $WebPort).Count -eq 0) -and (@(Get-Listeners $MySqlPort).Count -eq 0)) ('web=' + $WebPort + ' mysql=' + $MySqlPort + ' both free')

    # -----------------------------------------------------------------------
    # 1b. v1.0.1 clean-Windows runtime DLL and firewall ordering checks
    # -----------------------------------------------------------------------
    Write-Log '[smoke] v1.0.1 runtime DLL and firewall fix checks...'
    $packageMysqlBin = Join-Path $pkgRoot 'xzs-local\mysql-8.4.13-winx64\bin'
    $packageJreBin = Join-Path $pkgRoot 'xzs-local\jre\bin'
    $mysqlPeExes = @('mysqld.exe', 'mysql.exe', 'mysqladmin.exe', 'mysqldump.exe')
    $osSystemDlls = @('kernel32.dll', 'user32.dll', 'shell32.dll', 'advapi32.dll', 'secur32.dll', 'dbghelp.dll', 'rpcrt4.dll', 'ws2_32.dll', 'dnsapi.dll')
    $osSet = @{}
    foreach ($s in $osSystemDlls) { $osSet[$s] = $true }
    $peImports = @{}
    $peParseErrors = @()
    foreach ($exe in $mysqlPeExes) {
        $exePath = Join-Path $packageMysqlBin $exe
        try {
            $imports = @(Get-PeImportedDlls -Path $exePath)
            if ($imports.Count -eq 0) { $peParseErrors += ($exe + ':empty') } else { $peImports[$exe] = $imports }
        } catch {
            $peParseErrors += ($exe + ':' + $_.Exception.Message)
        }
    }
    Check 'mysql_binaries_pe_import_tables_parsed' ($peParseErrors.Count -eq 0 -and $peImports.Count -eq 4) ('binaries=4 parsed=' + $peImports.Count + ' errors=' + $peParseErrors.Count)

    $runtimeDlls = @()
    $bundledDlls = @()
    $unresolvedImports = @()
    foreach ($exe in $mysqlPeExes) {
        if (-not $peImports.ContainsKey($exe)) { continue }
        foreach ($dll in @($peImports[$exe])) {
            $k = $dll.ToLowerInvariant()
            if ($osSet.ContainsKey($k)) { continue }
            $inMysql = Join-Path $packageMysqlBin $k
            if (-not (Test-Path -LiteralPath $inMysql -PathType Leaf)) {
                $unresolvedImports += ($exe + ' -> ' + $dll)
                continue
            }
            $inJre = Join-Path $packageJreBin $k
            if (Test-Path -LiteralPath $inJre -PathType Leaf) {
                if ($runtimeDlls -notcontains $k) { $runtimeDlls += $k }
            } else {
                if ($bundledDlls -notcontains $k) { $bundledDlls += $k }
            }
        }
    }
    $runtimeDlls = @($runtimeDlls | Sort-Object)
    $bundledDlls = @($bundledDlls | Sort-Object)
    Check 'mysql_pe_non_system_imports_resolved' ($unresolvedImports.Count -eq 0 -and $bundledDlls.Count -ge 4 -and $runtimeDlls.Count -ge 16) ('unresolved=' + $unresolvedImports.Count + ', bundledInMysqlBin=' + $bundledDlls.Count + ' [' + ($bundledDlls -join ', ') + '], runtimeFromJre=' + $runtimeDlls.Count)

    $runtimeHashMismatch = @()
    foreach ($dll in $runtimeDlls) {
        if ((Get-Sha256 (Join-Path $packageMysqlBin $dll)) -ne (Get-Sha256 (Join-Path $packageJreBin $dll))) { $runtimeHashMismatch += $dll }
    }
    $missingCore = @()
    foreach ($dll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')) {
        if (-not (Test-Path -LiteralPath (Join-Path $packageMysqlBin $dll) -PathType Leaf)) { $missingCore += $dll }
        elseif (-not (Test-Path -LiteralPath (Join-Path $packageJreBin $dll) -PathType Leaf)) { $missingCore += ($dll + '(jreMissing)') }
    }
    $apiSetRuntime = @($runtimeDlls | Where-Object { $_ -like 'api-ms-win-crt-*' })
    Check 'mysql_vc_runtime_dlls_complete_and_match_jre' ($runtimeHashMismatch.Count -eq 0 -and $missingCore.Count -eq 0 -and $apiSetRuntime.Count -ge 13) ('runtimeDlls=' + $runtimeDlls.Count + ' corePresent=' + ($missingCore.Count -eq 0) + ' api-ms-win-crt=' + $apiSetRuntime.Count + ' hashMismatch=' + $runtimeHashMismatch.Count + ' [' + ($runtimeDlls -join ', ') + ']')
    $ucrtBin = Join-Path $packageMysqlBin 'ucrtbase.dll'
    $ucrtJre = Join-Path $packageJreBin 'ucrtbase.dll'
    $ucrtOk = (Test-Path -LiteralPath $ucrtBin -PathType Leaf) -and (Test-Path -LiteralPath $ucrtJre -PathType Leaf) -and ((Get-Sha256 $ucrtBin) -eq (Get-Sha256 $ucrtJre))
    Check 'mysql_ucrtbase_dll_present_and_matches_jre' $ucrtOk 'ucrtbase.dll present in mysql\bin and hash equals jre\bin copy'

    $versionResults = @()
    $versionFailures = @()
    foreach ($exe in $mysqlPeExes) {
        $r = Invoke-ProcessCaptured -FilePath (Join-Path $packageMysqlBin $exe) -Arguments '--version' -WorkingDirectory $packageMysqlBin -TimeoutMs 30000 -MinimalPath
        $firstLine = ''
        if ($r.Out) {
            $firstLine = [string](@($r.Out -split "`r?`n") | Where-Object { $_.Trim().Length -gt 0 } | Select-Object -First 1)
            $firstLine = $firstLine.Trim()
        }
        $versionResults += ($exe + ':exit=' + $r.ExitCode + ' [' + $firstLine + ']')
        if ($r.ExitCode -ne 0) {
            $versionFailures += ($exe + ':exit=' + $r.ExitCode + $(if ($r.Err) { ' err=' + $r.Err.Trim() } else { '' }))
        }
    }
    Check 'mysql_binaries_minimal_path_version_exit0' ($versionFailures.Count -eq 0) ('PATH=C:\Windows\System32 only; ' + ($versionResults -join ' | '))

    $startScriptPath = Join-Path $pkgRoot 'xzs-local\Start-Xzs.ps1'
    $stopScriptPath = Join-Path $pkgRoot 'xzs-local\Stop-Xzs.ps1'
    $backupScriptPath = Join-Path $pkgRoot 'xzs-local\Backup-Xzs.ps1'
    $ensureScriptPath = Join-Path $pkgRoot 'xzs-local\Ensure-Network.ps1'
    $startScriptText = [IO.File]::ReadAllText($startScriptPath, [Text.Encoding]::UTF8)
    $stopScriptText = [IO.File]::ReadAllText($stopScriptPath, [Text.Encoding]::UTF8)
    $backupScriptText = [IO.File]::ReadAllText($backupScriptPath, [Text.Encoding]::UTF8)
    $ensureScriptText = [IO.File]::ReadAllText($ensureScriptPath, [Text.Encoding]::UTF8)

    $anyBindHit = [regex]::IsMatch($startScriptText, 'IPAddress\]::Any|IPAddress::Any')
    $findFreePortAddressHit = [regex]::IsMatch($startScriptText, 'Find-FreePort[^\r\n]*-Address')
    $loopbackBindPresent = $startScriptText.Contains('[System.Net.IPAddress]::Loopback, $Port')
    Check 'start_script_port_probe_no_any_bind' ((-not $anyBindHit) -and (-not $findFreePortAddressHit) -and $loopbackBindPresent) ('IPAddress.Any=' + $anyBindHit + ', Find-FreePort-Address=' + $findFreePortAddressHit + ', loopbackListener=' + $loopbackBindPresent)

    $startLines = @([IO.File]::ReadAllLines($startScriptPath, [Text.Encoding]::UTF8))
    $fwLineNums = @()
    $webStartLineNums = @()
    for ($i = 0; $i -lt $startLines.Count; $i++) {
        if ($startLines[$i] -match 'Invoke-FirewallEnsure -Port \$webPort -JavaPath \$java') { $fwLineNums += ($i + 1) }
        if ($startLines[$i] -match 'Start-WebProcess -Settings') { $webStartLineNums += ($i + 1) }
    }
    $orderOk = ($fwLineNums.Count -eq 2 -and $webStartLineNums.Count -eq 2 -and $fwLineNums[0] -lt $webStartLineNums[0] -and $fwLineNums[1] -lt $webStartLineNums[1] -and $fwLineNums[1] -gt $webStartLineNums[0])
    Check 'start_script_firewall_before_start_web_process' $orderOk ('firewallCalls=' + ($fwLineNums -join ',') + ' webStartCalls=' + ($webStartLineNums -join ',') + ' orderOK=' + $orderOk)

    $hintPresent = ($startScriptText.Contains('-1073741515') -and $startScriptText.Contains('0xC0000135') -and $startScriptText.Contains('缺少 VC++ 运行库 DLL') -and $startScriptText.Contains('mysql-8.4.13-winx64\bin') -and $startScriptText.Contains('jre\bin'))
    Check 'start_script_missing_vc_runtime_error_hint' $hintPresent 'handles exit -1073741515 / 0xC0000135 with clear Chinese VC++ runtime guidance'

    # F1 (v1.0.1 patch): cold-start timeout and first-init failure cleanup regression guards
    $waitTimeout = 0
    if ($startScriptText -match 'function\s+Wait-MySqlListener\s*\([^\)]*\$TimeoutSec\s*=\s*(\d+)') {
        try { $waitTimeout = [int]$Matches[1] } catch { $waitTimeout = 0 }
    }
    Check 'start_script_mysql_wait_timeout_ge_180' ($waitTimeout -ge 180) ('Wait-MySqlListener default TimeoutSec=' + $waitTimeout + ' (required >=180)')

    $patienceHint = ($startScriptText.Contains('请耐心等待') -and $startScriptText.Contains('不要关闭窗口') -and $startScriptText.Contains('3 分钟'))
    Check 'start_script_first_init_patience_hint' $patienceHint 'first-start prints patience hint (3 minutes / do not close window)'

    $stopperDefined = [regex]::IsMatch($startScriptText, 'function\s+Stop-MySqlByDataDir\s*\(\[string\]\$TargetDataDir')
    $stopperUsesWin32 = [regex]::IsMatch($startScriptText, "function\s+Stop-MySqlByDataDir[\s\S]*?Get-CimInstance\s+Win32_Process\s+-Filter\s+""Name='mysqld\.exe'""")
    $stopperMatchesDataDir = [regex]::IsMatch($startScriptText, 'function\s+Stop-MySqlByDataDir[\s\S]*?Test-CommandLineHasPath\s+\$cl\s+\$target')
    $initFailIdx = $startScriptText.IndexOf('if ((-not $initCompleted) -and')
    $initFailBlock = ''
    if ($initFailIdx -ge 0) { $initFailBlock = $startScriptText.Substring($initFailIdx) }
    $cleanupUsesStopper = $initFailBlock.Contains('Stop-MySqlByDataDir -TargetDataDir $dataDir -Process $mysqlProc')
    $cleanupNoListenerDependency = ($initFailBlock.IndexOf('Get-ListenerAny') -lt 0)
    $cleanupRetry = [regex]::IsMatch($initFailBlock, 'for\s*\(\s*\$try\s*=\s*1;\s*\$try\s*-le\s*5\s*;')
    $cleanupManualHint = ($initFailBlock.Contains('手动删除') -and $initFailBlock.Contains('mysql-data'))
    $f1CleanupOk = ($stopperDefined -and $stopperUsesWin32 -and $stopperMatchesDataDir -and $cleanupUsesStopper -and $cleanupNoListenerDependency -and $cleanupRetry -and $cleanupManualHint)
    Check 'start_script_init_failure_cleanup_by_datadir' $f1CleanupOk ('Stop-MySqlByDataDir=' + $stopperDefined + ' Win32_Process=' + $stopperUsesWin32 + ' dataDirMatch=' + $stopperMatchesDataDir + ' cleanupCall=' + $cleanupUsesStopper + ' noListenerOnly=' + $cleanupNoListenerDependency + ' retry5=' + $cleanupRetry + ' manualHint=' + $cleanupManualHint)

    $pathPrependOk = $true
    foreach ($t in @($startScriptText, $stopScriptText, $backupScriptText)) {
        if (-not ($t.Contains('function Add-JreBinToPath') -and $t.Contains('Add-JreBinToPath') -and $t.Contains('$env:PATH = $normalized'))) { $pathPrependOk = $false }
    }
    Check 'launcher_scripts_prepend_jre_bin_to_path' $pathPrependOk 'Start-Xzs.ps1, Stop-Xzs.ps1, Backup-Xzs.ps1 define/call Add-JreBinToPath (dedupe + prefix)'

    $ensJavaParam = $ensureScriptText.Contains('[string]$JavaPath')
    $ensProgram = $ensureScriptText.Contains('-Program $javaFull')
    $ensAppFilter = $ensureScriptText.Contains('Get-NetFirewallApplicationFilter')
    $idxSet = $ensureScriptText.IndexOf('Set-NetConnectionProfile')
    $idxRemove = $ensureScriptText.IndexOf('Remove-NetFirewallRule')
    $idxNew = $ensureScriptText.IndexOf('New-NetFirewallRule')
    $ensOrderOk = ($idxSet -ge 0 -and $idxRemove -ge 0 -and $idxNew -ge 0 -and $idxSet -lt $idxRemove -and $idxRemove -lt $idxNew)
    Check 'ensure_network_public_first_program_rule' ($ensJavaParam -and $ensProgram -and $ensAppFilter -and $ensOrderOk) ('JavaPath=' + $ensJavaParam + ' Program=' + $ensProgram + ' AppFilterVerify=' + $ensAppFilter + ' order(Public->RemoveOld->AddNew)=' + $ensOrderOk)

    $ps1Files = @(Get-ChildItem -LiteralPath (Join-Path $pkgRoot 'xzs-local') -Filter '*.ps1' -File)
    $parseIssues = @()
    foreach ($pf in $ps1Files) {
        $tokens = $null
        $errs = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($pf.FullName, [ref]$tokens, [ref]$errs)
        if ($errs -and $errs.Count -gt 0) { $parseIssues += ($pf.Name + ':' + $errs.Count) }
    }
    $isPs51 = ($PSVersionTable.PSVersion.Major -eq 5 -and $PSVersionTable.PSVersion.Minor -eq 1)
    Check 'package_ps1_parse_windows_powershell_51' ($ps1Files.Count -ge 4 -and $parseIssues.Count -eq 0 -and $isPs51) ('runnerPS=' + $PSVersionTable.PSVersion.ToString() + ' (PS5.1=' + $isPs51 + '), files=' + $ps1Files.Count + ', parseIssues=' + $parseIssues.Count)

    # -----------------------------------------------------------------------
    # 2. First start (seed init)
    # -----------------------------------------------------------------------
    Write-Log '[smoke] First start (first-time init from seed)...'
    $start1 = Invoke-Start 'first'
    $firstStartOutput = $start1.Out
    Check 'first_start_exit0' ($start1.ExitCode -eq 0) ('exit=' + $start1.ExitCode + ' stderrLen=' + $start1.Err.Length)
    if (-not $script:lastCheckOk) {
        $tail = ($start1.Out + "`n" + $start1.Err)
        if ($tail.Length -gt 1200) { $tail = $tail.Substring($tail.Length - 1200) }
        $script:reportExtra.Add('First start output tail:') | Out-Null
        $script:reportExtra.Add('```') | Out-Null
        $script:reportExtra.Add($tail) | Out-Null
        $script:reportExtra.Add('```') | Out-Null
        throw 'First start failed.'
    }
    $seedIdx = $start1.Out.IndexOf('seed\xzs-seed.sql')
    $srcSeed = ($start1.Out -match 'seed\\xzs-seed\.sql') -or ($start1.Out -match 'seed/xzs-seed\.sql')
    Check 'first_start_uses_seed_database' $srcSeed ('output mentions seed\xzs-seed.sql as import source (outLen=' + $start1.Out.Length + ', idx=' + $seedIdx + ', regex=' + ($start1.Out -match 'seed[\\/]xzs-seed\.sql') + ')')
    Check 'first_start_not_schema_fallback' (-not ($start1.Out -match 'xzs-mysql\\sql\\xzs-mysql\.sql')) 'output does not mention fallback xzs-mysql.sql'

    $propsPath = Join-Path $pkgRoot 'xzs-local\application-local.properties'
    $iniPath = Join-Path $pkgRoot 'xzs-local\mysql-root.ini'
    if (-not (Test-Path -LiteralPath $propsPath -PathType Leaf)) { throw 'application-local.properties was not generated.' }
    if (-not (Test-Path -LiteralPath $iniPath -PathType Leaf)) { throw 'mysql-root.ini was not generated.' }
    Check 'config_properties_no_bom' (Test-NoBom $propsPath) 'application-local.properties has no UTF-8 BOM'
    Check 'config_ini_no_bom' (Test-NoBom $iniPath) 'mysql-root.ini has no UTF-8 BOM'
    $props = Read-Props $propsPath
    $ini = Read-Ini $iniPath
    $actualWebPort = 0
    $actualMysqlPort = 0
    if ([string]$props['server.port'] -match '^\d+$') { $actualWebPort = [int]$props['server.port'] }
    if ([string]$ini['port'] -match '^\d+$') { $actualMysqlPort = [int]$ini['port'] }
    Check 'config_server_address' ([string]$props['server.address'] -eq '0.0.0.0') ('server.address=' + [string]$props['server.address'])
    Check 'config_web_port' ($actualWebPort -eq $WebPort) ('server.port=' + $actualWebPort + ' expected=' + $WebPort)
    Check 'config_mysql_port' ($actualMysqlPort -eq $MySqlPort) ('mysql-root.ini port=' + $actualMysqlPort + ' expected=' + $MySqlPort)
    $jdbcExpected = 'jdbc:mysql://127.0.0.1:' + $actualMysqlPort + '/xzs'
    $jdbcActual = [string]$props['spring.datasource.url']
    Check 'config_jdbc_loopback' ($jdbcActual.StartsWith($jdbcExpected, [StringComparison]::OrdinalIgnoreCase)) ('spring.datasource.url=' + $jdbcActual)
    Check 'config_generated_files' ((Test-Path -LiteralPath (Join-Path $pkgRoot 'xzs-local\mysql-data') -PathType Container) -and (Test-Path -LiteralPath (Join-Path $pkgRoot 'xzs-local\logs') -PathType Container)) 'mysql-data and logs created under xzs-local'
    $logOut = Join-Path $pkgRoot 'xzs-local\logs\mysql-import-out.log'
    $logErr = Join-Path $pkgRoot 'xzs-local\logs\mysql-import-err.log'
    $errLen = 0
    if (Test-Path -LiteralPath $logErr -PathType Leaf) { $errLen = (Get-Item -LiteralPath $logErr).Length }
    Check 'seed_import_no_stderr' ($errLen -eq 0) ('mysql-import-err.log bytes=' + $errLen)

    # Listeners & process ownership
    $mysqlL = @(Get-Listeners $actualMysqlPort)
    $webL = @(Get-Listeners $actualWebPort)
    $mysqlAddrOk = ($mysqlL.Count -ge 1)
    $mysqlPid = 0
    if ($mysqlAddrOk) {
        foreach ($l in $mysqlL) {
            if ([string]$l.LocalAddress -ne '127.0.0.1') { $mysqlAddrOk = $false }
        }
        $mysqlPid = [int]$mysqlL[0].OwningProcess
    }
    $mysqlProc = Get-ProcInfo $mysqlPid
    $mysqlProcName = ''
    $mysqlCmd = ''
    if ($mysqlProc) { $mysqlProcName = [string]$mysqlProc.Name; $mysqlCmd = [string]$mysqlProc.CommandLine }
    Check 'mysql_listener_loopback_only' ($mysqlL.Count -ge 1 -and $mysqlAddrOk) ('listeners=' + $mysqlL.Count + ' addresses=' + (($mysqlL | ForEach-Object { [string]$_.LocalAddress }) -join ',') + ' port=' + $actualMysqlPort)
    Check 'mysql_process_is_packaged' ($mysqlProcName -ieq 'mysqld.exe' -and $mysqlCmd.IndexOf($pkgRoot, [StringComparison]::OrdinalIgnoreCase) -ge 0) ('pid=' + $mysqlPid + ' name=' + $mysqlProcName + ' cmdline_contains_pkgroot=True')

    $webL = @(Get-Listeners $actualWebPort)
    $webAddrOk = ($webL.Count -ge 1)
    $webPid = 0
    if ($webAddrOk) {
        foreach ($l in $webL) {
            if ([string]$l.LocalAddress -ne '0.0.0.0') { $webAddrOk = $false }
        }
        $webPid = [int]$webL[0].OwningProcess
    }
    $webProc = Get-ProcInfo $webPid
    $webProcName = ''
    $webCmd = ''
    $webExe = ''
    if ($webProc) { $webProcName = [string]$webProc.Name; $webCmd = [string]$webProc.CommandLine; $webExe = [string]$webProc.ExecutablePath }
    $expectedJavaExe = Join-Path $pkgRoot 'xzs-local\jre\bin\java.exe'
    Check 'web_listener_all_interfaces' ($webL.Count -ge 1 -and $webAddrOk) ('listeners=' + $webL.Count + ' addresses=' + (($webL | ForEach-Object { [string]$_.LocalAddress }) -join ',') + ' port=' + $actualWebPort)
    Check 'web_process_is_packaged_jre' ($webProcName -ieq 'java.exe' -and $webExe -ieq $expectedJavaExe -and $webCmd.IndexOf($pkgRoot, [StringComparison]::OrdinalIgnoreCase) -ge 0) ('pid=' + $webPid + ' name=' + $webProcName + ' exe=' + $webExe)

    # HTTP checks
    foreach ($ep in @('student/index.html', 'admin/index.html')) {
        $urlLocal = 'http://127.0.0.1:' + $actualWebPort + '/' + $ep
        $r = Get-HttpStatus $urlLocal
        Check ('http_local_' + ($ep -replace '[/.]', '_')) ($r.Status -eq 200) ('GET ' + $urlLocal + ' -> HTTP ' + $r.Status + ' len=' + $r.Length + $(if ($r.Error) { ' err=' + $r.Error } else { '' }))
    }
    $lanIps = @(Get-LanIPv4)
    Check 'lan_ip_detected' ($lanIps.Count -ge 1) ('LAN IPv4=' + ($lanIps -join ', '))
    foreach ($ip in $lanIps) {
        foreach ($ep in @('student/index.html', 'admin/index.html')) {
            $urlLan = 'http://' + $ip + ':' + $actualWebPort + '/' + $ep
            $r = Get-HttpStatus $urlLan
            Check ('http_lan_' + ($ip -replace '\.', '_') + '_' + ($ep -replace '[/.]', '_')) ($r.Status -eq 200) ('GET ' + $urlLan + ' -> HTTP ' + $r.Status + ' len=' + $r.Length + $(if ($r.Error) { ' err=' + $r.Error } else { '' }))
        }
    }

    # -----------------------------------------------------------------------
    # 3. Database assertions (before login writes t_user_event_log)
    # -----------------------------------------------------------------------
    Write-Log '[smoke] Database assertions...'
    $seedSql = @'
SELECT 'TOTAL_Q', COUNT(*) FROM t_question;
SELECT 'BIO_Q', COUNT(*) FROM t_question q JOIN t_subject s ON q.subject_id=s.id WHERE s.name='生物';
SELECT 'CHEM_Q', COUNT(*) FROM t_question q JOIN t_subject s ON q.subject_id=s.id WHERE s.name='化学';
SELECT 'BAD_GRADE_Q', COUNT(*) FROM t_question WHERE grade_level <> 12 OR grade_level IS NULL;
SELECT 'DELETED_Q', COUNT(*) FROM t_question WHERE deleted <> b'0';
SELECT 'TOTAL_P', COUNT(*) FROM t_exam_paper;
SELECT 'BIO_P', COUNT(*) FROM t_exam_paper p JOIN t_subject s ON p.subject_id=s.id WHERE s.name='生物';
SELECT 'CHEM_P', COUNT(*) FROM t_exam_paper p JOIN t_subject s ON p.subject_id=s.id WHERE s.name='化学';
SELECT 'BAD_GRADE_P', COUNT(*) FROM t_exam_paper WHERE grade_level <> 12 OR grade_level IS NULL;
SELECT 'USERS', COUNT(*) FROM t_user;
SELECT 'ADMIN_OK', COUNT(*) FROM t_user WHERE user_name='admin' AND role=3 AND deleted=b'0';
SELECT 'STUDENT_OK', COUNT(*) FROM t_user WHERE user_name='student' AND user_level=12 AND deleted=b'0';
SELECT 'TABLES', COUNT(*) FROM information_schema.tables WHERE table_schema='xzs';
SELECT 'PAPER_ITEMS', COUNT(*) FROM t_exam_paper p JOIN t_text_content t ON p.frame_text_content_id=t.id JOIN JSON_TABLE(CAST(t.content AS JSON), '$[*].questionItems[*]' COLUMNS (id INT PATH '$.id')) jt;
SELECT 'PAPER_DISTINCT_Q', COUNT(DISTINCT jt.id) FROM t_exam_paper p JOIN t_text_content t ON p.frame_text_content_id=t.id JOIN JSON_TABLE(CAST(t.content AS JSON), '$[*].questionItems[*]' COLUMNS (id INT PATH '$.id')) jt;
SELECT 'Q_NOT_IN_PAPER', COUNT(*) FROM t_question q WHERE NOT EXISTS (SELECT 1 FROM t_exam_paper p JOIN t_text_content t ON p.frame_text_content_id=t.id JOIN JSON_TABLE(CAST(t.content AS JSON), '$[*].questionItems[*]' COLUMNS (id INT PATH '$.id')) jt WHERE jt.id=q.id);
SELECT 'Q_NOT_ONCE_IN_PAPER', COUNT(*) FROM (SELECT jt.id FROM t_exam_paper p JOIN t_text_content t ON p.frame_text_content_id=t.id JOIN JSON_TABLE(CAST(t.content AS JSON), '$[*].questionItems[*]' COLUMNS (id INT PATH '$.id')) jt GROUP BY jt.id HAVING COUNT(*) <> 1) d;
SELECT 'BAD_PAPER_COUNTS', COUNT(*) FROM (SELECT p.id FROM t_exam_paper p JOIN t_text_content t ON p.frame_text_content_id=t.id JOIN JSON_TABLE(CAST(t.content AS JSON), '$[*].questionItems[*]' COLUMNS (id INT PATH '$.id')) jt GROUP BY p.id, p.question_count HAVING COUNT(*) <> p.question_count) d;
SELECT 'RUNTIME_ROWS', CONCAT_WS(',', (SELECT COUNT(*) FROM t_exam_paper_answer), (SELECT COUNT(*) FROM t_exam_paper_question_customer_answer), (SELECT COUNT(*) FROM t_message), (SELECT COUNT(*) FROM t_message_user), (SELECT COUNT(*) FROM t_task_exam), (SELECT COUNT(*) FROM t_task_exam_customer_answer), (SELECT COUNT(*) FROM t_user_event_log), (SELECT COUNT(*) FROM t_user_token));
SELECT 'PAPER_TYPE1', COUNT(*) FROM t_exam_paper WHERE paper_type=1 AND deleted=b'0';
'@
    $db = Invoke-Sql -Sql $seedSql -Tag 'seed' -PkgRoot $pkgRoot -IniPath $iniPath -MysqlPort $actualMysqlPort
    $m = $db.Map
    Check 'db_question_total_2396' ([string]$m['TOTAL_Q'] -eq '2396') ('t_question COUNT=' + $m['TOTAL_Q'])
    Check 'db_question_bio_1000' ([string]$m['BIO_Q'] -eq '1000') ('生物 questions=' + $m['BIO_Q'])
    Check 'db_question_chem_1396' ([string]$m['CHEM_Q'] -eq '1396') ('化学 questions=' + $m['CHEM_Q'])
    Check 'db_all_questions_grade12' ([string]$m['BAD_GRADE_Q'] -eq '0') ('grade_level<>12 count=' + $m['BAD_GRADE_Q'])
    Check 'db_no_deleted_questions' ([string]$m['DELETED_Q'] -eq '0') ('deleted questions=' + $m['DELETED_Q'])
    Check 'db_papers_total_121' ([string]$m['TOTAL_P'] -eq '121') ('t_exam_paper COUNT=' + $m['TOTAL_P'])
    Check 'db_papers_bio_50' ([string]$m['BIO_P'] -eq '50') ('生物 papers=' + $m['BIO_P'])
    Check 'db_papers_chem_71' ([string]$m['CHEM_P'] -eq '71') ('化学 papers=' + $m['CHEM_P'])
    Check 'db_papers_grade12' ([string]$m['BAD_GRADE_P'] -eq '0') ('papers grade_level<>12 count=' + $m['BAD_GRADE_P'])
    Check 'db_users_2' ([string]$m['USERS'] -eq '2') ('t_user COUNT=' + $m['USERS'])
    Check 'db_admin_role3' ([string]$m['ADMIN_OK'] -eq '1') ('admin role=3 active=' + $m['ADMIN_OK'])
    Check 'db_student_level12' ([string]$m['STUDENT_OK'] -eq '1') ('student user_level=12 active=' + $m['STUDENT_OK'])
    Check 'db_schema_tables_13' ([string]$m['TABLES'] -eq '13') ('xzs tables=' + $m['TABLES'])
    Check 'db_paper_items_2396' ([string]$m['PAPER_ITEMS'] -eq '2396') ('frame questionItems total=' + $m['PAPER_ITEMS'])
    Check 'db_distinct_questions_in_papers_2396' ([string]$m['PAPER_DISTINCT_Q'] -eq '2396') ('distinct question ids in frames=' + $m['PAPER_DISTINCT_Q'])
    Check 'db_every_question_in_paper' ([string]$m['Q_NOT_IN_PAPER'] -eq '0') ('questions missing from paper frames=' + $m['Q_NOT_IN_PAPER'])
    Check 'db_every_question_once_in_paper' ([string]$m['Q_NOT_ONCE_IN_PAPER'] -eq '0') ('question ids not appearing exactly once=' + $m['Q_NOT_ONCE_IN_PAPER'])
    Check 'db_paper_question_count_matches_frame' ([string]$m['BAD_PAPER_COUNTS'] -eq '0') ('papers with frame/question_count mismatch=' + $m['BAD_PAPER_COUNTS'])
    Check 'db_runtime_tables_empty' ([string]$m['RUNTIME_ROWS'] -eq '0,0,0,0,0,0,0,0') ('answer/message/task/log/token rows=' + $m['RUNTIME_ROWS'])
    $paperType1 = [string]$m['PAPER_TYPE1']
    Check 'db_paper_type1_count' ($paperType1 -eq '121') ('paper_type=1 active papers=' + $paperType1)

    # -----------------------------------------------------------------------
    # 4. Login API smoke (seed RSA-encrypted DB password vs jar private key)
    # -----------------------------------------------------------------------
    Write-Log '[smoke] Login API smoke...'
    $loginUrl = 'http://127.0.0.1:' + $actualWebPort + '/api/user/login'
    $adminCookies = New-Object System.Net.CookieContainer
    $adminBody = (@{ userName = $adminUser; password = $adminPass; remember = $false } | ConvertTo-Json -Compress)
    $adminLogin = Invoke-JsonPost -Url $loginUrl -Body $adminBody -Cookies $adminCookies
    $adminCode = -1
    $adminRespUser = ''
    $adminMsg = ''
    if ($adminLogin.Body) {
        try {
            $j = $adminLogin.Body | ConvertFrom-Json
            $adminCode = [int]$j.code
            $adminMsg = [string]$j.message
            if ($j.response) { $adminRespUser = [string]$j.response.userName }
        } catch {}
    }
    Check 'login_admin_http_200' ($adminLogin.Status -eq 200) ('POST /api/user/login (admin) -> HTTP ' + $adminLogin.Status)
    Check 'login_admin_code1_user' ($adminCode -eq 1 -and $adminRespUser -ieq $adminUser) ('code=' + $adminCode + ' response.userName=' + $adminRespUser + ' message=' + $adminMsg)
    $adminCur = Invoke-JsonPost -Url ('http://127.0.0.1:' + $actualWebPort + '/api/admin/user/current') -Body '{}' -Cookies $adminCookies
    $adminCurCode = -1
    $adminCurUser = ''
    if ($adminCur.Body) { try { $j = $adminCur.Body | ConvertFrom-Json; $adminCurCode = [int]$j.code; if ($j.response) { $adminCurUser = [string]$j.response.userName } } catch {} }
    Check 'login_admin_session_current' ($adminCur.Status -eq 200 -and $adminCurCode -eq 1 -and $adminCurUser -ieq $adminUser) ('/api/admin/user/current HTTP ' + $adminCur.Status + ' code=' + $adminCurCode + ' userName=' + $adminCurUser)

    $studentCookies = New-Object System.Net.CookieContainer
    $studentBody = (@{ userName = $studentUser; password = $studentPass; remember = $false } | ConvertTo-Json -Compress)
    $studentLogin = Invoke-JsonPost -Url $loginUrl -Body $studentBody -Cookies $studentCookies
    $studentCode = -1
    $studentRespUser = ''
    $studentMsg = ''
    if ($studentLogin.Body) {
        try {
            $j = $studentLogin.Body | ConvertFrom-Json
            $studentCode = [int]$j.code
            $studentMsg = [string]$j.message
            if ($j.response) { $studentRespUser = [string]$j.response.userName }
        } catch {}
    }
    Check 'login_student_http_200' ($studentLogin.Status -eq 200) ('POST /api/user/login (student) -> HTTP ' + $studentLogin.Status)
    Check 'login_student_code1_user' ($studentCode -eq 1 -and $studentRespUser -ieq $studentUser) ('code=' + $studentCode + ' response.userName=' + $studentRespUser + ' message=' + $studentMsg)
    $studentCur = Invoke-JsonPost -Url ('http://127.0.0.1:' + $actualWebPort + '/api/student/user/current') -Body '{}' -Cookies $studentCookies
    $studentCurCode = -1
    $studentCurUser = ''
    if ($studentCur.Body) { try { $j = $studentCur.Body | ConvertFrom-Json; $studentCurCode = [int]$j.code; if ($j.response) { $studentCurUser = [string]$j.response.userName } } catch {} }
    Check 'login_student_session_current' ($studentCur.Status -eq 200 -and $studentCurCode -eq 1 -and $studentCurUser -ieq $studentUser) ('/api/student/user/current HTTP ' + $studentCur.Status + ' code=' + $studentCurCode + ' userName=' + $studentCurUser)
    $paperBody = (@{ pageIndex = 1; pageSize = 10; paperType = 1; levelId = 12 } | ConvertTo-Json -Compress)
    $paperList = Invoke-JsonPost -Url ('http://127.0.0.1:' + $actualWebPort + '/api/student/exam/paper/pageList') -Body $paperBody -Cookies $studentCookies
    $plCode = -1; $plTotal = -1; $plSize = -1
    if ($paperList.Body) {
        try {
            $j = $paperList.Body | ConvertFrom-Json
            $plCode = [int]$j.code
            if ($j.response) {
                if ($null -ne $j.response.total) { $plTotal = [int]$j.response.total }
                if ($null -ne $j.response.list) { $plSize = @($j.response.list).Count }
            }
        } catch {}
    }
    Check 'student_paper_list_visible' ($paperList.Status -eq 200 -and $plCode -eq 1 -and $plTotal -eq 121 -and $plSize -gt 0) ('POST /api/student/exam/paper/pageList HTTP ' + $paperList.Status + ' code=' + $plCode + ' total=' + $plTotal + ' listSize=' + $plSize)
    # Confirm login wrote event logs (proves DB write path works), and question count unchanged
    $postLogin = Invoke-Sql -Sql "SELECT 'TOTAL_Q', COUNT(*) FROM t_question; SELECT 'EVENT_ROWS', COUNT(*) FROM t_user_event_log;" -Tag 'postlogin' -PkgRoot $pkgRoot -IniPath $iniPath -MysqlPort $actualMysqlPort
    Check 'login_event_log_written' ([string]$postLogin.Map['EVENT_ROWS'] -ne '' -and [int]$postLogin.Map['EVENT_ROWS'] -ge 2) ('t_user_event_log rows=' + $postLogin.Map['EVENT_ROWS'])

    # -----------------------------------------------------------------------
    # 5. Idempotent re-start while running
    # -----------------------------------------------------------------------
    Write-Log '[smoke] Idempotent re-start...'
    $propsHash1 = Get-Sha256 $propsPath
    $iniHash1 = Get-Sha256 $iniPath
    $propsMtime1 = (Get-Item -LiteralPath $propsPath).LastWriteTimeUtc
    $iniMtime1 = (Get-Item -LiteralPath $iniPath).LastWriteTimeUtc
    $start2 = Invoke-Start 'idempotent'
    $secondStartOutput = $start2.Out
    Check 'idempotent_start_exit0' ($start2.ExitCode -eq 0) ('exit=' + $start2.ExitCode)
    $propsHash2 = Get-Sha256 $propsPath
    $iniHash2 = Get-Sha256 $iniPath
    $propsMtime2 = (Get-Item -LiteralPath $propsPath).LastWriteTimeUtc
    $iniMtime2 = (Get-Item -LiteralPath $iniPath).LastWriteTimeUtc
    Check 'idempotent_config_unchanged' ($propsHash1 -eq $propsHash2 -and $iniHash1 -eq $iniHash2) ('props sha same=' + ($propsHash1 -eq $propsHash2) + ', ini sha same=' + ($iniHash1 -eq $iniHash2))
    Check 'idempotent_config_mtime_unchanged' ($propsMtime1 -eq $propsMtime2 -and $iniMtime1 -eq $iniMtime2) ('props mtime same=' + ($propsMtime1 -eq $propsMtime2) + ', ini mtime same=' + ($iniMtime1 -eq $iniMtime2))
    $reported = ($start2.Out -match '已在运行') -or ($start2.Out -match '无需重复启动') -or ($start2.Out -match 'already running')
    Check 'idempotent_start_message' $reported 'output indicates MySQL/Web already running (no re-init)'
    $mysqlL2 = @(Get-Listeners $actualMysqlPort)
    $webL2 = @(Get-Listeners $actualWebPort)
    $mysqlPid2 = 0; $webPid2 = 0
    if ($mysqlL2.Count -gt 0) { $mysqlPid2 = [int]$mysqlL2[0].OwningProcess }
    if ($webL2.Count -gt 0) { $webPid2 = [int]$webL2[0].OwningProcess }
    Check 'idempotent_same_processes' ($mysqlPid2 -eq $mysqlPid -and $webPid2 -eq $webPid) ('mysql pid ' + $mysqlPid + '->' + $mysqlPid2 + ', web pid ' + $webPid + '->' + $webPid2)
    Check 'idempotent_no_reimport' (-not ($start2.Out -match '题库数据导入完成') -and -not ($start2.Out -match 'mysql-import')) 'second start did not import SQL again'

    # -----------------------------------------------------------------------
    # 6. Backup
    # -----------------------------------------------------------------------
    Write-Log '[smoke] Backup test...'
    $backupDir = Join-Path $WorkRoot 'backups-test'
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
    $backup = Invoke-Backup -BackupDir $backupDir
    Check 'backup_exit0' ($backup.ExitCode -eq 0) ('Backup-Xzs.ps1 exit=' + $backup.ExitCode)
    $backupFiles = @(Get-ChildItem -LiteralPath $backupDir -Filter 'home-quiz-backup-*.sql' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
    Check 'backup_file_created' ($backupFiles.Count -ge 1) ('backup files=' + $backupFiles.Count)
    if ($backupFiles.Count -ge 1) {
        $bf = $backupFiles[0]
        $dumpCheck = Test-SqlDumpFile $bf.FullName
        Check 'backup_sql_valid' ($bf.Length -gt 0 -and $dumpCheck.HasCreate -and $dumpCheck.HasInsert -and $dumpCheck.HasUse) ('file=' + $bf.Name + ' bytes=' + $bf.Length + ' CREATE_TABLE=' + $dumpCheck.HasCreate + ' INSERT_INTO=' + $dumpCheck.HasInsert + ' USE_xzs=' + $dumpCheck.HasUse)
        $script:reportExtra.Add('- Backup file: `' + $bf.Name + '` (' + $bf.Length + ' bytes)') | Out-Null
    } else {
        Check 'backup_sql_valid' $false 'no backup file produced'
    }

    # -----------------------------------------------------------------------
    # 7. Stop
    # -----------------------------------------------------------------------
    Write-Log '[smoke] Stop test...'
    $stop1 = Invoke-Stop 'first'
    Check 'stop_exit0' ($stop1.ExitCode -eq 0) ('Stop-Xzs.ps1 exit=' + $stop1.ExitCode)
    $mysqlClosed = Wait-PortClosed $actualMysqlPort 20
    $webClosed = Wait-PortClosed $actualWebPort 20
    Check 'stop_ports_released' ($mysqlClosed -and $webClosed) ('mysql ' + $actualMysqlPort + ' closed=' + $mysqlClosed + ', web ' + $actualWebPort + ' closed=' + $webClosed)
    Start-Sleep -Milliseconds 800
    $left = @(Get-PackageProcesses $pkgRoot)
    Check 'stop_no_package_processes' ($left.Count -eq 0) ('remaining packaged java/mysqld processes=' + $left.Count)

    # -----------------------------------------------------------------------
    # 8. Restart after stop (data persists)
    # -----------------------------------------------------------------------
    Write-Log '[smoke] Restart after stop...'
    $start3 = Invoke-Start 'restart'
    Check 'restart_exit0' ($start3.ExitCode -eq 0) ('exit=' + $start3.ExitCode)
    if (-not $script:lastCheckOk) {
        $tail = ($start3.Out + "`n" + $start3.Err)
        if ($tail.Length -gt 1000) { $tail = $tail.Substring($tail.Length - 1000) }
        $script:reportExtra.Add('Restart output tail:') | Out-Null
        $script:reportExtra.Add('```') | Out-Null
        $script:reportExtra.Add($tail) | Out-Null
        $script:reportExtra.Add('```') | Out-Null
        throw 'Restart after stop failed.'
    }
    Check 'restart_no_reimport' (-not ($start3.Out -match '题库数据导入完成')) 'restart output has no SQL import line'
    $propsHash3 = Get-Sha256 $propsPath
    $iniHash3 = Get-Sha256 $iniPath
    $propsMtime3 = (Get-Item -LiteralPath $propsPath).LastWriteTimeUtc
    Check 'restart_config_not_rewritten' ($propsHash3 -eq $propsHash1 -and $iniHash3 -eq $iniHash1 -and $propsMtime3 -eq $propsMtime1) ('props sha same=' + ($propsHash3 -eq $propsHash1) + ', ini sha same=' + ($iniHash3 -eq $iniHash1) + ', props mtime same=' + ($propsMtime3 -eq $propsMtime1))
    $mysqlL3 = @(Get-Listeners $actualMysqlPort)
    $webL3 = @(Get-Listeners $actualWebPort)
    Check 'restart_ports_listening' ($mysqlL3.Count -ge 1 -and $webL3.Count -ge 1) ('mysql listeners=' + $mysqlL3.Count + ', web listeners=' + $webL3.Count)
    $r = Get-HttpStatus ('http://127.0.0.1:' + $actualWebPort + '/student/index.html')
    Check 'restart_http_200' ($r.Status -eq 200) ('GET /student/index.html -> HTTP ' + $r.Status)
    $persist = Invoke-Sql -Sql "SELECT 'TOTAL_Q', COUNT(*) FROM t_question; SELECT 'USERS', COUNT(*) FROM t_user; SELECT 'EVENT_ROWS', COUNT(*) FROM t_user_event_log;" -Tag 'afterrestart' -PkgRoot $pkgRoot -IniPath $iniPath -MysqlPort $actualMysqlPort
    Check 'restart_data_persisted' ([string]$persist.Map['TOTAL_Q'] -eq '2396' -and [string]$persist.Map['USERS'] -eq '2' -and [int]$persist.Map['EVENT_ROWS'] -ge 2) ('after restart TOTAL_Q=' + $persist.Map['TOTAL_Q'] + ' USERS=' + $persist.Map['USERS'] + ' EVENT_ROWS=' + $persist.Map['EVENT_ROWS'])

    # -----------------------------------------------------------------------
    # 9. Final stop
    # -----------------------------------------------------------------------
    Write-Log '[smoke] Final stop...'
    $stop2 = Invoke-Stop 'final'
    Check 'final_stop_exit0' ($stop2.ExitCode -eq 0) ('Stop-Xzs.ps1 exit=' + $stop2.ExitCode)
    $mysqlClosed2 = Wait-PortClosed $actualMysqlPort 20
    $webClosed2 = Wait-PortClosed $actualWebPort 20
    Check 'final_stop_ports_released' ($mysqlClosed2 -and $webClosed2) ('mysql closed=' + $mysqlClosed2 + ', web closed=' + $webClosed2)
    Start-Sleep -Milliseconds 800
    $left2 = @(Get-PackageProcesses $pkgRoot)
    Check 'final_stop_no_package_processes' ($left2.Count -eq 0) ('remaining packaged java/mysqld processes=' + $left2.Count)
    $stop3 = Invoke-Stop 'idempotent-when-stopped'
    Check 'stop_when_already_stopped_exit0' ($stop3.ExitCode -eq 0) ('second Stop-Xzs.ps1 (already stopped) exit=' + $stop3.ExitCode)

    $script:reportExtra.Insert(0, '- Package: ' + $sourceInfo)
    $script:reportExtra.Insert(1, '- Ports: web=' + $actualWebPort + ', mysql=' + $actualMysqlPort + ' (master 3308/8000 untouched)')
    $script:reportExtra.Insert(2, '- Launcher scripts run via Windows PowerShell 5.1 (powershell.exe) with child PATH restricted to C:\Windows\System32; packaged JRE/MySQL only')
}
catch {
    $exitCode = 1
    $msg = $_.Exception.Message
    Check 'fatal_error' $false $msg
    Write-Log ('[smoke] FATAL: ' + $msg)
}
finally {
    # Stop anything this test may have left running, only inside our package root / ports.
    try {
        if ($script:pkgRoot -and (Test-Path -LiteralPath (Join-Path $script:pkgRoot 'xzs-local\Stop-Xzs.ps1') -PathType Leaf)) {
            $stopPs1 = Join-Path $script:pkgRoot 'xzs-local\Stop-Xzs.ps1'
            $argLine = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $stopPs1 + '"'
            $p = Start-Process -FilePath $script:psExePath -ArgumentList $argLine -WorkingDirectory $script:pkgRoot -WindowStyle Hidden -PassThru
            $null = $p.Handle
            if (-not $p.WaitForExit(45000)) { try { Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue } catch {} }
            Start-Sleep -Milliseconds 500
        }
    } catch {}
    try { if ($script:pkgRoot) { Stop-PackageFallback $script:pkgRoot } } catch {}
    try { if ($script:pkgRoot) { Start-Sleep -Milliseconds 800; Stop-PackageFallback $script:pkgRoot } } catch {}
    try {
        if ($workRootCreated -and -not $KeepWork) {
            if (Test-Path -LiteralPath $WorkRoot) {
                Remove-Item -LiteralPath $WorkRoot -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    } catch {}
}

if ($exitCode -eq 0 -and $script:failCount -gt 0) { $exitCode = 1 }

# ---------------------------------------------------------------------------
# Write report (always, pass or fail)
# ---------------------------------------------------------------------------
try {
    $reportDir = Split-Path -Parent $ReportPath
    if ($reportDir -and -not (Test-Path -LiteralPath $reportDir -PathType Container)) { New-Item -ItemType Directory -Path $reportDir -Force | Out-Null }
    $resultText = 'FAIL'
    if ($exitCode -eq 0 -and $script:failCount -eq 0) { $resultText = 'PASS' }
    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('# home-quiz v1.0.1 smoke test report') | Out-Null
    $lines.Add('') | Out-Null
    $lines.Add('- Result: **' + $resultText + '** (' + $script:passCount + ' passed, ' + $script:failCount + ' failed, ' + $script:results.Count + ' total checks)') | Out-Null
    $lines.Add('- Executed: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')) | Out-Null
    $lines.Add('- Host: ' + [Environment]::OSVersion.VersionString + '; shell=Windows PowerShell ' + $PSVersionTable.PSVersion.ToString()) | Out-Null
    $lines.Add('- ZipPath input: `' + $ZipPath + '`') | Out-Null
    $lines.Add('- PackageDir input: `' + $PackageDir + '`') | Out-Null
    foreach ($extra in $script:reportExtra) { $lines.Add($extra) | Out-Null }
    $lines.Add('- Temp work dir: `' + $WorkRoot + '` (cleaned after run=' + (-not $KeepWork) + ', -KeepWork=' + [bool]$KeepWork + ')') | Out-Null
    $lines.Add('- Extract method: ' + $(if ($ZipPath) { if ($UseExpandArchive) { 'Expand-Archive' } else { 'System.IO.Compression.ZipFile.ExtractToDirectory' } } else { 'Copy-Item -PackageDir' })) | Out-Null
    $lines.Add('- Credentials: loaded from `' + $CredentialsPath + '` (plaintext passwords intentionally not printed)') | Out-Null
    $lines.Add('') | Out-Null
    $lines.Add('## Assertions') | Out-Null
    $lines.Add('') | Out-Null
    $lines.Add('| # | Result | Check | Detail |') | Out-Null
    $lines.Add('|---:|---|---|---|') | Out-Null
    $i = 0
    foreach ($r in $script:results) {
        $i++
        $d = ([string]$r.Detail) -replace '\|', '\|' -replace "`r", ' ' -replace "`n", ' '
        $lines.Add('| ' + $i + ' | ' + $r.Result + ' | ' + $r.Name + ' | ' + $d + ' |') | Out-Null
    }
    $lines.Add('') | Out-Null
    $lines.Add('## Notes') | Out-Null
    $lines.Add('') | Out-Null
    $lines.Add('- Master runtime (main worktree xzs-local/mysql-data, its config files) and ports 3308/8000 were never used or modified.') | Out-Null
    $lines.Add('- Firewall/UAC path was intentionally skipped via `-SkipFirewall`; real firewall rule creation and Public->Private profile switch remain manual acceptance items.') | Out-Null
    $lines.Add('- v1.0.1 coverage: PE import tables of the 4 MySQL binaries parsed, app-local VC++ runtime DLLs from bundled JRE verified (presence + SHA256 match), `--version` of all 4 MySQL binaries run with child PATH=C:\Windows\System32 only, packaged Start/Stop/Backup scripts also run with child PATH=C:\Windows\System32 only, firewall-before-Web ordering and loopback-only port probing statically asserted, all packaged .ps1 parsed under Windows PowerShell 5.1.') | Out-Null
    $lines.Add('- Real Pad/browser UI interaction and real mouse double-click are manual acceptance items; this script validates HTTP/API/SQL end-to-end.') | Out-Null
    $lines.Add('') | Out-Null
    [IO.File]::WriteAllText($ReportPath, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    Write-Log ('[smoke] Report: ' + $ReportPath)
} catch {
    Write-Log ('[smoke] Failed to write report: ' + $_.Exception.Message)
}

Write-Log ('[smoke] RESULT: passed=' + $script:passCount + ' failed=' + $script:failCount + ' exit=' + $exitCode)
exit $exitCode
