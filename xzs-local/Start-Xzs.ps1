# qingjuan 本地启动脚本（Windows PowerShell 5.1 兼容，不依赖 PowerShell 7 / Codex）
# 流程：首次初始化（初始化 MySQL 数据目录 -> 导入题库 -> 创建应用账号 -> 写配置）-> 启动 MySQL / Web
#       -> 放行 Windows 防火墙（仅专用网络 + TCP Web 端口）-> 打印本机 / Pad 访问地址并打开浏览器。
[CmdletBinding()]
param(
    [switch]$NoOpenBrowser,
    [switch]$NoPause,
    [switch]$SkipFirewall,
    [switch]$LoopbackOnly,
    [int]$MysqlStartPort = 0,
    [int]$WebStartPort = 0
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch {}

# 清除本进程标准句柄的可继承标记：后台服务（cmd/java/mysqld）通过 Process.Start 启动时会继承
# 所有可继承句柄，否则会把调用方（如自动化测试、管道）的 stdout 管道一直占住导致调用方等待不返回。
try {
    $nativeSig = @'
[DllImport("kernel32.dll", SetLastError = true)]
public static extern IntPtr GetStdHandle(int nStdHandle);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetHandleInformation(IntPtr hObject, int dwMask, int dwFlags);
'@
    $qjNative = Add-Type -MemberDefinition $nativeSig -Name 'StdHandleNative' -Namespace 'Qingjuan' -PassThru -ErrorAction Stop
    foreach ($stdId in -10, -11, -12) {
        $stdHandle = $qjNative::GetStdHandle($stdId)
        if ($stdHandle -ne [IntPtr]::Zero -and $stdHandle -ne [IntPtr](-1)) {
            [void]$qjNative::SetHandleInformation($stdHandle, 1, 0)
        }
    }
} catch {}

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition }
$root = [IO.Path]::GetFullPath($scriptDir)
$repo = [IO.Path]::GetFullPath((Join-Path $root '..'))

$mysqlHome = Join-Path $root 'mysql-8.4.13-winx64'
$mysqlBinDir = Join-Path $mysqlHome 'bin'
$mysqlServer = Join-Path $mysqlBinDir 'mysqld.exe'
$mysqlClient = Join-Path $mysqlBinDir 'mysql.exe'
$jar = Join-Path $repo 'xzs-mysql\docker\release\xzs-3.9.0.jar'
$schemaSql = Join-Path $repo 'xzs-mysql\sql\xzs-mysql.sql'
$seedSql = Join-Path $repo 'seed\xzs-seed.sql'
$dataDir = Join-Path $root 'mysql-data'
$logsDir = Join-Path $root 'logs'
$configFile = Join-Path $root 'application-local.properties'
$iniFile = Join-Path $root 'mysql-root.ini'
$jreJava = Join-Path $root 'jre\bin\java.exe'
$jreBinDir = Join-Path $root 'jre\bin'

# ---------------------------------------------------------------------------
# 通用辅助函数
# ---------------------------------------------------------------------------
function Write-Info([string]$Message) {
    Write-Host ("[青卷] " + $Message)
}

# 纵深防御：把包内 jre\bin 前置到当前进程 PATH（去重），
# 后端数据库工具在缺少系统 VC++ 运行库时也能借助包内运行库启动。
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

function Get-MySqlExitHint([int64]$ExitCode) {
    if ($ExitCode -eq -1073741515 -or $ExitCode -eq 3221225781) {
        return ("缺少 VC++ 运行库 DLL（退出码 " + $ExitCode + " / 0xC0000135）。请确认发布包已完整解压，且 xzs-local\mysql-8.4.13-winx64\bin 与 xzs-local\jre\bin 中的运行库文件完整。")
    }
    return ''
}

