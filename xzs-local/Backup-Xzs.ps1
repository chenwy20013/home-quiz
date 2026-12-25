# home-quiz 备份脚本（Windows PowerShell 5.1 兼容，不依赖 Python）
# 读取实际端口与 mysql-root.ini，用 mysqldump 导出 xzs 库到 <repo>\backups\home-quiz-backup-<yyyyMMdd-HHmmss>.sql。
[CmdletBinding()]
param(
    [string]$BackupDir = ''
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
$mysqldump = Join-Path $mysqlHome 'bin\mysqldump.exe'
$logsDir = Join-Path $root 'logs'
$configFile = Join-Path $root 'application-local.properties'
$iniFile = Join-Path $root 'mysql-root.ini'

if (-not $BackupDir) { $BackupDir = Join-Path $repo 'backups' }

function Write-Info([string]$Message) { Write-Host ("[home-quiz] " + $Message) }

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
    foreach ($line in [IO.File]::ReadAllLines($Path, [Text.Encoding]::UTF8)) {
        $t = $line.Trim()
        if ($t -match '^(?i)port\s*=\s*(\d+)\s*$') { return [int]$Matches[1] }
    }
    return 0
}

function Get-MySqlPortFromSettings([hashtable]$Settings) {
    $url = [string]$Settings['spring.datasource.url']
    if ($url -match '^jdbc:mysql://[^:/]+:(\d+)/') { return [int]$Matches[1] }
    return 0
}

function Get-LogTail([string]$Path, [int]$Lines = 8) {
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

$exitCode = 0
try {
    if (-not (Test-Path -LiteralPath $iniFile -PathType Leaf)) {
        throw ("找不到数据库凭据文件 " + $iniFile + "。请先双击启动一次家庭刷题（首次启动会自动初始化）。")
    }
    if (-not (Test-Path -LiteralPath $mysqldump -PathType Leaf)) {
        throw ("缺少备份工具：" + $mysqldump + "。请确认发布包已完整解压。")
    }

    $settings = Read-Properties $configFile
    $mysqlPort = Get-PortFromIni $iniFile
    if ($mysqlPort -le 0) { $mysqlPort = Get-MySqlPortFromSettings $settings }
    if ($mysqlPort -le 0) { throw ("无法从 " + $iniFile + " 或 " + $configFile + " 读取 MySQL 端口。") }

    $listener = $null
    try { $listener = Get-NetTCPConnection -LocalPort $mysqlPort -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1 } catch {}
    if (-not $listener) {
        throw ("MySQL 未在运行（端口 " + $mysqlPort + "），无法备份。请先启动家庭刷题，再重新运行备份。")
    }

    if (-not (Test-Path -LiteralPath $BackupDir -PathType Container)) {
        New-Item -ItemType Directory -Path $BackupDir -Force | Out-Null
    }
    if (-not (Test-Path -LiteralPath $logsDir -PathType Container)) {
        New-Item -ItemType Directory -Path $logsDir -Force | Out-Null
    }

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $outFile = Join-Path $BackupDir ("home-quiz-backup-" + $stamp + ".sql")
    $tmpOut = Join-Path $logsDir 'backup-last-out.txt'
    $tmpErr = Join-Path $logsDir 'backup-last-err.txt'

    Write-Info ("正在备份数据库（MySQL 端口 " + $mysqlPort + "）...")
    $dumpArgs = '--defaults-extra-file="{0}" --host=127.0.0.1 --port={1} --protocol=TCP --default-character-set=utf8mb4 --single-transaction --databases xzs --result-file="{2}"' -f $iniFile, $mysqlPort, $outFile
    $proc = Start-Process -FilePath $mysqldump -ArgumentList $dumpArgs -WorkingDirectory $repo -WindowStyle Hidden -Wait -PassThru -RedirectStandardOutput $tmpOut -RedirectStandardError $tmpErr
    if ($proc.ExitCode -ne 0) {
        $tail = Get-LogTail $tmpErr 8
        if (Test-Path -LiteralPath $outFile) { Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue }
        throw ("备份失败（mysqldump 退出码 " + $proc.ExitCode + "）。" + $tail)
    }

    # 校验备份文件：存在、非空、包含 CREATE TABLE 与 INSERT 数据
    if (-not (Test-Path -LiteralPath $outFile -PathType Leaf)) {
        throw ("备份失败：未生成备份文件 " + $outFile + "。")
    }
    $fileInfo = Get-Item -LiteralPath $outFile
    if ($fileInfo.Length -le 0) {
        Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
        throw ("备份失败：备份文件为空（0 字节）。")
    }
    $hasCreate = $false
    $hasInsert = $false
    $reader = New-Object System.IO.StreamReader($outFile, [Text.Encoding]::UTF8, $true)
    try {
        $chunkSize = 65536
        $buffer = New-Object char[] $chunkSize
        $carry = ''
        while (($read = $reader.Read($buffer, 0, $chunkSize)) -gt 0) {
            $text = $carry + [string]::new($buffer, 0, $read)
            if (-not $hasCreate -and $text.IndexOf('CREATE TABLE', [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hasCreate = $true }
            if (-not $hasInsert -and $text.IndexOf('INSERT INTO', [StringComparison]::OrdinalIgnoreCase) -ge 0) { $hasInsert = $true }
            if ($hasCreate -and $hasInsert) { break }
            if ($text.Length -ge 32) { $carry = $text.Substring($text.Length - 32) }
        }
    } finally {
        $reader.Dispose()
    }
    if (-not $hasCreate) {
        Write-Host ("[警告] 备份文件已生成，但未检测到 CREATE TABLE 语句，请检查数据库是否正常：" + $outFile) -ForegroundColor Yellow
    }
    if (-not $hasInsert) {
        Write-Host ("[警告] 备份文件中未检测到 INSERT INTO 数据语句，数据库可能为空或题库尚未导入：" + $outFile) -ForegroundColor Yellow
    }

    $sizeText = '{0:N0}' -f $fileInfo.Length
    Write-Info ("备份成功：" + $outFile)
    Write-Info ("文件大小：" + $sizeText + " 字节。")
    Write-Host '提示：请把备份文件复制到 U 盘或网盘保存；恢复数据需要重新初始化，建议联系技术支持。'
}
catch {
    $exitCode = 1
    Write-Host ''
    Write-Host ('[错误] 备份未完成：' + $_.Exception.Message) -ForegroundColor Red
    Write-Host '[提示] 请确认家庭刷题服务已启动，然后重新运行备份；如仍失败请截图本窗口。'
}

exit $exitCode
