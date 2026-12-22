# Pre-session check for OpenCode Go: upstream status, Go model speed and own usage limits.
# Read-only. Does not change model, config or quota.
[CmdletBinding()]
param(
    [string[]]$Models = @('deepseek-v4.1-flash', 'glm-5.3-flash', 'hy4-flash', 'mimo-v2.6-flash', 'gpt-6-luna')
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

function Get-UsageLimits {
    $cmd = Get-Command opencode.cmd -ErrorAction SilentlyContinue
    if (-not $cmd) { $cmd = Get-Command opencode -ErrorAction SilentlyContinue }
    if (-not $cmd) { return $null }
    try {
        $raw = & $cmd.Source api get /api/experimental/usage/limits 2>$null | Out-String
        $json = $raw | ConvertFrom-Json
        if ($json.data) { return $json.data }
    } catch { }
    return $null
}

$exitCode = 0
Write-Host ''
Write-Host '=== OpenCode Go pre-session check ===' -ForegroundColor Cyan

# ---------- 1. Upstream status ----------
$status = $null
try {
    $status = Invoke-RestMethod -Uri 'https://status.opencode.ai/api/status' -TimeoutSec 15
} catch {
    Write-Host ("[WARN] Cannot fetch status.opencode.ai: " + $_.Exception.Message) -ForegroundColor Yellow
    $exitCode = 1
}

$goOk = $false
if ($status) {
    $updated = [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$status.updatedAt).ToLocalTime()
    $stale = if ($status.stale) { ' STALE' } else { '' }
    Write-Host ("Overall : {0}{1}   (updated {2:HH:mm:ss})" -f $status.status, $stale, $updated)

    $degraded = @($status.components | Where-Object { $_.status -ne 'operational' })
    if ($degraded.Count -eq 0) {
        Write-Host 'All components operational.' -ForegroundColor Green
    } else {
        foreach ($c in $degraded) {
            $names = @($c.models | ForEach-Object { $_.id }) -join ', '
            $reason = if ($c.reason -and $c.reason -ne 'none') { $c.reason } else { $c.status }
            if ($c.service -eq 'payg') { $plan = 'Pay-as-you-go' } elseif ($c.service -eq 'free') { $plan = 'Free' } else { $plan = $c.service }
            Write-Host ("[DEGRADED] {0} plan ({1}) {2}" -f $plan, $reason, $(if ($names) { "models: $names" } else { '' })) -ForegroundColor Yellow
        }
    }

    $go = $status.components | Where-Object { $_.service -eq 'go' }
    if ($go) {
        $goOk = ($go.status -eq 'operational')
        Write-Host ''
        Write-Host ("Go plan : {0}" -f $go.status) -ForegroundColor $(if ($goOk) { 'Green' } else { 'Red' })
        $tracked = @{}
        foreach ($m in $go.breakdown) {
            $tracked[$m.id] = $true
            $color = if ($m.status -eq 'operational') { 'Green' } elseif ($m.status -eq 'degraded') { 'Yellow' } else { 'Red' }
            $speed = ''
            if ($m.speed -and $m.speed.ttft) {
                $speed = ("ttft={0:n0}ms  tps={1:n0}" -f [double]$m.speed.ttft, [double]$m.speed.tps)
            }
            Write-Host ("  {0,-26} {1,-12} {2}" -f $m.id, $m.status, $speed) -ForegroundColor $color
        }
        $missing = @($Models | Where-Object { -not $tracked.ContainsKey($_) })
        if ($missing.Count -gt 0) {
            Write-Host ("  (not tracked on status page: {0})" -f ($missing -join ', ')) -ForegroundColor DarkGray
        }
    }
}

# ---------- 2. Own usage limits ----------
Write-Host ''
Write-Host '--- Go usage windows (own account) ---' -ForegroundColor Cyan
$usage = Get-UsageLimits
if ($usage -and $usage.go) {
    $limited = $false
    foreach ($name in @('rolling', 'weekly', 'monthly')) {
        $w = $usage.go.$name
        if (-not $w) { continue }
        $isLimited = [bool]$w.limited
        if ($isLimited) { $limited = $true }
        $reset = if ($w.resetsAt) { [DateTimeOffset]::FromUnixTimeMilliseconds([int64]$w.resetsAt).ToLocalTime().ToString('MM-dd HH:mm') } else { '-' }
        $label = switch ($name) { 'rolling' { '5-hour ' } 'weekly' { 'Weekly ' } 'monthly' { 'Monthly' } }
        Write-Host ("  {0} : {1,3}%  {2}  resets {3}" -f $label, [int]$w.percent, $(if ($isLimited) { 'RATE-LIMITED' } else { 'ok' }), $reset) -ForegroundColor $(if ($isLimited) { 'Red' } else { 'Green' })
    }
    if ($limited) { $exitCode = 1 }
} else {
    Write-Host '  [WARN] Could not read usage limits (OpenCode service not running or CLI not in PATH).' -ForegroundColor Yellow
}

# ---------- 3. Verdict ----------
Write-Host ''
if ($status -and $goOk -and $exitCode -eq 0) {
    Write-Host 'Verdict : OK - Go is operational and your quota is not limited.' -ForegroundColor Green
} elseif ($status -and $goOk -and $exitCode -ne 0) {
    Write-Host 'Verdict : CAUTION - Go is operational but a usage window is limited.' -ForegroundColor Yellow
} else {
    Write-Host 'Verdict : CAUTION - Go is degraded/unreachable or a usage window is limited. Expect retries; consider waiting.' -ForegroundColor Yellow
}
Write-Host ''
exit $exitCode