function Write-TextFileNoBom([string]$Path, [string]$Text) {
    $dir = Split-Path -Parent $Path
    if ($dir -and -not (Test-Path -LiteralPath $dir -PathType Leaf)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Get-ListenerAny([int]$Port) {
    # 不限制 LocalAddress：Web 绑定 0.0.0.0 时 127.0.0.1 过滤会漏检。
    try {
        $conn = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($conn) { return $conn }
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

function Test-PortFree([int]$Port) {
    if (Get-ListenerAny $Port) { return $false }
    $listener = $null
    try {
        # 只用本地回环做可绑定校验，禁止绑定 0.0.0.0，避免 powershell.exe 触发 Windows 防火墙拦截弹窗。
        $listener = New-Object -TypeName System.Net.Sockets.TcpListener -ArgumentList @([System.Net.IPAddress]::Loopback, $Port)
        $listener.Start()
        return $true
    } catch {
        return $false
    } finally {
        if ($listener) { try { $listener.Stop() } catch {} }
    }
}

function Find-FreePort([int]$StartPort, [int[]]$Exclude = @(), [int]$MaxTries = 60) {
    for ($i = 0; $i -lt $MaxTries; $i++) {
        $p = $StartPort + $i
        if ($p -gt 65535) { break }
        if ($Exclude -contains $p) { continue }
        if (Test-PortFree -Port $p) { return $p }
    }
    return 0
}

function Read-Properties([string]$Path) {
    $map = @{}
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $map }
    foreach ($line in [IO.File]::ReadAllLines($Path, [Text.Encoding]::UTF8)) {
        $t = $line.Trim()
        if ($t.Length -eq 0 -or $t.StartsWith('#') -or $t.StartsWith('!')) { continue }
        $idx = $t.IndexOf('=')
        if ($idx -lt 1) { continue }
        $key = $t.Substring(0, $idx).Trim()
        $val = $t.Substring($idx + 1).Trim()
        $map[$key] = $val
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

function Get-LogTail([string]$Path, [int]$Lines = 6) {
    try {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            $all = @(Get-Content -LiteralPath $Path -Tail $Lines -Encoding UTF8 -ErrorAction Stop)
            $text = ($all -join ' | ').Trim()
            if ($text.Length -gt 600) { $text = $text.Substring($text.Length - 600) }
            return $text
        }
    } catch {}
    return ''
}

function Get-LogHint([string]$Path, [int]$Lines = 6) {
    $tail = Get-LogTail $Path $Lines
    if ($tail) { return ("日志 " + $Path + " 末尾：" + $tail) }
    return ("请查看日志：" + $Path)
}

function New-RandomPassword {
    $bytes = New-Object byte[] 20
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    try {
        $rng.GetBytes($bytes)
    } finally {
        $rng.Dispose()
    }
    return ([BitConverter]::ToString($bytes) -replace '-', '')
}

function Resolve-Java {
    $candidates = New-Object System.Collections.Generic.List[string]
    $candidates.Add($jreJava)
    # QINGJUAN_JAVA 为主环境变量；兼容旧变量名 HOMEQUIZ_JAVA 作为回退。
    $javaEnv = $env:QINGJUAN_JAVA
    if (-not $javaEnv) { $javaEnv = $env:HOMEQUIZ_JAVA }
    if ($javaEnv) {
        if (Test-Path -LiteralPath $javaEnv -PathType Container) {
            $candidates.Add((Join-Path $javaEnv 'bin\java.exe'))
        } else {
            $candidates.Add($javaEnv)
        }
    }
    if ($env:JAVA_HOME) {
        $candidates.Add((Join-Path $env:JAVA_HOME 'bin\java.exe'))
    }
    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) {
            return [IO.Path]::GetFullPath($c)
        }
    }
    throw ("未找到 Java 运行环境（需要 Java 11）。已依次查找：`r`n  1. " + $jreJava + "`r`n  2. 环境变量 QINGJUAN_JAVA（兼容旧名 HOMEQUIZ_JAVA；java.exe 路径或 JDK/JRE 目录）`r`n  3. 环境变量 JAVA_HOME\bin\java.exe`r`n请确认发布包中的 jre 文件夹完整，或安装 Java 11 后设置 JAVA_HOME。")
}

# 用 ProcessStartInfo 启动脱离当前窗口的后台进程；stdout/stderr 由 cmd 重定向到文件，
# 这样本脚本退出后子进程仍能继续写日志（纯 ProcessStartInfo 管道重定向在父进程退出后会中断）。
function Start-DetachedCommand([string]$CommandLine, [hashtable]$Environment, [string]$WorkingDirectory) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $comspec = $env:ComSpec
    if (-not $comspec) { $comspec = 'cmd.exe' }
    $psi.FileName = $comspec
    $psi.Arguments = '/d /s /c "' + $CommandLine + '"'
    $psi.WorkingDirectory = $WorkingDirectory
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    # 重定向 cmd 自身的标准句柄，避免后台服务继承调用方（测试脚本 / 上层 cmd）的 stdout 管道导致调用方等待不返回。
    # 真正的 Java / mysqld 输出已由各自命令行里的 > / 2> 直接写入日志文件。
    $psi.RedirectStandardInput = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    if ($Environment) {
        foreach ($key in $Environment.Keys) {
            $psi.EnvironmentVariables.Add([string]$key, [string]$Environment[$key])
        }
    }
    $proc = [System.Diagnostics.Process]::Start($psi)
    if (-not $proc) { throw '创建后台进程失败。' }
    try { $proc.StandardInput.Close() } catch {}
    try { $proc.StandardOutput.Close() } catch {}
    try { $proc.StandardError.Close() } catch {}
    return $proc
}

function Start-MySqlProcess([int]$Port) {
    $outLog = Join-Path $logsDir 'mysql-stdout.log'
    $errLog = Join-Path $logsDir 'mysql-stderr.log'
    $line = '"{0}" --no-defaults --console --basedir="{1}" --datadir="{2}" --bind-address=127.0.0.1 --port={3} --mysqlx=0 > "{4}" 2> "{5}"' -f $mysqlServer, $mysqlHome, $dataDir, $Port, $outLog, $errLog
    return Start-DetachedCommand -CommandLine $line -Environment @{} -WorkingDirectory $root
}

function Stop-MySqlByDataDir([string]$TargetDataDir, $Process = $null) {
    $killed = New-Object System.Collections.Generic.List[int]
    $target = ''
    try { $target = [IO.Path]::GetFullPath($TargetDataDir) } catch { $target = $TargetDataDir }
    if (-not $target) { return @() }

    # 可选的启动器/包装进程（Start-MySqlProcess 返回的 cmd 进程）终止前不记入已停止列表
    $procObj = $null
    $wrapperPid = 0
    $wrapperAttempted = $false
    if ($Process) {
        $procObj = $Process
        try { $wrapperPid = [int]$procObj.Id } catch { $wrapperPid = 0 }
        if ($wrapperPid -gt 0) {
            try {
                $procObj.Refresh()
                if (-not $procObj.HasExited) {
                    $wrapperAttempted = $true
                    $taskkill = Join-Path $env:SystemRoot 'System32\taskkill.exe'
                    if (Test-Path -LiteralPath $taskkill -PathType Leaf) {
                        try { & $taskkill /PID ([string]$wrapperPid) /T /F 2>$null | Out-Null } catch {}
                    }
                    try {
                        $procObj.Refresh()
                        if (-not $procObj.HasExited) { Stop-Process -Id $wrapperPid -Force -ErrorAction SilentlyContinue }
                    } catch {}
                }
            } catch {
                $wrapperAttempted = $true
                try { Stop-Process -Id $wrapperPid -Force -ErrorAction SilentlyContinue } catch {}
            }
        }
    }

    # 不依赖端口监听：按命令行中的目标 dataDir 找全所有 mysqld.exe（含尚未监听端口的进程）
    # 每轮仅查询一次 Win32_Process；PID 在下一轮确认已消失后才计入已停止列表。
    $deadline = (Get-Date).AddSeconds(5)
    $pendingMysql = @{}
    $lastMatchedPids = @()
    $lastQueryOk = $false
    while ($true) {
        $matched = @()
        $queryOk = $true
        try {
            $all = @(Get-CimInstance Win32_Process -Filter "Name='mysqld.exe'" -ErrorAction Stop)
            foreach ($p in $all) {
                $cl = [string]$p.CommandLine
                if ($cl -and (Test-CommandLineHasPath $cl $target)) { $matched += $p }
            }
        } catch { $queryOk = $false }

        if ($queryOk) {
            $matchedPids = @($matched | ForEach-Object { [int]$_.ProcessId })
            foreach ($pendingPid in @($pendingMysql.Keys)) {
                if ($matchedPids -notcontains [int]$pendingPid) {
                    if (-not $killed.Contains([int]$pendingPid)) { $killed.Add([int]$pendingPid) | Out-Null }
                    $pendingMysql.Remove($pendingPid)
                }
            }
            foreach ($mp in $matched) {
                $mpid = [int]$mp.ProcessId
                $pendingMysql[$mpid] = $true
                try { Stop-Process -Id $mpid -Force -ErrorAction Stop } catch {}
            }
            $lastMatchedPids = $matchedPids
        } else {
            $lastMatchedPids = @()
        }
        $lastQueryOk = $queryOk

        $wrapperStillAlive = $false
        if ($wrapperAttempted -and $wrapperPid -gt 0 -and (-not $killed.Contains($wrapperPid))) {
            try {
                $procObj.Refresh()
                if ($procObj.HasExited) { $killed.Add($wrapperPid) | Out-Null }
                else { $wrapperStillAlive = $true }
            } catch { $wrapperStillAlive = $true }
        }

        if ($queryOk -and $matched.Count -eq 0 -and (-not $wrapperStillAlive)) {
            return $killed.ToArray()
        }
        if ((Get-Date) -ge $deadline) { break }
        Start-Sleep -Milliseconds 200
    }

    $remaining = New-Object System.Collections.Generic.List[int]
    if ($lastQueryOk) {
        foreach ($rp in $lastMatchedPids) {
            if (-not $remaining.Contains([int]$rp)) { $remaining.Add([int]$rp) | Out-Null }
        }
    }
    if ($wrapperStillAlive -and $wrapperPid -gt 0 -and (-not $remaining.Contains($wrapperPid))) {
        $remaining.Add($wrapperPid) | Out-Null
    }
    if ($remaining.Count -gt 0) {
        throw ("停止 MySQL 超时：以下进程在 5 秒内未退出（PID " + ($remaining -join ', ') + "），可能仍占用数据目录 " + $target + "。请手动结束残留进程或重启电脑后重试。")
    }
    if (-not $lastQueryOk) {
        throw ("停止 MySQL 超时：无法确认是否仍有 mysqld.exe 占用数据目录 " + $target + "（进程查询失败）。请手动检查并结束残留的 mysqld.exe 后重试。")
    }
    throw ("停止 MySQL 超时：数据目录 " + $target + " 上的 mysqld.exe 未能确认退出。请手动检查并结束残留进程后重试。")
}

function Wait-MySqlListener([int]$Port, $Process, [int]$TimeoutSec = 180) {
    $errLog = Join-Path $logsDir 'mysql-stderr.log'
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $l = Get-ListenerAny $Port
        if ($l) {
            $ownerPid = [int]$l.OwningProcess
            $cl = Get-ProcessCommandLine $ownerPid
            if ((Test-CommandLineHasPath $cl $dataDir) -or (Test-CommandLineHasPath $cl $mysqlServer)) { return }
            if ($Process -and $Process.HasExited) {
                throw ("MySQL 启动失败（退出码 " + $Process.ExitCode + "）。" + (Get-MySqlExitHint ([int]$Process.ExitCode)) + (Get-LogHint $errLog))
            }
            throw ("MySQL 端口 " + $Port + " 已被其他程序占用（PID " + $ownerPid + "）。请关闭占用该端口的程序后重试。")
        }
        if ($Process -and $Process.HasExited) {
            throw ("MySQL 启动失败（退出码 " + $Process.ExitCode + "）。" + (Get-MySqlExitHint ([int]$Process.ExitCode)) + (Get-LogHint $errLog))
        }
        Start-Sleep -Milliseconds 500
    }
    throw ("MySQL 在 " + $TimeoutSec + " 秒内未开始监听端口 " + $Port + "。" + (Get-LogHint $errLog))
}

