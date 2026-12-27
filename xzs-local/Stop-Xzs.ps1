# home-quiz 停止脚本（Windows PowerShell 5.1 兼容）
# 只停止本项目实例：按配置读取实际端口，精确匹配本安装目录的 jar / mysql-data，绝不误杀其他 java / mysqld。
[CmdletBinding()]
param(
    [switch]$NoPause
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch {}

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition }
$root = [IO.Path]::GetFullPath($scriptDir)
$repo = [IO.Path]::GetFullPath((Join-Path $root '..'))
$jreBinDir = Join-Path $root 'jre\bin'

function Add-JreBinToPath {
    if (-not (Test-Path -LiteralPath $jreBinDir -PathType Container)) { return }
    $normalized = [IO.Path]::GetFullPath($jreBinDir).TrimEnd('\')
    $current = [string]$env:PATH
    $kept = New-Object System.Collections.Generic.List[string]
    if ($current) {
        foreach ($part in ($current -split ';')) {
            $t = $part.Trim()
            if (-not $t) { continue }
            $u = $t.Trim('"').TrimEnd('\')
            if ($u.Equals($normalized, [StringComparison]::OrdinalIgnoreCase)) { continue }
            $kept.Add($part) | Out-Null
        }
    }
    if ($kept.Count -gt 0) { $env:PATH = $normalized + ';' + ($kept -join ';') }
    else { $env:PATH = $normalized }
}
Add-JreBinToPath

$mysqlHome = Join-Path $root 'mysql-8.4.13-winx64'
$mysqlAdmin = Join-Path $mysqlHome 'bin\mysqladmin.exe'
$mysqlServer = Join-Path $mysqlHome 'bin\mysqld.exe'
$jar = Join-Path $repo 'xzs-mysql\docker\release\xzs-3.9.0.jar'
$dataDir = Join-Path $root 'mysql-data'
$logsDir = Join-Path $root 'logs'
$configFile = Join-Path $root 'application-local.properties'
$iniFile = Join-Path $root 'mysql-root.ini'

function Write-Info([string]$Message) { Write-Host ("[home-quiz] " + $Message) }
function Write-Warn([string]$Message) { Write-Host ("[警告] " + $Message) -ForegroundColor Yellow }

function Read-Properties([string]$Path) {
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

function Get-PortFromIni([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 0 }
    try {
        foreach ($line in [IO.File]::ReadAllLines($Path, [Text.Encoding]::UTF8)) {
            $t = $line.Trim()
            if ($t -match '^(?i)port\s*=\s*(\d+)\s*$') { return [int]$Matches[1] }
        }
    } catch {}
    return 0
}

function Get-MySqlPortFromSettings([hashtable]$Settings) {
    $url = [string]$Settings['spring.datasource.url']
    if ($url -match '^jdbc:mysql://[^:/]+:(\d+)/') { return [int]$Matches[1] }
    return 0
}

function ConvertTo-Port([string]$Value) {
    if ($Value -match '^\s*(\d+)\s*$') {
        $n = [int]$Matches[1]
        if ($n -ge 1 -and $n -le 65535) { return $n }
    }
    return 0
}

function Get-ListenerAny([int]$Port) {
    try {
        return (Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1)
    } catch {
        try {
            $props = [System.Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties()
            foreach ($ep in $props.GetActiveTcpListeners()) {
                if ($ep.Port -eq $Port) {
                    return [pscustomobject]@{ LocalAddress = $ep.Address; LocalPort = $ep.Port; OwningProcess = 0 }
                }
            }
        } catch {}
    }
    return $null
}

function Get-ProcessCommandLine([int]$ProcessId) {
    if ($ProcessId -le 0) { return '' }
    try {
        $p = Get-CimInstance Win32_Process -Filter "ProcessId=$ProcessId" -ErrorAction Stop
        if ($p -and $p.CommandLine) { return [string]$p.CommandLine }
    } catch {}
    return ''
}

function Test-CommandLineHasPath([string]$CommandLine, [string]$Path) {
    if ([string]::IsNullOrEmpty($CommandLine) -or [string]::IsNullOrEmpty($Path)) { return $false }
    $cmd = $CommandLine.Replace('\', '/').ToLowerInvariant()
    $p = ''
    try { $p = [IO.Path]::GetFullPath($Path).Replace('\', '/').TrimEnd('/').ToLowerInvariant() } catch { return $false }
    if (-not $p) { return $false }
    $from = 0
    while ($from -lt $cmd.Length) {
        $idx = $cmd.IndexOf($p, $from)
        if ($idx -lt 0) { break }
        $startOk = $false
        if ($idx -eq 0) {
            $startOk = $true
        } else {
            $prev = $cmd[$idx - 1]
            if ([char]::IsWhiteSpace($prev) -or $prev -eq [char]34 -or $prev -eq [char]39 -or $prev -eq [char]61) { $startOk = $true }
        }
        if ($startOk) {
            $end = $idx + $p.Length
            $endOk = $false
            if ($end -eq $cmd.Length) {
                $endOk = $true
            } else {
                $next = $cmd[$end]
                if ([char]::IsWhiteSpace($next) -or $next -eq [char]34 -or $next -eq [char]39) {
                    $endOk = $true
                } elseif ($next -eq [char]47) {
                    $afterSlash = $end + 1
                    if ($afterSlash -eq $cmd.Length) {
                        $endOk = $true
                    } else {
                        $next2 = $cmd[$afterSlash]
                        if ([char]::IsWhiteSpace($next2) -or $next2 -eq [char]34 -or $next2 -eq [char]39) { $endOk = $true }
                    }
                }
            }
            if ($endOk) { return $true }
        }
        $from = $idx + 1
    }
    return $false
}

function Wait-PortClosed([int]$Port, [int]$TimeoutSec = 10) {
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        if (-not (Get-ListenerAny $Port)) { return $true }
        Start-Sleep -Milliseconds 300
    }
    return (-not (Get-ListenerAny $Port))
}

# 1. 读取实际端口
if (-not (Test-Path -LiteralPath $configFile -PathType Leaf) -and -not (Test-Path -LiteralPath $iniFile -PathType Leaf)) {
    Write-Info '尚未初始化（没有找到 application-local.properties / mysql-root.ini），没有需要停止的服务。'
    exit 0
}

$settings = Read-Properties $configFile
$webPort = ConvertTo-Port ([string]$settings['server.port'])
$mysqlPort = Get-PortFromIni $iniFile
if ($mysqlPort -le 0) { $mysqlPort = Get-MySqlPortFromSettings $settings }

Write-Info '正在停止家庭刷题服务...'

# 2. 停止 Web（仅结束命令行包含本安装目录 jar 路径的 java.exe）
$webFound = $false
try {
    $javaProcs = @(Get-CimInstance Win32_Process -Filter "Name='java.exe'" -ErrorAction Stop)
} catch {
    $javaProcs = @()
}
foreach ($p in $javaProcs) {
    $cl = [string]$p.CommandLine
    if (Test-CommandLineHasPath $cl $jar) {
        $webFound = $true
        $pidToStop = [int]$p.ProcessId
        try {
            Stop-Process -Id $pidToStop -Force -ErrorAction Stop
            Write-Info ("已停止 Web 服务（java.exe，PID " + $pidToStop + "）。")
        } catch {
            Write-Warn ("停止 java.exe（PID " + $pidToStop + "）失败：" + $_.Exception.Message)
        }
    }
}
if ($webPort -gt 0) {
    if (-not (Wait-PortClosed -Port $webPort -TimeoutSec 8)) {
        $l = Get-ListenerAny $webPort
        if ($l) {
            $ownerPid = [int]$l.OwningProcess
            $cl = Get-ProcessCommandLine $ownerPid
            if (-not (Test-CommandLineHasPath $cl $jar)) {
                Write-Warn ("端口 " + $webPort + " 仍被其他程序占用（PID " + $ownerPid + "），不是本项目服务，已跳过。")
            } else {
                Write-Warn ("Web 端口 " + $webPort + " 未能在超时内释放。")
            }
        }
    } elseif ($webFound) {
        Write-Info ("Web 端口 " + $webPort + " 已释放。")
    }
}
if (-not $webFound) {
    Write-Info 'Web 服务未在运行。'
}

# 3. 停止 MySQL（优先 mysqladmin 优雅关闭；超时仅强制结束命令行包含本安装目录 mysql-data 的 mysqld.exe）
$dbListener = $null
if ($mysqlPort -gt 0) { $dbListener = Get-ListenerAny $mysqlPort }

if ($dbListener) {
    $ownerPid = [int]$dbListener.OwningProcess
    $ownerCmd = Get-ProcessCommandLine $ownerPid
    $isOurs = (Test-CommandLineHasPath $ownerCmd $dataDir) -or (Test-CommandLineHasPath $ownerCmd $mysqlServer)
    if (-not $isOurs) {
        Write-Warn ("MySQL 端口 " + $mysqlPort + " 上运行的不是本项目数据库（PID " + $ownerPid + "），已跳过，不会停止它。")
    } else {
        $gracefulDone = $false
        if ((Test-Path -LiteralPath $mysqlAdmin -PathType Leaf) -and (Test-Path -LiteralPath $iniFile -PathType Leaf)) {
            try {
                $ErrorActionPreference = 'Continue'
                $adminOut = & $mysqlAdmin "--defaults-extra-file=$iniFile" "--port=$mysqlPort" '--protocol=TCP' shutdown 2>&1 | Out-String
                $adminCode = $LASTEXITCODE
                $ErrorActionPreference = 'Stop'
                if ($adminCode -eq 0) { $gracefulDone = $true }
            } catch {
                $ErrorActionPreference = 'Stop'
            }
        }
        if ($gracefulDone) {
            if (Wait-PortClosed -Port $mysqlPort -TimeoutSec 30) {
                Write-Info ("已优雅关闭 MySQL（端口 " + $mysqlPort + "）。")
            }
        }
        if (Get-ListenerAny $mysqlPort) {
            # 优雅关闭失败或超时：只精确结束属于本安装目录 mysql-data 的 mysqld.exe
            $forceStopped = $false
            try {
                $mysqlProcs = @(Get-CimInstance Win32_Process -Filter "Name='mysqld.exe'" -ErrorAction Stop)
            } catch {
                $mysqlProcs = @()
            }
            foreach ($p in $mysqlProcs) {
                if (Test-CommandLineHasPath ([string]$p.CommandLine) $dataDir) {
                    $pidToStop = [int]$p.ProcessId
                    try {
                        Stop-Process -Id $pidToStop -Force -ErrorAction Stop
                        $forceStopped = $true
                        Write-Info ("已强制结束本项目 MySQL 进程（mysqld.exe，PID " + $pidToStop + "）。")
                    } catch {
                        Write-Warn ("结束 mysqld.exe（PID " + $pidToStop + "）失败：" + $_.Exception.Message)
                    }
                }
            }
            if (Wait-PortClosed -Port $mysqlPort -TimeoutSec 10) {
                Write-Info ("MySQL 端口 " + $mysqlPort + " 已释放。")
            } else {
                Write-Warn ("MySQL 端口 " + $mysqlPort + " 仍被占用，请稍后重试或重启电脑。")
            }
        } elseif ($gracefulDone) {
            # 已优雅关闭并释放
        } else {
            Write-Info ("MySQL 已停止（端口 " + $mysqlPort + " 已释放）。")
        }
    }
} else {
    if ($mysqlPort -gt 0) { Write-Info ("MySQL 未在运行（端口 " + $mysqlPort + "）。") }
    else { Write-Info 'MySQL 端口未知（配置文件中缺少有效端口），未处理 MySQL。' }
}

Write-Info '停止流程完成。'
exit 0
