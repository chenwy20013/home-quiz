# qingjuan v1.0.3 end-to-end smoke test (Windows PowerShell 5.1 compatible)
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

function Get-FunctionTextFromScript([string]$Path, [string]$FunctionName) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) { return '' }
    foreach ($fn in $ast.FindAll({ param($node) $node -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
        if ($fn.Name -eq $FunctionName) { return $fn.Extent.Text }
    }
    return ''
}

function Test-AddJreBinCallPresent([string]$Text) {
    if ([string]::IsNullOrEmpty($Text)) { return $false }
    if (-not [regex]::IsMatch($Text, '(?m)^[ \t]*function[ \t]+Add-JreBinToPath\b')) { return $false }
    if (-not [regex]::IsMatch($Text, '(?m)^[ \t]*Add-JreBinToPath[ \t]*(?:#.*)?\r?$')) { return $false }
    return $true
}

function Get-Ps1ContractIssues([string]$Path) {
    $issues = @()
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return @('missing') }
    $b = [IO.File]::ReadAllBytes($Path)
    if ($b.Length -lt 3 -or $b[0] -ne 0xEF -or $b[1] -ne 0xBB -or $b[2] -ne 0xBF) { $issues += 'missing UTF-8 BOM' }
    $bareLf = 0
    for ($i = 0; $i -lt $b.Length; $i++) {
        if ($b[$i] -eq 10 -and ($i -eq 0 -or $b[$i - 1] -ne 13)) { $bareLf++ }
    }
    if ($bareLf -gt 0) { $issues += ('bare LF=' + $bareLf) }
    $tokens = $null
    $parseErrors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors -and $parseErrors.Count -gt 0) { $issues += ('parse errors=' + $parseErrors.Count) }
    return $issues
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
    $argsPart = '-NoOpenBrowser -NoPause -SkipFirewall -LoopbackOnly -MysqlStartPort ' + $MySqlPort + ' -WebStartPort ' + $WebPort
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
    if (-not $WorkRoot) { $WorkRoot = 'C:\Users\Public\qingjuan-smoke' }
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
            $psArchiveManifest = Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Archive\Microsoft.PowerShell.Archive.psd1'
            if (Test-Path -LiteralPath $psArchiveManifest -PathType Leaf) {
                Import-Module -Name $psArchiveManifest -Force -ErrorAction Stop
            }
            Expand-Archive -LiteralPath $ZipPath -DestinationPath $extractDir -Force
        } else {
            [System.IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $extractDir)
        }
        $candidates = @($extractDir) + @(Get-ChildItem -LiteralPath $extractDir -Directory | ForEach-Object { $_.FullName })
        $found = $null
        foreach ($c in $candidates) {
            if (Test-Path -LiteralPath (Join-Path $c '启动青卷.cmd') -PathType Leaf) { $found = $c; break }
        }
        if (-not $found) { throw 'Extracted package root not found (missing 启动青卷.cmd).' }
        $script:pkgRoot = [IO.Path]::GetFullPath($found)
    } else {
        $PackageDir = [IO.Path]::GetFullPath($PackageDir)
        if (-not (Test-Path -LiteralPath $PackageDir -PathType Container)) { throw ('Missing PackageDir: ' + $PackageDir) }
        $sourceInfo = 'PackageDir=' + $PackageDir
        $copyDest = Join-Path $WorkRoot 'qingjuan-package'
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
    $layoutItems = @('启动青卷.cmd', '停止青卷.cmd', '备份数据.cmd', 'Start-Local.cmd', 'Stop-All.cmd', '使用说明.txt', '初始账号密码.txt', 'VERSION', 'CHECKSUMS.sha256',
        'xzs-local\Start-Xzs.ps1', 'xzs-local\Start-Xzs.cmd', 'xzs-local\Stop-Xzs.ps1', 'xzs-local\Backup-Xzs.ps1', 'xzs-local\Ensure-Network.ps1',
        'xzs-local\jre\bin\java.exe', 'xzs-local\mysql-8.4.13-winx64\bin\mysqld.exe',
        'xzs-mysql\docker\release\xzs-3.9.0.jar', 'seed\xzs-seed.sql', 'licenses\xzs-AGPLv3.txt', 'licenses\xzs-SOURCE-OFFER.txt', 'licenses\xzs-3.9.0-qingjuan-v1.0.3.patch')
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
    # 1b. v1.0.2 clean-Windows runtime DLL, firewall ordering and encoding checks
    # -----------------------------------------------------------------------
    Write-Log '[smoke] v1.0.2 runtime DLL and firewall fix checks...'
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
    $loopbackParamOk = $startScriptText.Contains('[switch]$LoopbackOnly')
    $loopbackArgOk = $startScriptText.Contains('--server.address=127.0.0.1')
    $loopbackCallCount = ([regex]::Matches($startScriptText, 'Start-WebProcess -Settings \$settings -Java \$java -LoopbackOnly:\$LoopbackOnly')).Count
    Check 'start_script_loopback_only_option' ($loopbackParamOk -and $loopbackArgOk -and $loopbackCallCount -eq 2) ('param=' + $loopbackParamOk + ', addressArg127=' + $loopbackArgOk + ', callSites=' + $loopbackCallCount)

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

    # F1 baseline regression guards kept in v1.0.2: cold-start timeout and first-init failure cleanup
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
        if (-not ((Test-AddJreBinCallPresent $t) -and $t.Contains('function Add-JreBinToPath') -and $t.Contains('$env:PATH = $normalized'))) { $pathPrependOk = $false }
    }
    Check 'launcher_scripts_prepend_jre_bin_to_path' $pathPrependOk 'Start-Xzs.ps1, Stop-Xzs.ps1, Backup-Xzs.ps1 define and actually call Add-JreBinToPath (dedupe + prefix)'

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

    $pkgPs1Issues = @()
    foreach ($pf in $ps1Files) {
        $iss = @(Get-Ps1ContractIssues $pf.FullName)
        if ($iss.Count -gt 0) { $pkgPs1Issues += ($pf.Name + ':' + ($iss -join ',')) }
    }
    Check 'package_ps1_bom_crlf_ps51_contract' ($ps1Files.Count -ge 4 -and $pkgPs1Issues.Count -eq 0) ('files=' + $ps1Files.Count + ', issues=' + $pkgPs1Issues.Count + $(if ($pkgPs1Issues.Count -gt 0) { ' -> ' + ($pkgPs1Issues -join '; ') } else { '' }))

    $repoPs1Rel = @('xzs-local\Start-Xzs.ps1', 'xzs-local\Stop-Xzs.ps1', 'xzs-local\Ensure-Network.ps1', 'tools\build-release.ps1', 'tools\smoke-test.ps1', 'tools\build-xzs.ps1')
    $repoPs1Issues = @()
    foreach ($rp in $repoPs1Rel) {
        $iss = @(Get-Ps1ContractIssues (Join-Path $repo $rp))
        if ($iss.Count -gt 0) { $repoPs1Issues += ($rp + ':' + ($iss -join ',')) }
    }
    Check 'repo_modified_ps1_bom_crlf_ps51_contract' ($repoPs1Issues.Count -eq 0) ('files=' + $repoPs1Rel.Count + ', issues=' + $repoPs1Issues.Count + $(if ($repoPs1Issues.Count -gt 0) { ' -> ' + ($repoPs1Issues -join '; ') } else { '' }))

    $pkgCmdFiles = @(Get-ChildItem -LiteralPath $pkgRoot -Recurse -Filter '*.cmd' -File -ErrorAction SilentlyContinue)
    $pkgCmdIssues = @()
    foreach ($cf in $pkgCmdFiles) {
        $cb = [IO.File]::ReadAllBytes($cf.FullName)
        $nonAscii = 0
        for ($ci = 0; $ci -lt $cb.Length; $ci++) { if ($cb[$ci] -gt 127) { $nonAscii++ } }
        $hasCmdBom = ($cb.Length -ge 3 -and $cb[0] -eq 0xEF -and $cb[1] -eq 0xBB -and $cb[2] -eq 0xBF)
        if ($nonAscii -gt 0 -or $hasCmdBom) { $pkgCmdIssues += ($cf.Name + ':nonAscii=' + $nonAscii + ',bom=' + $hasCmdBom) }
    }
    Check 'package_cmd_ascii_no_bom' ($pkgCmdFiles.Count -ge 5 -and $pkgCmdIssues.Count -eq 0) ('files=' + $pkgCmdFiles.Count + ', issues=' + $pkgCmdIssues.Count + $(if ($pkgCmdIssues.Count -gt 0) { ' -> ' + ($pkgCmdIssues -join '; ') } else { '' }))

    $pkgVersionText = ([IO.File]::ReadAllText((Join-Path $pkgRoot 'VERSION'), [Text.Encoding]::UTF8)).Trim()
    $pkgUsageText = [IO.File]::ReadAllText((Join-Path $pkgRoot '使用说明.txt'), [Text.Encoding]::UTF8)
    $pkgOfferText = [IO.File]::ReadAllText((Join-Path $pkgRoot 'licenses\xzs-SOURCE-OFFER.txt'), [Text.Encoding]::UTF8)
    $legacyFamilyWord = '家庭' + '刷题'
    $legacyFamilySystem = $legacyFamilyWord + '系统'
    $legacyQingjuanBrand = '青卷答题系统'
    $legacyProductToken = 'home-' + 'quiz'
    $usageClean = (-not $pkgUsageText.Contains($legacyProductToken)) -and (-not $pkgUsageText.Contains($legacyFamilyWord))
    $offerClean = (-not $pkgOfferText.Contains($legacyProductToken)) -and (-not $pkgOfferText.Contains($legacyFamilyWord))
    $docsV103Ok = ($pkgVersionText -eq 'qingjuan 1.0.3') -and $pkgUsageText.Contains('青卷') -and $pkgUsageText.Contains('qingjuan v1.0.3') -and $pkgUsageText.Contains('qingjuan-1.0.3-win-x64.zip') -and $pkgUsageText.Contains('D:\qingjuan-1.0.3') -and $pkgUsageText.Contains('启动青卷.cmd') -and $usageClean -and (-not $pkgUsageText.Contains('qingjuan v1.0.2')) -and $pkgOfferText.Contains('qingjuan 1.0.3') -and $pkgOfferText.Contains('qingjuan-1.0.3-win-x64.zip') -and $pkgOfferText.Contains('17 个 Microsoft VC++/UCRT 运行库 DLL') -and $pkgOfferText.Contains('mysql-8.4.13-winx64') -and $pkgOfferText.Contains('jre\bin') -and $pkgOfferText.Contains('*.pdb') -and $pkgOfferText.Contains('MySQL 主程序未修改') -and $pkgOfferText.Contains('xzs-3.9.0-qingjuan-v1.0.3.patch') -and $pkgOfferText.Contains('build-xzs.ps1') -and $pkgOfferText.Contains('二开') -and $offerClean
    Check 'package_docs_version_and_dll_disclosure_103' $docsV103Ok ('VERSION=' + $pkgVersionText + ', usageV103=' + $pkgUsageText.Contains('qingjuan v1.0.3') + ', usageClean=' + $usageClean + ', offerV103=' + $pkgOfferText.Contains('qingjuan 1.0.3') + ', offerClean=' + $offerClean + ', offerDllDisclosure=' + $pkgOfferText.Contains('17 个 Microsoft VC++/UCRT 运行库 DLL') + ', offerPatch=' + $pkgOfferText.Contains('xzs-3.9.0-qingjuan-v1.0.3.patch'))

    $riskDocsOk = $pkgUsageText.Contains('弱口令') -and $pkgUsageText.Contains('强密码') -and $pkgUsageText.Contains('Start-Tunnel.cmd') -and $pkgUsageText.Contains('公网隧道') -and $pkgUsageText.Contains('管理端') -and $pkgUsageText.Contains('清晰度')
    Check 'package_docs_risk_disclosure_103' $riskDocsOk ('usageHasWeakPassword=' + $pkgUsageText.Contains('弱口令') + ', usageHasTunnelRisk=' + $pkgUsageText.Contains('公网隧道') + ', usageHasImageLimit=' + $pkgUsageText.Contains('清晰度'))

    $patchFile = Join-Path $pkgRoot 'licenses\xzs-3.9.0-qingjuan-v1.0.3.patch'
    $patchText = ''
    if (Test-Path -LiteralPath $patchFile -PathType Leaf) { $patchText = [IO.File]::ReadAllText($patchFile, [Text.Encoding]::UTF8) }
    $patchOk = ($patchText.Length -gt 5000) -and $patchText.Contains('studentExamPaperToVM') -and $patchText.Contains('updateScoreById') -and ($patchText.Contains('ExamPaperAnswerController.java')) -and ($patchText.Contains('xzs-student'))
    Check 'package_source_patch_present' $patchOk ('bytes=' + $patchText.Length + ', hasHideAnswers=' + $patchText.Contains('studentExamPaperToVM') + ', hasSingleRowUpdate=' + $patchText.Contains('updateScoreById') + ', hasVueChanges=' + $patchText.Contains('xzs-student'))

    $jarPath = Join-Path $pkgRoot 'xzs-mysql\docker\release\xzs-3.9.0.jar'
    $jarStaticOk = $false
    $jarStaticDetail = ''
    $studentLegacyHits = -1
    $adminLegacyHits = -1
    $studentBaiduHits = -1
    $adminBaiduHits = -1
    $studentStaticFiles = 0
    $adminStaticFiles = 0
    $jarZip = $null
    try {
        Add-Type -AssemblyName System.IO.Compression
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $jarZip = [System.IO.Compression.ZipFile]::OpenRead($jarPath)
        $entryNames = @{}
        foreach ($e in $jarZip.Entries) { $entryNames[$e.FullName] = $e }
        $studentIndex = $entryNames['BOOT-INF/classes/static/student/index.html']
        $adminIndex = $entryNames['BOOT-INF/classes/static/admin/index.html']
        $studentHtml = ''
        $adminHtml = ''
        if ($studentIndex) {
            $sr = New-Object System.IO.StreamReader($studentIndex.Open(), [Text.Encoding]::UTF8)
            try { $studentHtml = $sr.ReadToEnd() } finally { $sr.Close() }
        }
        if ($adminIndex) {
            $sr = New-Object System.IO.StreamReader($adminIndex.Open(), [Text.Encoding]::UTF8)
            try { $adminHtml = $sr.ReadToEnd() } finally { $sr.Close() }
        }
        $baiduHits = 0
        $legacyBrandHits = 0
        $brandQingjuanHits = 0
        $legacyFamilyWordText = '家庭' + '刷题'
        $legacyFamilySystemText = '家庭' + '刷题系统'
        $legacyQingjuanBrandText = '青卷答题系统'
        $studentLegacyHits = 0
        $adminLegacyHits = 0
        $studentBaiduHits = 0
        $adminBaiduHits = 0
        $studentStaticFiles = 0
        $adminStaticFiles = 0
        foreach ($e in $jarZip.Entries) {
            if ($e.FullName -notlike 'BOOT-INF/classes/static/*') { continue }
            if ($e.FullName -notmatch '\.(html|js)$') { continue }
            $sr = New-Object System.IO.StreamReader($e.Open(), [Text.Encoding]::UTF8)
            try { $t = $sr.ReadToEnd() } finally { $sr.Close() }
            $isStudentStatic = ($e.FullName -like 'BOOT-INF/classes/static/student/*')
            $isAdminStatic = ($e.FullName -like 'BOOT-INF/classes/static/admin/*')
            if ($isStudentStatic) { $studentStaticFiles++ }
            if ($isAdminStatic) { $adminStaticFiles++ }
            $hasBaidu = ($t.Contains('hm.baidu.com') -or $t.Contains('_hmt.push'))
            if ($hasBaidu) {
                $baiduHits++
                if ($isStudentStatic) { $studentBaiduHits++ }
                if ($isAdminStatic) { $adminBaiduHits++ }
            }
            $hasLegacy = ($t.Contains($legacyFamilyWordText) -or $t.Contains($legacyFamilySystemText) -or $t.Contains($legacyQingjuanBrandText))
            if ($hasLegacy) {
                $legacyBrandHits++
                if ($isStudentStatic) { $studentLegacyHits++ }
                if ($isAdminStatic) { $adminLegacyHits++ }
            }
            if ($t.Contains('青卷')) { $brandQingjuanHits++ }
        }
        $studentTitleOk = $studentHtml.Contains('<title>青卷</title>')
        $adminTitleOk = $adminHtml.Contains('<title>青卷 · 管理端</title>')
        $studentNoLegacy = (-not $studentHtml.Contains($legacyFamilySystemText)) -and (-not $studentHtml.Contains($legacyQingjuanBrandText))
        $adminNoLegacy = (-not $adminHtml.Contains($legacyFamilySystemText)) -and (-not $adminHtml.Contains($legacyQingjuanBrandText))
        $jarStaticOk = ($studentIndex -ne $null -and $adminIndex -ne $null -and $studentTitleOk -and $adminTitleOk -and $baiduHits -eq 0)
        $jarStaticDetail = 'studentIndex=' + ($studentIndex -ne $null) + ', adminIndex=' + ($adminIndex -ne $null) + ', studentTitle=' + $studentTitleOk + ', adminTitle=' + $adminTitleOk + ', baiduHits=' + $baiduHits
    } catch {
        $jarStaticOk = $false
        $jarStaticDetail = 'error=' + $_.Exception.Message
    } finally {
        if ($jarZip) { $jarZip.Dispose() }
    }
    Check 'package_jar_static_no_baidu' $jarStaticOk $jarStaticDetail
    Check 'package_jar_static_qingjuan_student_title' ($studentTitleOk -and $studentNoLegacy) ('title=青卷, noLegacy=' + ($studentNoLegacy -eq $true) + ', htmlContainsTitle=' + ($studentHtml -ne $null))
    Check 'package_jar_static_qingjuan_admin_title' ($adminTitleOk -and $adminNoLegacy) ('title=青卷 · 管理端, noLegacy=' + ($adminNoLegacy -eq $true) + ', htmlContainsTitle=' + ($adminHtml -ne $null))
    Check 'package_jar_static_brand_no_baidu_or_legacy' ($legacyBrandHits -eq 0 -and $baiduHits -eq 0 -and $brandQingjuanHits -gt 0) ('legacyBrandHits=' + $legacyBrandHits + ', baiduHits=' + $baiduHits + ', qingjuanHits=' + $brandQingjuanHits)
    $staticStudentLegacyOk = ($studentStaticFiles -gt 0 -and $studentLegacyHits -eq 0)
    $staticAdminLegacyOk = ($adminStaticFiles -gt 0 -and $adminLegacyHits -eq 0)
    Check 'package_static_student_admin_no_legacy_family_text' ($staticStudentLegacyOk -and $staticAdminLegacyOk) ('studentFiles=' + $studentStaticFiles + ', studentLegacyHits=' + $studentLegacyHits + ', adminFiles=' + $adminStaticFiles + ', adminLegacyHits=' + $adminLegacyHits)
    $staticStudentBaiduOk = ($studentStaticFiles -gt 0 -and $studentBaiduHits -eq 0)
    $staticAdminBaiduOk = ($adminStaticFiles -gt 0 -and $adminBaiduHits -eq 0)
    Check 'package_static_student_admin_no_baidu' ($staticStudentBaiduOk -and $staticAdminBaiduOk) ('studentFiles=' + $studentStaticFiles + ', studentBaiduHits=' + $studentBaiduHits + ', adminFiles=' + $adminStaticFiles + ', adminBaiduHits=' + $adminBaiduHits)

    $pkgJarSha = Get-Sha256 $jarPath
    Check 'package_jar_is_v103_build' ($pkgJarSha -ne '744a519d43f955d4e4d0c6e67248ffb19551d8675e1331de902c71ab4ca71c01') ('jar sha256=' + $pkgJarSha + ' differs from v1.0.2 baseline')

    # EDGE-07: make sure the Add-JreBinToPath check is not vacuous (definition-only text must fail)
    $addJreSelfTestOk = $true
    foreach ($t in @($startScriptText, $stopScriptText, $backupScriptText)) {
        $fullPass = Test-AddJreBinCallPresent $t
        $removedText = [regex]::Replace($t, '(?m)^[ \t]*Add-JreBinToPath[ \t]*(?:#.*)?\r?\n?', '')
        $removedRejected = -not (Test-AddJreBinCallPresent $removedText)
        if (-not ($fullPass -and $removedRejected)) { $addJreSelfTestOk = $false }
    }
    $defOnlySample = @'