function Start-WebProcess([hashtable]$Settings, [string]$Java, [switch]$LoopbackOnly) {
    $outLog = Join-Path $logsDir 'web-out.log'
    $errLog = Join-Path $logsDir 'web-err.log'
    $envVars = @{
        'SPRING_DATASOURCE_URL'      = [string]$Settings['spring.datasource.url']
        'SPRING_DATASOURCE_USERNAME' = [string]$Settings['spring.datasource.username']
        'SPRING_DATASOURCE_PASSWORD' = [string]$Settings['spring.datasource.password']
        'LOGGING_PATH'               = [string]$Settings['logging.path']
        'SERVER_ADDRESS'             = [string]$Settings['server.address']
        'SERVER_PORT'                = [string]$Settings['server.port']
    }
    # -LoopbackOnly：用命令行参数将 server.address 覆盖为 127.0.0.1，仅监听本机回环，不触发 Windows 防火墙入站弹窗；
    # 未传该开关时保持配置文件中的 server.address=0.0.0.0，保证局域网 Pad 正常访问。
    $addressArg = ''
    if ($LoopbackOnly) { $addressArg = ' --server.address=127.0.0.1' }
    $line = '"{0}" -Duser.timezone=Asia/Shanghai -Dfile.encoding=UTF-8 -Djava.net.preferIPv4Stack=true -jar "{1}" --spring.profiles.active=prod{2} > "{3}" 2> "{4}"' -f $Java, $jar, $addressArg, $outLog, $errLog
    return Start-DetachedCommand -CommandLine $line -Environment $envVars -WorkingDirectory $repo
}

function Test-HttpReady([int]$Port) {
    $resp = $null
    try {
        $req = [System.Net.HttpWebRequest]::Create(("http://127.0.0.1:" + $Port + "/student/index.html"))
        $req.Proxy = $null
        $req.Timeout = 3000
        $req.ReadWriteTimeout = 3000
        $req.AllowAutoRedirect = $false
        $resp = $req.GetResponse()
        $code = [int]$resp.StatusCode
        return ($code -gt 0)
    } catch [System.Net.WebException] {
        if ($_.Exception.Response) {
            try {
                $code = [int]$_.Exception.Response.StatusCode
                return ($code -gt 0)
            } catch {}
        }
        return $false
    } catch {
        return $false
    } finally {
        if ($resp) { try { $resp.Close() } catch {} }
    }
}

