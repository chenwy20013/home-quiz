# home-quiz 网络/防火墙配置脚本（需要管理员权限，由 Start-Xzs.ps1 通过 UAC 调起，也可单独以管理员运行）
# 行为（幂等）：
#   1. 先将 Public（公用网络）连接配置改为 Private（专用网络），否则专用网络规则不生效。
#   2. 再移除本项目旧的 home-quiz Web * 规则，仅保留一条 TCP 入站放行当前 Web 端口、Profile=Private 的规则；
#      传入有效 -JavaPath 时同时用 -Program 绑定包内 java.exe（最小权限，提前放行避免 OpenJDK 防火墙弹窗）。
#   3. 不开放 MySQL 端口。
# 结果写入 -ResultFile（UTF-8 无 BOM，每行 KEY=VALUE），并返回退出码 0/1。
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][int]$WebPort,
    [string]$JavaPath = '',
    [string]$ResultFile = ''
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch {}

function Write-Result([string]$Status, [string]$Message, [string]$ErrorText) {
    if (-not $ResultFile) { return }
    try {
        $dir = Split-Path -Parent $ResultFile
        if ($dir -and -not (Test-Path -LiteralPath $dir -PathType Container)) {
            New-Item -ItemType Directory -Path $dir -Force | Out-Null
        }
        $lines = @(
            ("STATUS=" + $Status),
            ("MESSAGE=" + ($Message -replace "`r|`n", ' ')),
            ("ERROR=" + ($ErrorText -replace "`r|`n", ' ')),
            ("WEBPORT=" + $WebPort)
        )
        [IO.File]::WriteAllText($ResultFile, ($lines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    } catch {}
}

try {
    if ($WebPort -lt 1 -or $WebPort -gt 65535) { throw ("无效的 Web 端口：" + $WebPort) }

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object Security.Principal.WindowsPrincipal($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw '需要管理员权限才能配置 Windows 防火墙。请重新启动并在提示时选择"是"。'
    }

    $useJava = $false
    $javaFull = ''
    if ($JavaPath) {
        try {
            if (Test-Path -LiteralPath $JavaPath -PathType Leaf) {
                $javaFull = [IO.Path]::GetFullPath($JavaPath)
                $useJava = $true
            }
        } catch {}
    }

    # 1. 先将 Public 网络配置改为 Private（否则后续专用网络规则不生效）
    $changed = @()
    $failed = @()
    $profiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue)
    foreach ($p in $profiles) {
        if ([string]$p.NetworkCategory -eq 'Public' -and $null -ne $p.InterfaceIndex) {
            try {
                Set-NetConnectionProfile -InterfaceIndex $p.InterfaceIndex -NetworkCategory Private -ErrorAction Stop
                $changed += [string]$p.Name
            } catch {
                $failed += ([string]$p.Name + ": " + $_.Exception.Message)
            }
        }
    }

    # 2. 移除本项目旧的防火墙规则（含旧端口/旧程序路径），保持规则唯一
    $oldRules = @(Get-NetFirewallRule -DisplayName 'home-quiz Web *' -ErrorAction SilentlyContinue)
    foreach ($old in $oldRules) {
        try { $old | Remove-NetFirewallRule -ErrorAction Stop } catch {}
    }

    # 3. 添加最小权限规则：仅当前 Web 端口的 TCP 入站、仅专用网络；有 JavaPath 时绑定包内 java.exe
    $ruleName = "home-quiz Web $WebPort"
    if ($useJava) {
        New-NetFirewallRule -DisplayName $ruleName -Description 'home-quiz local web (LAN, private network only)' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $WebPort -Profile Private -Program $javaFull -Enabled True -ErrorAction Stop | Out-Null
    } else {
        New-NetFirewallRule -DisplayName $ruleName -Description 'home-quiz local web (LAN, private network only)' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $WebPort -Profile Private -Enabled True -ErrorAction Stop | Out-Null
    }

    # 4. 校验规则（方向/动作/启用状态/Profile/协议/端口/程序）
    $rule = Get-NetFirewallRule -DisplayName $ruleName -ErrorAction Stop | Select-Object -First 1
    if (-not $rule) { throw '防火墙规则创建后未能查询到。' }
    if ([string]$rule.Direction -ne 'Inbound' -or [string]$rule.Action -ne 'Allow' -or [string]$rule.Enabled -ne 'True') {
        throw '防火墙规则校验失败（方向/动作/启用状态不符合预期）。'
    }
    $profileOk = $false
    try { if ((([int]$rule.Profile) -band 2) -ne 0) { $profileOk = $true } } catch {}
    if (-not $profileOk -and ([string]$rule.Profile -match 'Private')) { $profileOk = $true }
    if (-not $profileOk) { throw '防火墙规则校验失败（Profile 不是专用网络）。' }
    $pf = $rule | Get-NetFirewallPortFilter -ErrorAction Stop
    if ([string]$pf.Protocol -ne 'TCP' -or -not (@($pf.LocalPort | ForEach-Object { [string]$_ }) -contains [string]$WebPort)) {
        throw '防火墙规则校验失败（协议或端口不符合预期）。'
    }
    if ($useJava) {
        $af = $rule | Get-NetFirewallApplicationFilter -ErrorAction Stop
        if (-not $af) { throw '防火墙规则校验失败（缺少应用程序筛选器）。' }
        $prog = [string]$af.Program
        if ([string]::IsNullOrEmpty($prog)) { throw '防火墙规则校验失败（Program 为空，未绑定 java.exe）。' }
        $progNorm = $prog
        try { $progNorm = [IO.Path]::GetFullPath($prog) } catch {}
        if (-not $progNorm.Equals($javaFull, [StringComparison]::OrdinalIgnoreCase)) {
            throw ("防火墙规则校验失败（Program 不是当前包内 java.exe：" + $prog + "）。")
        }
    }

    $msg = "已添加防火墙规则 " + $ruleName + "（TCP " + $WebPort + "，仅专用网络"
    if ($useJava) { $msg += "，仅允许程序 " + $javaFull }
    $msg += "）"
    if ($changed.Count -gt 0) { $msg += "；已将网络改为专用网络：" + ($changed -join '、') }
    elseif ($profiles.Count -eq 0) { $msg += "；未检测到网络连接配置，请确认已连接 Wi-Fi" }
    if ($failed.Count -gt 0) {
        $msg += "；部分网络配置自动切换失败：" + ($failed -join '；') + "，请手动将 Wi-Fi 设为专用网络"
        $partialError = "以下网络未能自动切换为专用网络：" + ($failed -join '；') + '。请手动将 Wi-Fi 改为"专用网络"后再使用 Pad。'
        Write-Result 'PARTIAL' $msg $partialError
        Write-Host ("[警告] " + $msg) -ForegroundColor Yellow
        exit 0
    }
    Write-Result 'OK' $msg ''
    Write-Host ("[home-quiz] " + $msg)
    exit 0
}
catch {
    $msg = $_.Exception.Message
    Write-Result 'ERROR' '' $msg
    Write-Host ("[错误] 网络/防火墙配置失败：" + $msg) -ForegroundColor Red
    exit 1
}