function Add-JreBinToPath {
    if ($true) { $env:PATH = $normalized }
}
'@
    $defOnlyRejected = -not (Test-AddJreBinCallPresent $defOnlySample)
    Check 'add_jre_bin_assertion_not_vacuous' ($addJreSelfTestOk -and $defOnlyRejected) ('fullScriptsPassAndCallRemovedRejected=' + $addJreSelfTestOk + ', definitionOnlyRejected=' + $defOnlyRejected)

    # -----------------------------------------------------------------------
    # 1c. v1.0.2 isolated regression checks (no real firewall / master DB)
    # -----------------------------------------------------------------------
    $unitDir = Join-Path $WorkRoot 'unit'
    New-Item -ItemType Directory -Path $unitDir -Force | Out-Null

    # EDGE-02 protocol: stubbed Ensure-Network.ps1 must write STATUS=PARTIAL when Public->Private fails
    $ensPartialOk = $false
    $ensPartialDetail = ''
    try {
        $ensAdminPattern = 'if \(-not \$principal\.IsInRole\(\[Security\.Principal\.WindowsBuiltInRole\]::Administrator\)\) \{\s*throw ''[^'']*''\s*\}'
        if (-not [regex]::IsMatch($ensureScriptText, $ensAdminPattern)) { throw 'admin check pattern not found' }
        $ensStubs = @'
$script:__stubRuleCreated = $false
function Get-NetConnectionProfile {
    [CmdletBinding()]
    param()
    return @([pscustomobject]@{ Name = 'HomeWiFi'; InterfaceIndex = 7; NetworkCategory = 'Public' })
}
function Set-NetConnectionProfile {
    [CmdletBinding()]
    param([int]$InterfaceIndex, [string]$NetworkCategory)
    throw '拒绝访问（模拟切换失败）'
}
function Get-NetFirewallRule {
    [CmdletBinding()]
    param([string]$DisplayName)
    if ($DisplayName -eq 'qingjuan Web *') { return @() }
    if ($DisplayName -eq 'qingjuan Web 19000' -and $script:__stubRuleCreated) {
        return [pscustomobject]@{ Direction = 'Inbound'; Action = 'Allow'; Enabled = 'True'; Profile = 'Private' }
    }
    return @()
}
function Remove-NetFirewallRule {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline = $true)]$InputObject)
    process {}
}
function New-NetFirewallRule {
    [CmdletBinding()]
    param([string]$DisplayName, [string]$Description, [string]$Direction, [string]$Action, [string]$Protocol, [int]$LocalPort, [string]$Profile, [string]$Program, [string]$Enabled)
    $script:__stubRuleCreated = $true
}
function Get-NetFirewallPortFilter {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline = $true)]$InputObject)
    process { return [pscustomobject]@{ Protocol = 'TCP'; LocalPort = 19000 } }
}
function Get-NetFirewallApplicationFilter {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline = $true)]$InputObject)
    process { return [pscustomobject]@{ Program = $null } }
}
'@
        $ensMut = [regex]::Replace($ensureScriptText, $ensAdminPattern, '# mocked administrator check for isolated protocol test')
        $ensMut = $ensMut.Replace('$ErrorActionPreference = ''Stop''', '$ErrorActionPreference = ''Stop''' + "`r`n" + $ensStubs)
        $ensTestScript = Join-Path $unitDir 'Ensure-Network-stub.ps1'
        [IO.File]::WriteAllText($ensTestScript, $ensMut, (New-Object System.Text.UTF8Encoding($true)))
        $ensResultFile = Join-Path $unitDir 'network-result.txt'
        $ensArgLine = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $ensTestScript + '" -WebPort 19000 -ResultFile "' + $ensResultFile + '"'
        $ensRun = Invoke-ProcessCaptured -FilePath $script:psExePath -Arguments $ensArgLine -WorkingDirectory $unitDir -TimeoutMs 30000
        $ensMap = @{}
        if (Test-Path -LiteralPath $ensResultFile -PathType Leaf) {
            foreach ($line in [IO.File]::ReadAllLines($ensResultFile, [Text.Encoding]::UTF8)) {
                $idx = $line.IndexOf('=')
                if ($idx -gt 0) { $ensMap[$line.Substring(0, $idx)] = $line.Substring($idx + 1) }
            }
        }
        $ensStatus = [string]$ensMap['STATUS']
        $ensMsg = [string]$ensMap['MESSAGE']
        $ensErr = [string]$ensMap['ERROR']
        $ensPartialOk = ($ensRun.ExitCode -eq 0 -and $ensStatus -eq 'PARTIAL' -and $ensMsg.Contains('HomeWiFi') -and $ensMsg.Contains('手动') -and $ensMsg.Contains('专用网络') -and $ensErr.Contains('HomeWiFi') -and $ensErr.Contains('手动') -and $ensErr.Contains('专用网络'))
        $ensPartialDetail = 'exit=' + $ensRun.ExitCode + ', STATUS=' + $ensStatus + ', messageHasNetwork=' + $ensMsg.Contains('HomeWiFi') + ', errorHasNetwork=' + $ensErr.Contains('HomeWiFi')
    } catch {
        $ensPartialOk = $false
        $ensPartialDetail = 'harness error: ' + $_.Exception.Message
    }
    Check 'ensure_network_partial_protocol_on_switch_failure' $ensPartialOk $ensPartialDetail

    # EDGE-01 / EDGE-02: Invoke-FirewallEnsure partial + Show-FirewallResult yellow guidance
    $fwTest = $null
    $fwHarnessError = ''
    try {
        $fwFuncs = @(
            (Get-FunctionTextFromScript $startScriptPath 'Write-Info'),
            (Get-FunctionTextFromScript $startScriptPath 'Invoke-FirewallEnsure'),
            (Get-FunctionTextFromScript $startScriptPath 'Show-FirewallResult')
        )
        foreach ($ff in $fwFuncs) { if (-not $ff) { throw 'missing firewall function text' } }
        $fwRoot = Join-Path $unitDir 'fw-stub'
        New-Item -ItemType Directory -Path (Join-Path $fwRoot 'logs') -Force | Out-Null
        [IO.File]::WriteAllText((Join-Path $fwRoot 'Ensure-Network.ps1'), '# stub', (New-Object System.Text.UTF8Encoding($false)))
        $fwHarness = ($fwFuncs -join "`r`n") + "`r`n" + @'
$ErrorActionPreference = 'Stop'
$root = '__FWROOT__'
$logsDir = Join-Path $root 'logs'
$script:readyBefore = $false
$script:readyAfter = $false
$script:publicBefore = $false
$script:publicAfter = $false
$script:readyCalls = 0
$script:publicCalls = 0
$script:scenario = 'cancel'
$script:hostLines = New-Object System.Collections.Generic.List[object]
function Write-Host {
    param([Parameter(Position=0, ValueFromRemainingArguments=$true)][object[]]$Object, [ConsoleColor]$ForegroundColor = [ConsoleColor]::Gray)
    $msg = ($Object | ForEach-Object { [string]$_ }) -join ' '
    $script:hostLines.Add([pscustomobject]@{ Text = $msg; Color = [string]$ForegroundColor }) | Out-Null
}
function Test-FirewallReady {
    param([int]$Port, [string]$JavaPath = '')
    $script:readyCalls++
    if ($script:readyCalls -eq 1) { return [bool]$script:readyBefore }
    return [bool]$script:readyAfter
}
function Test-HasPublicProfile {
    $script:publicCalls++
    if ($script:publicCalls -eq 1) { return [bool]$script:publicBefore }
    return [bool]$script:publicAfter
}
function Start-Process {
    [CmdletBinding()]
    param([string]$FilePath, [string]$Verb, [string]$ArgumentList, [switch]$Wait, [switch]$PassThru)
    if ($script:scenario -eq 'cancel') { throw '操作已被用户取消（模拟 UAC 取消）。' }
    if ($script:scenario -eq 'partial') {
        $rf = Join-Path $logsDir 'network-result.txt'
        $lines = @('STATUS=PARTIAL', 'MESSAGE=已添加防火墙规则；部分网络配置自动切换失败：HomeWiFi，请手动将 Wi-Fi 设为专用网络', 'ERROR=以下网络未能自动切换为专用网络：HomeWiFi: 拒绝访问。请手动将 Wi-Fi 改为"专用网络"后再使用 Pad。', 'WEBPORT=19000')
        [IO.File]::WriteAllText($rf, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
        return [pscustomobject]@{ ExitCode = 0 }
    }
    return [pscustomobject]@{ ExitCode = 0 }
}
$script:readyBefore = $true; $script:readyAfter = $true
$script:publicBefore = $true; $script:publicAfter = $true
$script:readyCalls = 0; $script:publicCalls = 0; $script:scenario = 'cancel'
$r1 = Invoke-FirewallEnsure -Port 19000 -JavaPath 'C:\fake\java.exe'
$script:hostLines.Clear()
Show-FirewallResult -Result $r1 -Port 19000
$out1 = @($script:hostLines | Where-Object { $_.Text.Trim().Length -gt 0 } | ForEach-Object { [pscustomobject]@{ Text = $_.Text; Color = $_.Color } })
$script:readyBefore = $false; $script:readyAfter = $true
$script:publicBefore = $true; $script:publicAfter = $true
$script:readyCalls = 0; $script:publicCalls = 0; $script:scenario = 'partial'
$r2 = Invoke-FirewallEnsure -Port 19000 -JavaPath 'C:\fake\java.exe'
$script:hostLines.Clear()
Show-FirewallResult -Result $r2 -Port 19000
$out2 = @($script:hostLines | Where-Object { $_.Text.Trim().Length -gt 0 } | ForEach-Object { [pscustomobject]@{ Text = $_.Text; Color = $_.Color } })
[pscustomobject]@{ R1State = [string]$r1.State; R1Detail = [string]$r1.Detail; Out1 = $out1; R2State = [string]$r2.State; R2Detail = [string]$r2.Detail; Out2 = $out2 }
'@
        $fwHarness = $fwHarness.Replace('__FWROOT__', $fwRoot.Replace("'", "''"))
        $fwTest = & ([scriptblock]::Create($fwHarness))
    } catch {
        $fwHarnessError = $_.Exception.Message
    }
    $fw1Ok = $false
    $fw2Ok = $false
    if ($fwTest) {
        $fw1Out = @($fwTest.Out1)
        $fw2Out = @($fwTest.Out2)
        $fw1Text = (@($fw1Out | ForEach-Object { [string]$_.Text }) -join "`n")
        $fw2Text = (@($fw2Out | ForEach-Object { [string]$_.Text }) -join "`n")
        $fw1Yellow = ($fw1Out.Count -gt 0 -and @($fw1Out | Where-Object { [string]$_.Color -ne 'Yellow' }).Count -eq 0)
        $fw2Yellow = ($fw2Out.Count -gt 0 -and @($fw2Out | Where-Object { [string]$_.Color -ne 'Yellow' }).Count -eq 0)
        $fw1Ok = ($fwTest.R1State -eq 'partial' -and -not [string]::IsNullOrWhiteSpace($fwTest.R1Detail) -and $fw1Yellow -and $fw1Text.Contains('防火墙规则已就绪') -and $fw1Text.Contains('当前网络仍为公用网络') -and $fw1Text.Contains('可能取消了管理员授权或自动切换失败') -and $fw1Text.Contains('Pad 可能无法访问') -and $fw1Text.Contains('专用网络') -and $fw1Text.Contains('详情：' + $fwTest.R1Detail))
        $fw2Ok = ($fwTest.R2State -eq 'partial' -and $fwTest.R2Detail.Contains('HomeWiFi') -and $fwTest.R2Detail.Contains('专用网络') -and $fw2Yellow -and $fw2Text.Contains('防火墙规则已就绪') -and $fw2Text.Contains('网络配置文件类型') -and $fw2Text.Contains('专用网络') -and $fw2Text.Contains('详情：' + $fwTest.R2Detail))
    }
    Check 'firewall_public_cancel_uac_returns_partial_yellow_guidance' $fw1Ok ('state=' + $(if ($fwTest) { $fwTest.R1State } else { '' }) + ', yellow=' + $(if ($fwTest) { $fw1Yellow } else { $false }) + ', detailNonEmpty=' + $(if ($fwTest) { -not [string]::IsNullOrWhiteSpace($fwTest.R1Detail) } else { $false }) + $(if ($fwHarnessError) { ', error=' + $fwHarnessError } else { '' }))
    Check 'firewall_partial_protocol_result_shows_detail_and_manual_steps' $fw2Ok ('state=' + $(if ($fwTest) { $fwTest.R2State } else { '' }) + ', yellow=' + $(if ($fwTest) { $fw2Yellow } else { $false }) + ', detailHasNetwork=' + $(if ($fwTest) { $fwTest.R2Detail.Contains('HomeWiFi') } else { $false }) + $(if ($fwHarnessError) { ', error=' + $fwHarnessError } else { '' }))

    # EDGE-03: exact path boundary matching in both Start-Xzs.ps1 and Stop-Xzs.ps1
    $pathCasesTemplate = @'
$target = 'D:\qingjuan\xzs-local\mysql-data'
$cases = @(
    @('--datadir="D:\qingjuan\xzs-local\mysql-data"', $true),
    @('--datadir=D:\qingjuan\xzs-local\mysql-data\', $true),
    @('--datadir="D:\qingjuan\xzs-local\mysql-data-v2"', $false),
    @('--datadir="D:\qingjuan\xzs-local\mysql-data2"', $false),
    @('--datadir="D:\qingjuan\xzs-local\mysql-data_bak"', $false),
    @('--datadir="D:\qingjuan\xzs-local\mysql-data\sub"', $false),
    @('D:\qingjuan\xzs-local\mysql-data', $true),
    @('--datadir="D:\qingjuan\xzs-local\mysql-data\"', $true),
    @('--datadir="D:\qingjuan\xzs-local\mysql-data" --console', $true),
    @('x=D:\qingjuan\xzs-local\mysql-data x', $true),
    @('xD:\qingjuan\xzs-local\mysql-data', $false)
)
$bad = @()
foreach ($c in $cases) {
    $got = Test-CommandLineHasPath $c[0] $target
    if ($got -ne $c[1]) { $bad += ($c[0] + ' => ' + $got + ' expected ' + $c[1]) }
}
$bad
'@
    $pathStartFunc = Get-FunctionTextFromScript $startScriptPath 'Test-CommandLineHasPath'
    $pathStopFunc = Get-FunctionTextFromScript $stopScriptPath 'Test-CommandLineHasPath'
    $pathStartBad = @()
    $pathStopBad = @()
    try {
        if (-not $pathStartFunc) { throw 'missing Start function' }
        $pathStartBad = @(& ([scriptblock]::Create($pathStartFunc + "`r`n" + $pathCasesTemplate)))
    } catch { $pathStartBad = @('harness error: ' + $_.Exception.Message) }
    try {
        if (-not $pathStopFunc) { throw 'missing Stop function' }
        $pathStopBad = @(& ([scriptblock]::Create($pathStopFunc + "`r`n" + $pathCasesTemplate)))
    } catch { $pathStopBad = @('harness error: ' + $_.Exception.Message) }
    Check 'cmdline_path_boundary_exact_start' ($pathStartBad.Count -eq 0) ('cases=11, failures=' + $pathStartBad.Count + $(if ($pathStartBad.Count -gt 0) { ' -> ' + ($pathStartBad -join '; ') } else { '' }))
    Check 'cmdline_path_boundary_exact_stop' ($pathStopBad.Count -eq 0) ('cases=11, failures=' + $pathStopBad.Count + $(if ($pathStopBad.Count -gt 0) { ' -> ' + ($pathStopBad -join '; ') } else { '' }))

    # EDGE-04: Stop-MySqlByDataDir confirms exit, throws on timeout with residual PIDs, single query per poll
    $stopMysqlFunc = Get-FunctionTextFromScript $startScriptPath 'Stop-MySqlByDataDir'
    $stopMysqlTest = $null
    $stopMysqlError = ''
    try {
        if (-not $pathStartFunc -or -not $stopMysqlFunc) { throw 'missing Stop function text' }
        $stopMysqlHarness = $pathStartFunc + "`r`n" + $stopMysqlFunc + "`r`n" + @'
$ErrorActionPreference = 'Stop'
$savedRoot = $env:SystemRoot
$script:fakeMysql = @()
$script:fakeWrapperExited = $false
$script:stopMode = 'success'
$script:queryCount = 0
function Get-CimInstance {
    [CmdletBinding()]
    param([string]$ClassName, [string]$Filter)
    $script:queryCount++
    return $script:fakeMysql
}
function Stop-Process {
    [CmdletBinding()]
    param([int]$Id, [switch]$Force)
    if ($script:stopMode -eq 'success') {
        if ($Id -eq 43210) { $script:fakeMysql = @() }
        if ($Id -eq 40001) { $script:fakeWrapperExited = $true }
    }
}
function New-FakeWrapper {
    $w = [pscustomobject]@{ Id = 40001; HasExited = $false }
    $w | Add-Member -MemberType ScriptMethod -Name Refresh -Value { $this.HasExited = [bool]$script:fakeWrapperExited }
    return $w
}
$env:SystemRoot = Join-Path $env:TEMP ('fake-winroot-' + [guid]::NewGuid().ToString('N'))
$target = 'D:\qingjuan\xzs-local\mysql-data'
$successKilled = @()
$successThrew = $false
$successMessage = ''
$successQueries = 0
$successWrapperExited = $false
$failKilled = @()
$failThrew = $false
$failMessage = ''
$failQueries = 0
try {
    $script:stopMode = 'success'
    $script:queryCount = 0
    $script:fakeMysql = @([pscustomobject]@{ ProcessId = 43210; CommandLine = '--datadir="D:\qingjuan\xzs-local\mysql-data"' })
    $script:fakeWrapperExited = $false
    $wrapper1 = New-FakeWrapper
    try { $successKilled = @(Stop-MySqlByDataDir -TargetDataDir $target -Process $wrapper1) } catch { $successThrew = $true; $successMessage = $_.Exception.Message }
    $successQueries = $script:queryCount
    $successWrapperExited = [bool]$script:fakeWrapperExited
    $script:stopMode = 'fail'
    $script:queryCount = 0
    $script:fakeMysql = @([pscustomobject]@{ ProcessId = 43211; CommandLine = '--datadir="D:\qingjuan\xzs-local\mysql-data"' })
    $script:fakeWrapperExited = $false
    $wrapper2 = New-FakeWrapper
    try { $failKilled = @(Stop-MySqlByDataDir -TargetDataDir $target -Process $wrapper2) } catch { $failThrew = $true; $failMessage = $_.Exception.Message }
    $failQueries = $script:queryCount
} finally {
    $env:SystemRoot = $savedRoot
}
[pscustomobject]@{
    SuccessThrew = $successThrew
    SuccessMessage = $successMessage
    SuccessKilled = $successKilled
    SuccessQueries = $successQueries
    SuccessWrapperExited = $successWrapperExited
    FailThrew = $failThrew
    FailMessage = $failMessage
    FailKilled = $failKilled
    FailQueries = $failQueries
}
'@
        $stopMysqlTest = & ([scriptblock]::Create($stopMysqlHarness))
    } catch {
        $stopMysqlError = $_.Exception.Message
    }
    $stopSuccessOk = $false
    $stopFailOk = $false
    $stopSingleQueryOk = ([regex]::Matches($stopMysqlFunc, 'Get-CimInstance\s+Win32_Process').Count -eq 1)
    if ($stopMysqlTest) {
        $stopSuccessOk = (-not $stopMysqlTest.SuccessThrew) -and (@($stopMysqlTest.SuccessKilled) -contains 43210) -and (@($stopMysqlTest.SuccessKilled) -contains 40001) -and $stopMysqlTest.SuccessWrapperExited -and ([int]$stopMysqlTest.SuccessQueries -le 3)
        $stopFailOk = $stopMysqlTest.FailThrew -and ([string]$stopMysqlTest.FailMessage).Contains('43211') -and ([string]$stopMysqlTest.FailMessage).Contains('40001') -and ([string]$stopMysqlTest.FailMessage).Contains('超时') -and (@($stopMysqlTest.FailKilled).Count -eq 0)
    }
    Check 'mysql_stop_confirms_exit_and_single_process_query' ($stopSuccessOk -and $stopSingleQueryOk) ('success=' + $stopSuccessOk + ', killed=' + $(if ($stopMysqlTest) { @($stopMysqlTest.SuccessKilled) -join ',' } else { '' }) + ', queries=' + $(if ($stopMysqlTest) { $stopMysqlTest.SuccessQueries } else { '' }) + ', singleWin32Query=' + $stopSingleQueryOk + $(if ($stopMysqlError) { ', error=' + $stopMysqlError } else { '' }))
    Check 'mysql_stop_timeout_throws_residual_pids' $stopFailOk ('threw=' + $(if ($stopMysqlTest) { $stopMysqlTest.FailThrew } else { $false }) + ', hasMysqlPid=' + $(if ($stopMysqlTest) { ([string]$stopMysqlTest.FailMessage).Contains('43211') } else { $false }) + ', hasWrapperPid=' + $(if ($stopMysqlTest) { ([string]$stopMysqlTest.FailMessage).Contains('40001') } else { $false }) + $(if ($stopMysqlError) { ', error=' + $stopMysqlError } else { '' }))

    # EDGE-06: Get-MySqlExitHint accepts int64 signed/unsigned exit codes without overflow
    $hintFunc = Get-FunctionTextFromScript $startScriptPath 'Get-MySqlExitHint'
    $hintTest = $null
    $hintError = ''
    try {
        if (-not $hintFunc) { throw 'missing Get-MySqlExitHint text' }
        $hintHarness = $hintFunc + "`r`n" + @'
$ErrorActionPreference = 'Stop'
try {
    $a = [string](Get-MySqlExitHint -ExitCode ([int64]-1073741515))
    $b = [string](Get-MySqlExitHint -ExitCode ([int64]3221225781))
    $c = [string](Get-MySqlExitHint -ExitCode ([int64]1))
    [pscustomobject]@{ Threw = $false; Error = ''; A = $a; B = $b; C = $c }
} catch {
    [pscustomobject]@{ Threw = $true; Error = $_.Exception.Message; A = ''; B = ''; C = '' }
}
'@
        $hintTest = & ([scriptblock]::Create($hintHarness))
    } catch { $hintError = $_.Exception.Message }
    $hintOk = $false
    if ($hintTest) {
        $hintOk = (-not $hintTest.Threw) -and $hintTest.A.Contains('缺少 VC++ 运行库 DLL') -and $hintTest.B.Contains('缺少 VC++ 运行库 DLL') -and $hintTest.A.Contains('-1073741515') -and $hintTest.B.Contains('3221225781') -and $hintTest.C -eq ''
    }
    Check 'mysql_exit_hint_int64_signed_unsigned' $hintOk ('threw=' + $(if ($hintTest) { $hintTest.Threw } else { $true }) + ', signedHint=' + $(if ($hintTest) { $hintTest.A.Contains('0xC0000135') } else { $false }) + ', unsignedHint=' + $(if ($hintTest) { $hintTest.B.Contains('0xC0000135') } else { $false }) + ', code1Empty=' + $(if ($hintTest) { $hintTest.C -eq '' } else { $false }) + $(if ($hintError) { ', error=' + $hintError } elseif ($hintTest -and $hintTest.Error) { ', error=' + $hintTest.Error } else { '' }))

    # EDGE-05: pre-existing empty mysql-data + failed --initialize-insecure must clean datadir/config
    $e5Ok = $false
    $e5Detail = ''
    try {
        $e5Root = Join-Path $unitDir 'edge05'
        $e5Pkg = Join-Path $e5Root 'qingjuan'
        $e5Xzs = Join-Path $e5Pkg 'xzs-local'
        $e5MysqlBin = Join-Path $e5Xzs 'mysql-8.4.13-winx64\bin'
        $e5JreBin = Join-Path $e5Xzs 'jre\bin'
        $e5JarDir = Join-Path $e5Pkg 'xzs-mysql\docker\release'
        $e5SeedDir = Join-Path $e5Pkg 'seed'
        New-Item -ItemType Directory -Path $e5MysqlBin, $e5JreBin, $e5JarDir, $e5SeedDir -Force | Out-Null
        Copy-Item -LiteralPath $startScriptPath -Destination (Join-Path $e5Xzs 'Start-Xzs.ps1')
        [IO.File]::WriteAllBytes((Join-Path $e5JreBin 'java.exe'), [byte[]]@())
        [IO.File]::WriteAllBytes((Join-Path $e5MysqlBin 'mysql.exe'), [byte[]]@())
        [IO.File]::WriteAllBytes((Join-Path $e5JarDir 'xzs-3.9.0.jar'), [byte[]]@())
        [IO.File]::WriteAllText((Join-Path $e5SeedDir 'xzs-seed.sql'), 'SELECT 1;', (New-Object System.Text.UTF8Encoding($false)))
        $e5FakeCs = @'
using System;
using System.IO;
public class QingjuanSmokeFakeMysqld {
    public static int Main(string[] args) {
        string dataDir = null;
        foreach (string raw in args) {
            if (raw.StartsWith("--datadir=")) dataDir = raw.Substring("--datadir=".Length).Trim('"');
        }
        if (!string.IsNullOrEmpty(dataDir)) {
            Directory.CreateDirectory(dataDir);
            File.WriteAllText(Path.Combine(dataDir, "half-written.ibd"), "partial");
            string parent = Path.GetDirectoryName(dataDir.TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar));
            if (!string.IsNullOrEmpty(parent)) File.WriteAllText(Path.Combine(parent, "fake-mysqld-ran.marker"), "written");
        }
        return 1;
    }
}
'@
        $e5FakeExe = Join-Path $e5MysqlBin 'mysqld.exe'
        Add-Type -TypeDefinition $e5FakeCs -OutputAssembly $e5FakeExe -OutputType ConsoleApplication
        $e5DataDir = Join-Path $e5Xzs 'mysql-data'
        New-Item -ItemType Directory -Path $e5DataDir -Force | Out-Null
        $e5Args = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $e5Xzs 'Start-Xzs.ps1') + '" -NoOpenBrowser -NoPause -SkipFirewall -MysqlStartPort 19110 -WebStartPort 19111'
        $e5Run = Invoke-ProcessCaptured -FilePath $script:psExePath -Arguments $e5Args -WorkingDirectory $e5Pkg -TimeoutMs 60000
        $e5Runner = Test-Path -LiteralPath (Join-Path $e5Xzs 'fake-mysqld-ran.marker') -PathType Leaf
        $e5DataGone = -not (Test-Path -LiteralPath $e5DataDir)
        $e5CfgGone = (-not (Test-Path -LiteralPath (Join-Path $e5Xzs 'application-local.properties'))) -and (-not (Test-Path -LiteralPath (Join-Path $e5Xzs 'mysql-root.ini')))
        $e5OutText = [string]$e5Run.Out
        $e5Ok = ($e5Run.ExitCode -ne 0 -and $e5Runner -and $e5DataGone -and $e5CfgGone -and $e5OutText.Contains('首次初始化未完成') -and $e5OutText.Contains('MySQL 数据目录初始化失败'))
        $e5Detail = 'exit=' + $e5Run.ExitCode + ', fakeWroteHalfFile=' + $e5Runner + ', dataDirRemoved=' + $e5DataGone + ', configRemoved=' + $e5CfgGone + ', cleanupPathShown=' + $e5OutText.Contains('首次初始化未完成')
    } catch {
        $e5Ok = $false
        $e5Detail = 'harness error: ' + $_.Exception.Message
    }
    Check 'first_start_empty_mysql_data_init_failure_cleanup' $e5Ok $e5Detail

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
            if ([string]$l.LocalAddress -ne '127.0.0.1') { $webAddrOk = $false }
        }
        $webPid = [int]$webL[0].OwningProcess
    }
    $webProc = Get-ProcInfo $webPid
    $webProcName = ''
    $webCmd = ''
    $webExe = ''
    if ($webProc) { $webProcName = [string]$webProc.Name; $webCmd = [string]$webProc.CommandLine; $webExe = [string]$webProc.ExecutablePath }
    $expectedJavaExe = Join-Path $pkgRoot 'xzs-local\jre\bin\java.exe'
    $fixedExpectedJavaExe = 'C:\Users\Public\qingjuan-smoke\unzipped\qingjuan-1.0.3\xzs-local\jre\bin\java.exe'
    $defaultWorkRootUsed = ($WorkRoot -ieq 'C:\Users\Public\qingjuan-smoke')
    $webListenerSummary = (($webL | ForEach-Object { [string]$_.LocalAddress + ':' + [string]$_.LocalPort }) -join ', ')
    Check 'web_listener_loopback_only' ($webL.Count -ge 1 -and $webAddrOk) ('listeners=' + $webL.Count + ' addresses=' + (($webL | ForEach-Object { [string]$_.LocalAddress }) -join ',') + ' ports=' + (($webL | ForEach-Object { [string]$_.LocalPort }) -join ',') + ' port=' + $actualWebPort)
    Check 'web_process_is_packaged_jre' ($webProcName -ieq 'java.exe' -and $webExe -ieq $expectedJavaExe -and $webCmd.IndexOf($pkgRoot, [StringComparison]::OrdinalIgnoreCase) -ge 0) ('pid=' + $webPid + ' name=' + $webProcName + ' exe=' + $webExe + ' expected=' + $expectedJavaExe)
    Check 'web_java_path_fixed_workroot_stable' ($webExe -ieq $expectedJavaExe -and ((-not $defaultWorkRootUsed) -or ($webExe -ieq $fixedExpectedJavaExe))) ('javaExe=' + $webExe + ' defaultWorkRoot=' + $defaultWorkRootUsed + ' fixedExpected=' + $(if ($defaultWorkRootUsed) { $fixedExpectedJavaExe } else { $expectedJavaExe }))
    Check 'web_process_loopback_address_arg' ([bool]($webCmd -and $webCmd.Contains('--server.address=127.0.0.1'))) ('cmdlineHasLoopbackArg=' + [bool]($webCmd -and $webCmd.Contains('--server.address=127.0.0.1')))
    $script:reportExtra.Add('- Web java.exe observed: `' + [string]$webExe + '` (expected `' + [string]$expectedJavaExe + '`)') | Out-Null
    $script:reportExtra.Add('- Web listener observed: `' + $webListenerSummary + '` (LoopbackOnly, expected 127.0.0.1 only)') | Out-Null

    # HTTP checks
    foreach ($ep in @('student/index.html', 'admin/index.html')) {
        $urlLocal = 'http://127.0.0.1:' + $actualWebPort + '/' + $ep
        $r = Get-HttpStatus $urlLocal
        Check ('http_local_' + ($ep -replace '[/.]', '_')) ($r.Status -eq 200) ('GET ' + $urlLocal + ' -> HTTP ' + $r.Status + ' len=' + $r.Length + $(if ($r.Error) { ' err=' + $r.Error } else { '' }))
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
    # 4b. v1.0.3 backend security & grading regression (AC-01/02/03)
    # -----------------------------------------------------------------------
    Write-Log '[smoke] v1.0.3 backend security and subjective grading regression...'
    $apiBase = 'http://127.0.0.1:' + $actualWebPort

    # B-01: student paper select strips correct/correctArray/analyze; missing paper returns friendly code 2
    $selectRes = Invoke-JsonPost -Url ($apiBase + '/api/student/exam/paper/select/3') -Body '{}' -Cookies $studentCookies
    $selCode = -1
    $selQCount = 0
    $selLeak = 0
    $selMissingProp = 0
    $selItemsMeta = @()
    if ($selectRes.Body) {
        try {
            $sj = $selectRes.Body | ConvertFrom-Json
            $selCode = [int]$sj.code
            $allQuestions = @()
            foreach ($ti in @($sj.response.titleItems)) {
                foreach ($q in @($ti.questionItems)) { $allQuestions += $q }
            }
            $allQuestions = @($allQuestions | Sort-Object @{ Expression = { [int]$_.itemOrder } })
            $selQCount = $allQuestions.Count
            foreach ($q in $allQuestions) {
                $props = @($q.PSObject.Properties.Name)
                foreach ($requiredProp in @('correct', 'correctArray', 'analyze')) {
                    if ($props -notcontains $requiredProp) { $selMissingProp++ }
                }
                if (-not [string]::IsNullOrEmpty([string]$q.correct)) { $selLeak++ }
                if ($null -ne $q.correctArray -and @($q.correctArray).Count -gt 0) { $selLeak++ }
                if (-not [string]::IsNullOrEmpty([string]$q.analyze)) { $selLeak++ }
                $selItemsMeta += [pscustomobject]@{
                    questionId = [int]$q.id
                    questionType = [int]$q.questionType
                    itemOrder = [int]$q.itemOrder
                }
            }
        } catch {}
    }
    Check 'student_paper_select_strips_answers' ($selectRes.Status -eq 200 -and $selCode -eq 1 -and $selQCount -eq 20 -and $selLeak -eq 0 -and $selMissingProp -eq 0) ('HTTP=' + $selectRes.Status + ' code=' + $selCode + ' questions=' + $selQCount + ' leakedFieldValues=' + $selLeak + ' missingProps=' + $selMissingProp)

    $missingSel = Invoke-JsonPost -Url ($apiBase + '/api/student/exam/paper/select/999999') -Body '{}' -Cookies $studentCookies
    $msCode = -1
    $msMsg = ''
    if ($missingSel.Body) { try { $mj = $missingSel.Body | ConvertFrom-Json; $msCode = [int]$mj.code; $msMsg = [string]$mj.message } catch {} }
    Check 'student_paper_select_missing_friendly' ($missingSel.Status -eq 200 -and $msCode -eq 2 -and $msMsg.Contains('试卷不存在')) ('HTTP=' + $missingSel.Status + ' code=' + $msCode + ' message=' + $msMsg)

    # B-02: horizontal privilege checks on read/{id} and edit (other user's answer and non-existent answer)
    $otherIns = Invoke-Sql -Sql "INSERT INTO t_exam_paper_answer (exam_paper_id, paper_name, create_user, status) VALUES (1, 'smoke-other-answer', 2, 1); SELECT LAST_INSERT_ID();" -Tag 'otheranswer' -PkgRoot $pkgRoot -IniPath $iniPath -MysqlPort $actualMysqlPort
    $otherAnsId = 0
    if ($otherIns.Lines.Count -gt 0) { try { $otherAnsId = [int]$otherIns.Lines[0].Trim() } catch { $otherAnsId = 0 } }

    $readOther = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/read/' + $otherAnsId) -Body '{}' -Cookies $studentCookies
    $roCode = -1
    $roMsg = ''
    if ($readOther.Body) { try { $rj = $readOther.Body | ConvertFrom-Json; $roCode = [int]$rj.code; $roMsg = [string]$rj.message } catch {} }
    $readMissing = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/read/999999') -Body '{}' -Cookies $studentCookies
    $rmCode = -1
    $rmMsg = ''
    if ($readMissing.Body) { try { $rj2 = $readMissing.Body | ConvertFrom-Json; $rmCode = [int]$rj2.code; $rmMsg = [string]$rj2.message } catch {} }
    Check 'student_answer_read_forbidden_other' ($readOther.Status -eq 200 -and $roCode -eq 403 -and $roMsg.Contains('无权访问该答卷')) ('otherId=' + $otherAnsId + ' HTTP=' + $readOther.Status + ' code=' + $roCode + ' message=' + $roMsg)
    Check 'student_answer_read_forbidden_missing' ($readMissing.Status -eq 200 -and $rmCode -eq 403 -and $rmMsg.Contains('无权访问该答卷') -and $rmMsg -eq $roMsg) ('HTTP=' + $readMissing.Status + ' code=' + $rmCode + ' message=' + $rmMsg)

    $editOtherBody = (@{ id = $otherAnsId; doTime = 1; answerItems = @(@{ id = 999999; questionId = 1; doRight = $null; score = '0'; questionScore = '3' }) } | ConvertTo-Json -Depth 6 -Compress)
    $editOther = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/edit') -Body $editOtherBody -Cookies $studentCookies
    $eoCode = -1
    $eoMsg = ''
    if ($editOther.Body) { try { $ej = $editOther.Body | ConvertFrom-Json; $eoCode = [int]$ej.code; $eoMsg = [string]$ej.message } catch {} }
    $editMissingBody = (@{ id = 999999; doTime = 1; answerItems = @(@{ id = 999999; questionId = 1; doRight = $null; score = '0'; questionScore = '3' }) } | ConvertTo-Json -Depth 6 -Compress)
    $editMissing = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/edit') -Body $editMissingBody -Cookies $studentCookies
    $emCode = -1
    $emMsg = ''
    if ($editMissing.Body) { try { $ej2 = $editMissing.Body | ConvertFrom-Json; $emCode = [int]$ej2.code; $emMsg = [string]$ej2.message } catch {} }
    Check 'student_answer_edit_forbidden_other' ($editOther.Status -eq 200 -and $eoCode -eq 403 -and $eoMsg.Contains('无权操作该答卷')) ('otherId=' + $otherAnsId + ' HTTP=' + $editOther.Status + ' code=' + $eoCode + ' message=' + $eoMsg)
    Check 'student_answer_edit_forbidden_missing' ($editMissing.Status -eq 200 -and $emCode -eq 403 -and $emMsg.Contains('无权操作该答卷') -and $emMsg -eq $eoMsg) ('HTTP=' + $editMissing.Status + ' code=' + $emCode + ' message=' + $emMsg)

    # B-03 / AC-03: paper 3 has 19 single-choice + 1 short-answer (question id 60, score 10.0)
    $submitItems = @()
    foreach ($meta in $selItemsMeta) {
        $content = 'A'
        $contentArray = @()
        if ($meta.questionType -eq 5) { $content = 'smoke subjective answer' }
        elseif ($meta.questionType -eq 2 -or $meta.questionType -eq 4) { $content = $null; $contentArray = @('A') }
        $submitItems += @{ questionId = $meta.questionId; content = $content; contentArray = $contentArray; itemOrder = $meta.itemOrder }
    }
    $submitBody = (@{ id = 3; doTime = 12; answerItems = $submitItems } | ConvertTo-Json -Depth 8 -Compress)
    $subRes = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/answerSubmit') -Body $submitBody -Cookies $studentCookies
    $subCode = -1
    if ($subRes.Body) { try { $subCode = [int](($subRes.Body | ConvertFrom-Json).code) } catch {} }
    $ansQ = Invoke-Sql -Sql "SELECT 'ANS', CONCAT_WS(',', id, status, IFNULL(user_score,0), IFNULL(question_correct,0), IFNULL(system_score,0)) FROM t_exam_paper_answer WHERE exam_paper_id=3 AND create_user=1 ORDER BY id DESC LIMIT 1;" -Tag 'ansafter' -PkgRoot $pkgRoot -IniPath $iniPath -MysqlPort $actualMysqlPort
    $ansParts = @([string]$ansQ.Map['ANS'] -split ',')
    $ansId = 0; $ansStatus = -1; $ansUserScore = 0; $ansQCorrect = 0; $ansSystemScore = 0
    if ($ansParts.Count -ge 5) {
        try {
            $ansId = [int]$ansParts[0]; $ansStatus = [int]$ansParts[1]; $ansUserScore = [int]$ansParts[2]; $ansQCorrect = [int]$ansParts[3]; $ansSystemScore = [int]$ansParts[4]
        } catch {}
    }
    Check 'subjective_submit_wait_judge' ($subRes.Status -eq 200 -and $subCode -eq 1 -and $ansId -gt 0 -and $ansStatus -eq 1 -and $ansUserScore -eq $ansSystemScore) ('code=' + $subCode + ' answerId=' + $ansId + ' status=' + $ansStatus + ' userScore=' + $ansUserScore + ' systemScore=' + $ansSystemScore)

    $readOwner = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/read/' + $ansId) -Body '{}' -Cookies $studentCookies
    $ro2Code = -1; $ro2Items = 0; $ro2SolutionCount = 0; $ro2Answer = $null
    if ($readOwner.Body) {
        try {
            $rj3 = $readOwner.Body | ConvertFrom-Json
            $ro2Code = [int]$rj3.code
            $ro2Answer = $rj3.response.answer
            $ro2Items = @($ro2Answer.answerItems).Count
            foreach ($ti in @($rj3.response.paper.titleItems)) {
                foreach ($q in @($ti.questionItems)) {
                    if ((-not [string]::IsNullOrEmpty([string]$q.correct)) -or (-not [string]::IsNullOrEmpty([string]$q.analyze)) -or ($null -ne $q.correctArray -and @($q.correctArray).Count -gt 0)) { $ro2SolutionCount++ }
                }
            }
        } catch {}
    }
    Check 'student_answer_read_owner_has_solution' ($readOwner.Status -eq 200 -and $ro2Code -eq 1 -and $ro2Items -eq 20 -and $ro2SolutionCount -eq 20) ('code=' + $ro2Code + ' answerItems=' + $ro2Items + ' questionsWithSolution=' + $ro2SolutionCount)

    $editItems = @()
    $subjectiveCount = 0
    $addedUnits = 0
    if ($ro2Answer) {
        foreach ($ai in @($ro2Answer.answerItems)) {
            $scoreVal = $ai.score
            if ($null -eq $ai.doRight) {
                $scoreVal = [string]$ai.questionScore
                $subjectiveCount++
                $addedUnits += [int]([double]$ai.questionScore * 10)
            }
            $editItems += @{
                id = $ai.id
                questionId = $ai.questionId
                doRight = $ai.doRight
                content = $ai.content
                itemOrder = $ai.itemOrder
                contentArray = $ai.contentArray
                score = $scoreVal
                questionScore = $ai.questionScore
            }
        }
    }
    $editBody = (@{ id = $ansId; doTime = $ro2Answer.doTime; answerItems = $editItems } | ConvertTo-Json -Depth 8 -Compress)
    $editRes = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/edit') -Body $editBody -Cookies $studentCookies
    $edCode = -1
    $edScore = ''
    if ($editRes.Body) { try { $edj = $editRes.Body | ConvertFrom-Json; $edCode = [int]$edj.code; $edScore = [string]$edj.response } catch {} }
    $expectedUnits = $ansUserScore + $addedUnits
    $expectedQCorrect = $ansQCorrect + $subjectiveCount
    $scoreOk = $false
    try { $scoreOk = ([double]$edScore -eq ($expectedUnits / 10.0)) } catch {}
    Check 'subjective_edit_success_score' ($editRes.Status -eq 200 -and $edCode -eq 1 -and $subjectiveCount -ge 1 -and $scoreOk) ('HTTP=' + $editRes.Status + ' code=' + $edCode + ' editScore=' + $edScore + ' expectedScore=' + ($expectedUnits / 10.0) + ' subjectiveCount=' + $subjectiveCount + ' addedUnits=' + $addedUnits)

    $afterQ = Invoke-Sql -Sql "SELECT 'ANS', CONCAT_WS(',', status, IFNULL(user_score,0), IFNULL(question_correct,0)) FROM t_exam_paper_answer WHERE id=$ansId; SELECT 'SUBJ', CONCAT_WS(',', COUNT(*), IFNULL(SUM(customer_score),0), IFNULL(SUM(do_right+0),0)) FROM t_exam_paper_question_customer_answer WHERE exam_paper_answer_id=$ansId AND question_id=60;" -Tag 'ansafteredit' -PkgRoot $pkgRoot -IniPath $iniPath -MysqlPort $actualMysqlPort
    $afterAns = @([string]$afterQ.Map['ANS'] -split ',')
    $afterSubj = @([string]$afterQ.Map['SUBJ'] -split ',')
    $dbStatus = -1; $dbUserScore = -1; $dbQCorrect = -1; $dbSubjCnt = 0; $dbSubjScore = 0; $dbSubjRight = 0
    if ($afterAns.Count -ge 3) { $dbStatus = [int]$afterAns[0]; $dbUserScore = [int]$afterAns[1]; $dbQCorrect = [int]$afterAns[2] }
    if ($afterSubj.Count -ge 3) { $dbSubjCnt = [int]$afterSubj[0]; $dbSubjScore = [int]$afterSubj[1]; $dbSubjRight = [int]$afterSubj[2] }
    Check 'subjective_edit_db_completed' ($dbStatus -eq 2 -and $dbUserScore -eq $expectedUnits -and $dbQCorrect -eq $expectedQCorrect -and $dbSubjCnt -eq 1 -and $dbSubjScore -eq $addedUnits -and $dbSubjRight -eq 1) ('status=' + $dbStatus + ' userScore=' + $dbUserScore + ' expected=' + $expectedUnits + ' questionCorrect=' + $dbQCorrect + ' expected=' + $expectedQCorrect + ' subjRows=' + $dbSubjCnt + ' subjScore=' + $dbSubjScore + ' subjDoRight=' + $dbSubjRight)

    $readAfter = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/read/' + $ansId) -Body '{}' -Cookies $studentCookies
    $raCode = -1; $raSubjDoRight = $null; $raSubjScore = ''; $raSubjQuestionScore = ''; $raScore = ''
    if ($readAfter.Body) {
        try {
            $raj = $readAfter.Body | ConvertFrom-Json
            $raCode = [int]$raj.code
            $raScore = [string]$raj.response.answer.score
            foreach ($ai2 in @($raj.response.answer.answerItems)) {
                if ([int]$ai2.questionId -eq 60) {
                    $raSubjDoRight = $ai2.doRight
                    $raSubjScore = [string]$ai2.score
                    $raSubjQuestionScore = [string]$ai2.questionScore
                }
            }
        } catch {}
    }
    Check 'student_answer_read_after_judge_consistent' ($readAfter.Status -eq 200 -and $raCode -eq 1 -and $raSubjDoRight -eq $true -and $raSubjScore -eq $raSubjQuestionScore -and $raScore -eq $edScore) ('code=' + $raCode + ' score=' + $raScore + ' subjDoRight=' + $raSubjDoRight + ' subjScore=' + $raSubjScore + ' subjQuestionScore=' + $raSubjQuestionScore)

    $ansPageRes = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/pageList') -Body '{"pageIndex":1,"pageSize":50}' -Cookies $studentCookies
    $apCode = -1; $apFound = $false; $apStatus = -1; $apPaperId = -1
    if ($ansPageRes.Body) {
        try {
            $apj = $ansPageRes.Body | ConvertFrom-Json
            $apCode = [int]$apj.code
            foreach ($rec in @($apj.response.list)) {
                if ([int]$rec.id -eq $ansId) {
                    $apFound = $true
                    $apStatus = [int]$rec.status
                    if ($null -ne $rec.examPaperId) { $apPaperId = [int]$rec.examPaperId }
                }
            }
        } catch {}
    }
    Check 'student_answer_pageList_completed_with_examPaperId' ($ansPageRes.Status -eq 200 -and $apCode -eq 1 -and $apFound -and $apStatus -eq 2 -and $apPaperId -eq 3) ('code=' + $apCode + ' found=' + $apFound + ' status=' + $apStatus + ' examPaperId=' + $apPaperId)

    $logDir = Join-Path $pkgRoot 'xzs-local\logs'
    $sqlErrHits = 0
    $logFiles = @(Get-ChildItem -LiteralPath $logDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'xzs.*.log' -or $_.Name -like 'web-*' })
    foreach ($lf in $logFiles) {
        $lt = Read-TextFileRetry $lf.FullName
        if ($lt.Contains('SQLSyntaxErrorException') -or $lt.Contains('BadSqlGrammarException')) { $sqlErrHits++ }
    }
    Check 'judge_submit_no_sql_error_in_logs' ($sqlErrHits -eq 0) ('scannedLogs=' + $logFiles.Count + ' sqlErrorHits=' + $sqlErrHits)

    # B-03: tampered answer item id (belongs to another answer) must be rejected without changing status
    $subRes2 = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/answerSubmit') -Body $submitBody -Cookies $studentCookies
    $ansQ2 = Invoke-Sql -Sql "SELECT 'ANS2', CONCAT_WS(',', id, status) FROM t_exam_paper_answer WHERE exam_paper_id=3 AND create_user=1 ORDER BY id DESC LIMIT 1; SELECT 'ITEM1', IFNULL((SELECT id FROM t_exam_paper_question_customer_answer WHERE exam_paper_answer_id=$ansId ORDER BY id LIMIT 1), 0);" -Tag 'ans2' -PkgRoot $pkgRoot -IniPath $iniPath -MysqlPort $actualMysqlPort
    $ans2Parts = @([string]$ansQ2.Map['ANS2'] -split ',')
    $ansId2 = 0; $firstItemId = 0
    if ($ans2Parts.Count -ge 2) { $ansId2 = [int]$ans2Parts[0] }
    if ([string]$ansQ2.Map['ITEM1'] -ne '') { $firstItemId = [int]$ansQ2.Map['ITEM1'] }
    $tamperRejected = $false
    $tamperCode = -1
    if ($ansId2 -gt 0 -and $ansId2 -ne $ansId -and $firstItemId -gt 0) {
        $read2 = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/read/' + $ansId2) -Body '{}' -Cookies $studentCookies
        $tamperItems = @()
        if ($read2.Body) {
            try {
                $rj4 = $read2.Body | ConvertFrom-Json
                $idx = 0
                foreach ($ai3 in @($rj4.response.answer.answerItems)) {
                    $itemId = $ai3.id
                    if ($idx -eq 0) { $itemId = $firstItemId }
                    $idx++
                    $tamperItems += @{ id = $itemId; questionId = $ai3.questionId; doRight = $ai3.doRight; content = $ai3.content; itemOrder = $ai3.itemOrder; contentArray = $ai3.contentArray; score = $ai3.score; questionScore = $ai3.questionScore }
                }
                $tamperBody = (@{ id = $ansId2; doTime = 1; answerItems = $tamperItems } | ConvertTo-Json -Depth 8 -Compress)
                $tamperRes = Invoke-JsonPost -Url ($apiBase + '/api/student/exampaper/answer/edit') -Body $tamperBody -Cookies $studentCookies
                if ($tamperRes.Body) { try { $tj = $tamperRes.Body | ConvertFrom-Json; $tamperCode = [int]$tj.code; $tamperRejected = ($tamperCode -eq 403) } catch {} }
            } catch {}
        }
    }
    $ans2After = Invoke-Sql -Sql "SELECT 'ST2', IFNULL((SELECT status FROM t_exam_paper_answer WHERE id=$ansId2), -1);" -Tag 'ans2after' -PkgRoot $pkgRoot -IniPath $iniPath -MysqlPort $actualMysqlPort
    $ans2StatusAfter = -1
    if ([string]$ans2After.Map['ST2'] -ne '') { $ans2StatusAfter = [int]$ans2After.Map['ST2'] }
    Check 'student_answer_edit_tampered_item_forbidden' ($ansId2 -gt 0 -and $tamperRejected -and $ans2StatusAfter -eq 1) ('answerId2=' + $ansId2 + ' borrowedItemId=' + $firstItemId + ' editCode=' + $tamperCode + ' statusAfter=' + $ans2StatusAfter)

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
    $backupFiles = @(Get-ChildItem -LiteralPath $backupDir -Filter 'qingjuan-backup-*.sql' -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTimeUtc -Descending)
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
    $where = ''
    try { $where = ' @ line ' + $_.InvocationInfo.ScriptLineNumber + ': ' + ([string]$_.InvocationInfo.Line).Trim() } catch {}
    Check 'fatal_error' $false ($msg + $where)
    Write-Log ('[smoke] FATAL: ' + $msg + $where)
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
    $lines.Add('# qingjuan v1.0.3 smoke test report') | Out-Null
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
    $lines.Add('- v1.0.2 coverage: baseline PE import tables, app-local 17 VC++/UCRT DLLs and minimal-PATH checks retained; new isolated checks cover Ensure-Network PARTIAL protocol, firewall cancel-UAC/partial yellow guidance, exact command-line path boundaries, MySQL stop timeout/exit confirmation, int64 exit hint, pre-existing empty mysql-data init-failure cleanup, non-vacuous Add-JreBinToPath assertion, package docs/DLL disclosure and BOM/CRLF/PS5.1 parse contracts. Real firewall/UAC changes remain skipped in this automated run.') | Out-Null
    $lines.Add('- v1.0.3 coverage: student paper select strips correct/correctArray/analyze, missing paper friendly code 2, read/edit cross-user and missing answer return code 403 without existence leak, subjective answer submit -> wait-judge -> full-score edit -> completed with DB user_score/question_correct/customer_score/do_right updates and no SQL syntax error in logs, tampered answer-item id rejected, pageList exposes examPaperId/status, release docs risk disclosure, jar static no hm.baidu, source patch present.') | Out-Null
    $lines.Add('- Phase 3 coverage: package/launcher renamed to qingjuan (启动青卷.cmd / 停止青卷.cmd, qingjuan-1.0.3-win-x64.zip, VERSION=qingjuan 1.0.3, patch xzs-3.9.0-qingjuan-v1.0.3.patch); default WorkRoot is fixed at C:\Users\Public\qingjuan-smoke (cleared before reuse; java.exe path stable across runs); launcher is started with -LoopbackOnly so Web listens on 127.0.0.1 only; host Windows firewall rules are never modified.') | Out-Null
    $lines.Add('- Real Pad/browser UI interaction and real mouse double-click are manual acceptance items; this script validates HTTP/API/SQL end-to-end.') | Out-Null
    $lines.Add('') | Out-Null
    [IO.File]::WriteAllText($ReportPath, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    Write-Log ('[smoke] Report: ' + $ReportPath)
} catch {
    Write-Log ('[smoke] Failed to write report: ' + $_.Exception.Message)
}

Write-Log ('[smoke] RESULT: passed=' + $script:passCount + ' failed=' + $script:failCount + ' exit=' + $exitCode)
exit $exitCode