function Wait-WebReady([int]$Port, $Process, [int]$TimeoutSec = 120) {
    $errLog = Join-Path $logsDir 'web-err.log'
    $deadline = (Get-Date).AddSeconds($TimeoutSec)
    while ((Get-Date) -lt $deadline) {
        $l = Get-ListenerAny $Port
        if ($l) {
            $ownerPid = [int]$l.OwningProcess
            $cl = Get-ProcessCommandLine $ownerPid
            if ($ownerPid -gt 0 -and -not (Test-CommandLineHasPath $cl $jar)) {
                throw ("Web 端口 " + $Port + " 已被其他程序占用（PID " + $ownerPid + "），不是本项目的服务。请关闭占用该端口的程序，或删除 application-local.properties 后重新初始化。")
            }
            if (Test-HttpReady $Port) { return }
        } elseif ($Process -and $Process.HasExited) {
            throw ("Web 服务启动失败（进程已退出，退出码 " + $Process.ExitCode + "）。" + (Get-LogHint $errLog))
        }
        Start-Sleep -Milliseconds 700
    }
    throw ("Web 服务在 " + $TimeoutSec + " 秒内未就绪（端口 " + $Port + " 没有返回正常响应）。" + (Get-LogHint $errLog))
}

function Get-LanIPv4 {
    $list = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($nic in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
            if ($nic.OperationalStatus -ne [System.Net.NetworkInformation.OperationalStatus]::Up) { continue }
            if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Loopback) { continue }
            if ($nic.NetworkInterfaceType -eq [System.Net.NetworkInformation.NetworkInterfaceType]::Tunnel) { continue }
            $props = $nic.GetIPProperties()
            $hasGateway = $false
            foreach ($gw in $props.GatewayAddresses) {
                if ($gw.Address -and $gw.Address.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and $gw.Address.ToString() -ne '0.0.0.0') {
                    $hasGateway = $true
                }
            }
            if (-not $hasGateway) { continue }
            foreach ($ua in $props.UnicastAddresses) {
                if ($ua.Address.AddressFamily -ne [System.Net.Sockets.AddressFamily]::InterNetwork) { continue }
                $ip = $ua.Address.ToString()
                if ($ip -like '127.*' -or $ip -like '169.254.*') { continue }
                $list.Add([pscustomobject]@{
                    Name = $nic.Name
                    Type = [string]$nic.NetworkInterfaceType
                    IP = $ip
                })
            }
        }
    } catch {}
    return $list
}

function Test-FirewallReady([int]$Port, [string]$JavaPath = '') {
    $javaFull = ''
    if ($JavaPath) {
        try {
            if (Test-Path -LiteralPath $JavaPath -PathType Leaf) { $javaFull = [IO.Path]::GetFullPath($JavaPath) }
        } catch {}
    }
    try {
        $rules = @(Get-NetFirewallRule -DisplayName ("qingjuan Web " + $Port) -ErrorAction SilentlyContinue)
        foreach ($r in $rules) {
            if ([string]$r.Direction -ne 'Inbound') { continue }
            if ([string]$r.Action -ne 'Allow') { continue }
            if ([string]$r.Enabled -ne 'True') { continue }
            $profOk = $false
            try {
                if ((([int]$r.Profile) -band 2) -ne 0) { $profOk = $true }
            } catch {}
            if (-not $profOk -and ([string]$r.Profile -match 'Private')) { $profOk = $true }
            if (-not $profOk) { continue }
            $pf = $r | Get-NetFirewallPortFilter -ErrorAction SilentlyContinue
            if (-not $pf) { continue }
            if ([string]$pf.Protocol -ne 'TCP') { continue }
            $ports = @($pf.LocalPort | ForEach-Object { [string]$_ })
            if ($ports -notcontains [string]$Port) { continue }
            if ($javaFull) {
                $af = $r | Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue
                if (-not $af) { continue }
                $prog = [string]$af.Program
                if ([string]::IsNullOrEmpty($prog)) { continue }
                try { $progNorm = [IO.Path]::GetFullPath($prog) } catch { $progNorm = $prog }
                if (-not $progNorm.Equals($javaFull, [StringComparison]::OrdinalIgnoreCase)) { continue }
            }
            return $true
        }
    } catch {}
    return $false
}

function Test-HasPublicProfile {
    try {
        foreach ($p in @(Get-NetConnectionProfile -ErrorAction Stop)) {
            if ([string]$p.NetworkCategory -eq 'Public') { return $true }
        }
    } catch {}
    return $false
}

function Invoke-FirewallEnsure([int]$Port, [string]$JavaPath = '') {
    $ruleReady = Test-FirewallReady $Port $JavaPath
    $publicProfile = Test-HasPublicProfile
    if ($ruleReady -and -not $publicProfile) {
        return @{ State = 'ready'; Detail = '' }
    }
    $ensureScript = Join-Path $root 'Ensure-Network.ps1'
    if (-not (Test-Path -LiteralPath $ensureScript -PathType Leaf)) {
        return @{ State = 'failed'; Detail = ('缺少脚本 ' + $ensureScript) }
    }
    $resultFile = Join-Path $logsDir 'network-result.txt'
    if (Test-Path -LiteralPath $resultFile) { Remove-Item -LiteralPath $resultFile -Force -ErrorAction SilentlyContinue }
    if ($JavaPath) {
        $argLine = '-NoLogo -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -WebPort {1} -JavaPath "{2}" -ResultFile "{3}"' -f $ensureScript, $Port, $JavaPath, $resultFile
    } else {
        $argLine = '-NoLogo -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "{0}" -WebPort {1} -ResultFile "{2}"' -f $ensureScript, $Port, $resultFile
    }
    $launchError = ''
    try {
        $p = Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList $argLine -Wait -PassThru -ErrorAction Stop
        if ($p.ExitCode -ne 0) { $launchError = ("管理员配置脚本退出码 " + $p.ExitCode) }
    } catch {
        $launchError = $_.Exception.Message
    }
    $res = @{}
    if (Test-Path -LiteralPath $resultFile -PathType Leaf) {
        try {
            foreach ($line in [IO.File]::ReadAllLines($resultFile, [Text.Encoding]::UTF8)) {
                $idx = $line.IndexOf('=')
                if ($idx -gt 0) { $res[$line.Substring(0, $idx).Trim()] = $line.Substring($idx + 1).Trim() }
            }
        } catch {}
    }
    $ruleReadyNow = Test-FirewallReady $Port $JavaPath
    $publicNow = Test-HasPublicProfile
    $status = [string]$res['STATUS']
    $detail = ''
    if ($res['ERROR']) { $detail = [string]$res['ERROR'] }
    elseif ($res['MESSAGE']) { $detail = [string]$res['MESSAGE'] }
    elseif ($launchError) { $detail = $launchError }
    if ((($status -eq 'OK' -or $ruleReadyNow) -and (-not $publicNow) -and ($status -ne 'PARTIAL'))) {
        return @{ State = 'configured'; Detail = [string]$res['MESSAGE'] }
    }
    if ($ruleReadyNow -and ($publicNow -or $status -eq 'PARTIAL')) {
        if (-not $detail) {
            $detail = '防火墙规则已就绪，但检测到当前网络仍为公用网络，未能自动切换为专用网络。请手动将 Wi-Fi 设为"专用网络"。'
        }
        return @{ State = 'partial'; Detail = $detail }
    }
    if (-not $detail) {
        if ($launchError) { $detail = $launchError }
        else { $detail = '未能自动配置 Windows 防火墙，且未能确认规则已就绪。' }
    }
    return @{ State = 'failed'; Detail = $detail }
}

function Show-FirewallResult([hashtable]$Result, [int]$Port) {
    if ($Result.State -eq 'configured') {
        Write-Info ("已自动配置 Windows 防火墙：放行 TCP " + $Port + "（仅专用网络）。")
    } elseif ($Result.State -eq 'ready') {
        Write-Info ("Windows 防火墙已放行 TCP " + $Port + "（仅专用网络）。")
    } elseif ($Result.State -eq 'partial') {
        Write-Host ''
        Write-Host '[提示] 防火墙规则已就绪，但当前网络仍为公用网络（可能取消了管理员授权或自动切换失败），Pad 可能无法访问。' -ForegroundColor Yellow
        Write-Host '       请手动将 Wi-Fi 设为"专用网络"：' -ForegroundColor Yellow
        Write-Host '       1) 打开 设置 -> 网络和 Internet -> Wi-Fi -> 当前网络属性（或"管理已知网络"中的当前网络）。' -ForegroundColor Yellow
        Write-Host '       2) 将"网络配置文件类型"改为"专用网络"。' -ForegroundColor Yellow
        Write-Host '       3) 返回启动窗口，用窗口显示的 Pad 地址重试；如仍无法访问，再参考防火墙手动放行指引。' -ForegroundColor Yellow
        if ($Result.Detail) {
            Write-Host ('       详情：' + $Result.Detail) -ForegroundColor Yellow
        }
    } else {
        Write-Host ''
        Write-Host '[提示] 未能自动配置 Windows 防火墙（可能取消了管理员授权，或系统策略限制）。' -ForegroundColor Yellow
        Write-Host '       如果 Pad 打不开页面，请按以下任一方式处理：' -ForegroundColor Yellow
        Write-Host ('       a) 重新双击启动，并在弹出用户账户控制/防火墙提示时选择"是"，勾选"专用网络"后允许访问；') -ForegroundColor Yellow
        Write-Host ('       b) 在 Windows 安全中心 -> 防火墙和网络保护 -> 允许应用通过防火墙，放行 TCP 端口 ' + $Port + '（仅专用网络）；') -ForegroundColor Yellow
        Write-Host '       c) 在 设置 -> 网络和 Internet -> Wi-Fi -> 当前网络，将网络配置文件改为"专用网络"。' -ForegroundColor Yellow
        Write-Host ('       （只需放行 TCP ' + $Port + '，不要开放 3308 等数据库端口。）') -ForegroundColor Yellow
        if ($Result.Detail) {
            Write-Host ('       详情：' + $Result.Detail) -ForegroundColor DarkYellow
        }
    }
}

function Show-Addresses([int]$Port, [switch]$LoopbackOnly) {
    Write-Host ''
    Write-Host '============================================================'
    Write-Host ' 青卷服务已就绪！'
    Write-Host '------------------------------------------------------------'
    Write-Host ' 本机（这台笔记本）浏览器打开：'
    Write-Host ("   学生端: http://127.0.0.1:{0}/student/index.html" -f $Port)
    Write-Host ("   管理端: http://127.0.0.1:{0}/admin/index.html" -f $Port)
    Write-Host ''
    $ips = @(Get-LanIPv4)
    if ($LoopbackOnly) {
        Write-Host ' 当前为仅本机回环模式（127.0.0.1），仅本机可访问，不向局域网 / Pad 开放。'
    } elseif ($ips.Count -gt 0) {
        Write-Host ' Pad（Pad 与这台笔记本连接同一个 Wi-Fi）浏览器打开学生端：'
        foreach ($ip in $ips) {
            if ([string]$ip.Type -eq 'Wireless80211') { $tag = '（Wi-Fi）' } else { $tag = ('（' + $ip.Name + '）') }
            Write-Host ("   http://{0}:{1}/student/index.html  {2}" -f $ip.IP, $Port, $tag)
        }
        if ($ips.Count -gt 1) {
            Write-Host '   提示：这台笔记本有多块网卡（多个地址），请使用标有（Wi-Fi）的那个地址。'
        }
    } else {
        Write-Host ' 未检测到可用的局域网地址：请确认这台笔记本已连接家庭 Wi-Fi 并已获取到 192.168.x.x 之类的地址。'
    }
    Write-Host ''
    Write-Host ' 使用提示：'
    Write-Host '   1. Pad 与这台笔记本必须连接同一个 Wi-Fi。'
    Write-Host '   2. Pad 浏览器地址以 http:// 开头（不要用 https），地址末尾不要加 /。'
    Write-Host '   3. 本窗口可以关闭，服务会在后台继续运行。'
    Write-Host '   4. 停止服务：双击"停止青卷.cmd"；备份数据：双击"备份数据.cmd"。'
    Write-Host '============================================================'
    Write-Host ''
}

# ---------------------------------------------------------------------------
# 主流程
# ---------------------------------------------------------------------------
$exitCode = 0
$installed = Test-Path -LiteralPath $configFile -PathType Leaf
$initCompleted = $installed
$iniExistedBefore = Test-Path -LiteralPath $iniFile -PathType Leaf
$mysqlStartedByUs = $false
$mysqlProc = $null
$dataDirExistedBefore = Test-Path -LiteralPath $dataDir
$dataDirWasEmptyBefore = $false
if ($dataDirExistedBefore) {
    try {
        if (Test-Path -LiteralPath $dataDir -PathType Container) {
            $dataDirWasEmptyBefore = (@(Get-ChildItem -LiteralPath $dataDir -Force -ErrorAction Stop).Count -eq 0)
        }
    } catch { $dataDirWasEmptyBefore = $false }
}
$mysqlPort = 0
$webPort = 0

try {
    New-Item -ItemType Directory -Path $logsDir -Force | Out-Null

    if (-not $installed) {
        # ================= 首次初始化 =================
        Write-Info '检测到首次启动，正在准备本地数据库（只需一次，请耐心等待 1~2 分钟）...'

        $java = Resolve-Java
        foreach ($dep in @($mysqlServer, $mysqlClient, $java, $jar)) {
            if (-not (Test-Path -LiteralPath $dep -PathType Leaf)) {
                throw ("缺少必需文件：" + $dep + "。请确认发布包已完整解压（不要在压缩包内直接运行）。")
            }
        }
        $sqlSource = $null
        if (Test-Path -LiteralPath $seedSql -PathType Leaf) { $sqlSource = $seedSql }
        elseif (Test-Path -LiteralPath $schemaSql -PathType Leaf) { $sqlSource = $schemaSql }
        if (-not $sqlSource) {
            throw ("缺少初始化数据库文件：既没有 " + $seedSql + "，也没有 " + $schemaSql + "。请确认发布包完整。")
        }

        if (Test-Path -LiteralPath $dataDir) {
            $hasData = $true
            try {
                $hasData = (@(Get-ChildItem -LiteralPath $dataDir -Force -ErrorAction Stop).Count -gt 0)
            } catch { $hasData = $true }
            if ($hasData) {
                throw ("检测到 mysql-data 目录已有数据，但缺少配置文件 application-local.properties。为避免覆盖已有数据，本次启动已停止。如果这是上次初始化失败的残留，请先删除（或改名）文件夹 " + $dataDir + " 后重新双击启动。")
            }
        }

        $dbEnvPort = 0
        foreach ($cand in @($env:QINGJUAN_MYSQL_PORT, $env:HOMEQUIZ_MYSQL_PORT)) {
            if ($cand -match '^\d+$' -and [int]$cand -gt 0) { $dbEnvPort = [int]$cand; break }
        }
        $webEnvPort = 0
        foreach ($cand in @($env:QINGJUAN_WEB_PORT, $env:HOMEQUIZ_WEB_PORT)) {
            if ($cand -match '^\d+$' -and [int]$cand -gt 0) { $webEnvPort = [int]$cand; break }
        }
        $dbProbeStart = 3308
        if ($MysqlStartPort -gt 0) { $dbProbeStart = $MysqlStartPort }
        elseif ($dbEnvPort -gt 0) { $dbProbeStart = $dbEnvPort }
        $webProbeStart = 8000
        if ($WebStartPort -gt 0) { $webProbeStart = $WebStartPort }
        elseif ($webEnvPort -gt 0) { $webProbeStart = $webEnvPort }
        if ($dbProbeStart -lt 1024 -or $dbProbeStart -gt 65535) { $dbProbeStart = 3308 }
        if ($webProbeStart -lt 1024 -or $webProbeStart -gt 65535) { $webProbeStart = 8000 }

        if ($webProbeStart -eq $dbProbeStart) { $webProbeStart = $dbProbeStart + 1 }
        $mysqlPort = Find-FreePort -StartPort $dbProbeStart -Exclude @()
        if ($mysqlPort -le 0) { throw ("无法在端口 " + $dbProbeStart + " 附近找到空闲的 MySQL 端口。") }
        $webPort = Find-FreePort -StartPort $webProbeStart -Exclude @($mysqlPort)
        if ($webPort -le 0) { throw ("无法在端口 " + $webProbeStart + " 附近找到空闲的 Web 端口。") }
        if ($mysqlPort -ne $dbProbeStart) { Write-Info ("端口 " + $dbProbeStart + " 已被占用，MySQL 自动改用空闲端口 " + $mysqlPort + "。") }
        if ($webPort -ne $webProbeStart) { Write-Info ("端口 " + $webProbeStart + " 已被占用，Web 自动改用空闲端口 " + $webPort + "。") }
        if ($webPort -eq $mysqlPort) { throw ("Web 端口与 MySQL 端口冲突（" + $webPort + "），请释放端口后重试。") }

        # 1. 初始化 MySQL 数据目录
        Write-Info ("正在初始化 MySQL 数据目录（端口 " + $mysqlPort + "）...")
        $initErrLog = Join-Path $logsDir 'mysql-init.log'
        $initOutLog = Join-Path $logsDir 'mysql-init-out.log'
        $initArgs = '--no-defaults --initialize-insecure --console --basedir="{0}" --datadir="{1}"' -f $mysqlHome, $dataDir
        $initProc = Start-Process -FilePath $mysqlServer -ArgumentList $initArgs -WorkingDirectory $root -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput $initOutLog -RedirectStandardError $initErrLog
        if ($initProc.ExitCode -ne 0) {
            throw ("MySQL 数据目录初始化失败（退出码 " + $initProc.ExitCode + "）。" + (Get-MySqlExitHint ([int]$initProc.ExitCode)) + (Get-LogHint -Path $initErrLog -Lines 10))
        }

        # 2. 启动 MySQL（root 无密码状态）
        Write-Info '正在启动 MySQL 并导入题库数据（首次导入可能需要 1 分钟左右）...'
        $mysqlProc = Start-MySqlProcess -Port $mysqlPort
        $mysqlStartedByUs = $true
        Write-Info '正在等待 MySQL 完成首次初始化（电脑刚开机或被安全软件扫描时可能较慢，最长等待约 3 分钟，请耐心等待，不要关闭窗口）...'
        Wait-MySqlListener -Port $mysqlPort -Process $mysqlProc

        # 3. 导入题库（优先 seed\xzs-seed.sql，其次 xzs-mysql\sql\xzs-mysql.sql）
        $importOutLog = Join-Path $logsDir 'mysql-import-out.log'
        $importErrLog = Join-Path $logsDir 'mysql-import-err.log'
        $importArgs = '--no-defaults --host=127.0.0.1 --port={0} --user=root --protocol=TCP --default-character-set=utf8mb4' -f $mysqlPort
        $importProc = Start-Process -FilePath $mysqlClient -ArgumentList $importArgs -WorkingDirectory $root -WindowStyle Hidden -Wait -PassThru -RedirectStandardInput $sqlSource -RedirectStandardOutput $importOutLog -RedirectStandardError $importErrLog
        if ($importProc.ExitCode -ne 0) {
            throw ("题库数据导入失败（mysql 退出码 " + $importProc.ExitCode + "，数据文件 " + $sqlSource + "）。" + (Get-MySqlExitHint ([int]$importProc.ExitCode)) + (Get-LogHint -Path $importErrLog -Lines 10))
        }

        # 校验导入结果：t_question 表必须存在
        $verifyOutLog = Join-Path $logsDir 'mysql-verify-out.log'
        $verifyErrLog = Join-Path $logsDir 'mysql-verify-err.log'
        $checkSql = "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='xzs' AND table_name='t_question'; SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='xzs';"
        $verifyArgs = '--no-defaults --host=127.0.0.1 --port={0} --user=root --protocol=TCP --default-character-set=utf8mb4 --database=xzs --batch --skip-column-names --execute="{1}"' -f $mysqlPort, $checkSql
        $verifyProc = Start-Process -FilePath $mysqlClient -ArgumentList $verifyArgs -WorkingDirectory $root -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput $verifyOutLog -RedirectStandardError $verifyErrLog
        if ($verifyProc.ExitCode -ne 0) {
            throw ("校验数据库导入结果失败（mysql 退出码 " + $verifyProc.ExitCode + "）。" + (Get-MySqlExitHint ([int]$verifyProc.ExitCode)) + (Get-LogHint -Path $verifyErrLog -Lines 8))
        }
        $vLines = @([IO.File]::ReadAllLines($verifyOutLog, [Text.Encoding]::UTF8) | Where-Object { $_.Trim().Length -gt 0 })
        $hasQuestionTable = $false
        $tableCount = 0
        if ($vLines.Count -ge 2) {
            $hasQuestionTable = ($vLines[0].Trim() -eq '1')
            try { $tableCount = [int]$vLines[1].Trim() } catch { $tableCount = 0 }
        }
        if (-not $hasQuestionTable -or $tableCount -lt 1) {
            throw ("题库数据导入后未找到核心表 t_question（当前表数量：" + $tableCount + "）。请检查数据文件 " + $sqlSource + " 是否完整，或删除 mysql-data 后重试。")
        }
        Write-Info ("题库数据导入完成（共 " + $tableCount + " 张表，来源：" + $sqlSource + "）。")

        # 4. 创建应用账号（随机密码 + 最小权限）并设置 root 随机密码
        $rootPassword = New-RandomPassword
        $appPassword = New-RandomPassword
        $userSql = "CREATE USER 'xzs_app'@'127.0.0.1' IDENTIFIED BY '$appPassword'; GRANT SELECT, INSERT, UPDATE, DELETE ON xzs.* TO 'xzs_app'@'127.0.0.1'; ALTER USER 'root'@'localhost' IDENTIFIED BY '$rootPassword'; FLUSH PRIVILEGES;"
        $userOutLog = Join-Path $logsDir 'mysql-user-out.log'
        $userErrLog = Join-Path $logsDir 'mysql-user-err.log'
        $userArgs = '--no-defaults --host=127.0.0.1 --port={0} --user=root --protocol=TCP --default-character-set=utf8mb4 --execute="{1}"' -f $mysqlPort, $userSql
        $userProc = Start-Process -FilePath $mysqlClient -ArgumentList $userArgs -WorkingDirectory $root -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput $userOutLog -RedirectStandardError $userErrLog
        if ($userProc.ExitCode -ne 0) {
            throw ("创建数据库账号或设置密码失败（mysql 退出码 " + $userProc.ExitCode + "）。" + (Get-MySqlExitHint ([int]$userProc.ExitCode)) + (Get-LogHint -Path $userErrLog -Lines 8))
        }

        # 5. 写入配置（无 BOM UTF-8）
        $iniText = "[client]`r`nhost=127.0.0.1`r`nport=" + $mysqlPort + "`r`nuser=root`r`npassword=" + $rootPassword + "`r`n"
        Write-TextFileNoBom -Path $iniFile -Text $iniText

        $logsPosix = $logsDir.Replace('\', '/')
        $urlLine = "spring.datasource.url=jdbc:mysql://127.0.0.1:" + $mysqlPort + "/xzs?useSSL=false&useUnicode=true&serverTimezone=Asia/Shanghai&characterEncoding=UTF-8&allowPublicKeyRetrieval=true"
        $configLines = @(
            $urlLine,
            'spring.datasource.username=xzs_app',
            ("spring.datasource.password=" + $appPassword),
            ("logging.path=" + $logsPosix),
            'server.address=0.0.0.0',
            ("server.port=" + $webPort)
        )
        $configText = $configLines -join "`r`n"
        Write-TextFileNoBom -Path $configFile -Text ($configText + "`r`n")
        $initCompleted = $true
        Write-Info ("已生成配置文件（MySQL 端口 " + $mysqlPort + "，Web 端口 " + $webPort + "）。")

        # 先配置防火墙（含 java.exe 程序规则），再启动 Web，避免先弹 OpenJDK 授权框。
        if (-not $SkipFirewall -and -not $LoopbackOnly) {
            $fw = Invoke-FirewallEnsure -Port $webPort -JavaPath $java
            Show-FirewallResult -Result $fw -Port $webPort
        }

        $settings = Read-Properties $configFile
        Write-Info '正在启动学之思 Web 服务...'
        $webProc = Start-WebProcess -Settings $settings -Java $java -LoopbackOnly:$LoopbackOnly
        Wait-WebReady -Port $webPort -Process $webProc
        Write-Info ("学之思 Web 服务已启动（端口 " + $webPort + "）。")
    }
    else {
        # ================= 已初始化：读取配置后启动 / 幂等检查 =================
        $settings = Read-Properties $configFile
        $webPort = ConvertTo-Port ([string]$settings['server.port'])
        $mysqlPort = Get-PortFromIni $iniFile
        if ($mysqlPort -le 0) { $mysqlPort = Get-MySqlPortFromSettings $settings }
        if ($webPort -le 0 -or $mysqlPort -le 0) {
            throw ("配置文件 " + $configFile + " 中缺少有效的 server.port 或数据库端口，无法继续启动。请检查该文件与 " + $iniFile + "，或恢复备份后重试。")
        }

        $java = Resolve-Java
        foreach ($dep in @($mysqlServer, $mysqlClient, $java, $jar)) {
            if (-not (Test-Path -LiteralPath $dep -PathType Leaf)) {
                throw ("缺少必需文件：" + $dep + "。请确认发布包已完整解压。")
            }
        }

        # MySQL：已在运行则校验归属，未运行则启动
        $dbListener = Get-ListenerAny $mysqlPort
        if ($dbListener) {
            $ownerPid = [int]$dbListener.OwningProcess
            $cl = Get-ProcessCommandLine $ownerPid
            if (-not ((Test-CommandLineHasPath $cl $dataDir) -or (Test-CommandLineHasPath $cl $mysqlServer))) {
                throw ("MySQL 端口 " + $mysqlPort + " 已被其他程序占用（PID " + $ownerPid + "），不是本项目的数据库。请关闭占用该端口的程序后重试。")
            }
            Write-Info ("MySQL 已在运行（端口 " + $mysqlPort + "）。")
        } else {
            Write-Info ("正在启动 MySQL（端口 " + $mysqlPort + "）...")
            $mysqlProc = Start-MySqlProcess -Port $mysqlPort
            $mysqlStartedByUs = $true
            Wait-MySqlListener -Port $mysqlPort -Process $mysqlProc
            Write-Info ("MySQL 已启动（端口 " + $mysqlPort + "）。")
        }

        # 先配置防火墙（含 java.exe 程序规则），再检查/启动 Web，避免先弹 OpenJDK 授权框。
        if (-not $SkipFirewall -and -not $LoopbackOnly) {
            $fw = Invoke-FirewallEnsure -Port $webPort -JavaPath $java
            Show-FirewallResult -Result $fw -Port $webPort
        }

        # Web：已在运行则校验归属，未运行则启动
        $webListener = Get-ListenerAny $webPort
        if ($webListener) {
            $ownerPid = [int]$webListener.OwningProcess
            $cl = Get-ProcessCommandLine $ownerPid
            if (-not (Test-CommandLineHasPath $cl $jar)) {
                throw ("Web 端口 " + $webPort + " 已被其他程序占用（PID " + $ownerPid + "），不是本项目的服务。请关闭占用该端口的程序，或删除 application-local.properties 后重新初始化。")
            }
            if (-not (Test-HttpReady $webPort)) { Wait-WebReady -Port $webPort -Process $null }
            Write-Info ("学之思 Web 服务已在运行（端口 " + $webPort + "），无需重复启动。")
        } else {
            Write-Info '正在启动学之思 Web 服务...'
            $webProc = Start-WebProcess -Settings $settings -Java $java -LoopbackOnly:$LoopbackOnly
            Wait-WebReady -Port $webPort -Process $webProc
            Write-Info ("学之思 Web 服务已启动（端口 " + $webPort + "）。")
        }
    }

    # ================= 打印地址并打开浏览器 =================
    Show-Addresses -Port $webPort -LoopbackOnly:$LoopbackOnly
    if (-not $NoOpenBrowser) {
        try { Start-Process ("http://127.0.0.1:" + $webPort + "/student/index.html") } catch {}
    }
}
catch {
    $errMsg = $_.Exception.Message
    # 首次初始化中途失败：不依赖端口监听，按 dataDir 杀干净所有 mysqld.exe 并清理本次生成的半成品，
    # 避免尚未监听端口的 mysqld 锁住数据文件或残留 mysql-data 阻塞下次双击启动。
    $dataDirCreatedByUs = (-not $dataDirExistedBefore) -and (Test-Path -LiteralPath $dataDir)
    if ((-not $initCompleted) -and ($mysqlStartedByUs -or $dataDirCreatedByUs -or $dataDirWasEmptyBefore)) {
        $residualItems = New-Object System.Collections.Generic.List[string]
        Write-Info '首次初始化未完成，正在停止 MySQL 并清理本次生成的临时数据...'
        if (Test-Path -LiteralPath $dataDir) {
            try {
                $stoppedPids = @(Stop-MySqlByDataDir -TargetDataDir $dataDir -Process $mysqlProc)
                if ($stoppedPids.Count -gt 0) {
                    Write-Info ("已停止未完成的 MySQL 进程（PID " + ($stoppedPids -join ', ') + "）。")
                }
            } catch {
                $residualItems.Add('停止 MySQL 进程失败：' + $_.Exception.Message) | Out-Null
            }
        }

        if (-not $iniExistedBefore -and (Test-Path -LiteralPath $iniFile)) {
            try { Remove-Item -LiteralPath $iniFile -Force -ErrorAction Stop } catch {}
            if (Test-Path -LiteralPath $iniFile) { $residualItems.Add($iniFile) | Out-Null }
        }
        if (Test-Path -LiteralPath $configFile) {
            try { Remove-Item -LiteralPath $configFile -Force -ErrorAction Stop } catch {}
            if (Test-Path -LiteralPath $configFile) { $residualItems.Add($configFile) | Out-Null }
        }

        $dataRemoved = $false
        for ($try = 1; $try -le 5; $try++) {
            if (-not (Test-Path -LiteralPath $dataDir)) { $dataRemoved = $true; break }
            try { Remove-Item -LiteralPath $dataDir -Recurse -Force -ErrorAction Stop } catch {}
            if (-not (Test-Path -LiteralPath $dataDir)) { $dataRemoved = $true; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $dataRemoved) { $residualItems.Add($dataDir) | Out-Null }

        if ($residualItems.Count -gt 0) {
            Write-Host ''
            Write-Host '[提示] 首次初始化失败后的残留文件未能全部自动清理：' -ForegroundColor Yellow
            foreach ($ri in ($residualItems | Select-Object -Unique)) {
                Write-Host ('       - ' + $ri) -ForegroundColor Yellow
            }
            Write-Host '       请确认没有程序占用后，手动删除上面列出的 mysql-data 文件夹（以及列出的配置文件），再双击"启动青卷.cmd"重试。' -ForegroundColor Yellow
        }
    }
    Write-Host ''
    Write-Host ('[错误] ' + $errMsg) -ForegroundColor Red
    Write-Host '[提示] 若无法解决，请截图本窗口内容以便排查。'
    $exitCode = 1
}

if (-not $NoPause) {
    Write-Host ''
    if ($exitCode -eq 0) {
        Write-Host '服务已在后台运行，按回车键关闭本窗口（不会停止服务）。'
    } else {
        Write-Host '启动未完成。按回车键关闭此窗口（可先截图上方错误信息）。'
    }
    try { [void](Read-Host) } catch {}
}

exit $exitCode
