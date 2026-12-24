param(
    [string]$RepoRoot = "",
    [string]$OutDir = "",
    [string]$WorkDir = "",
    [string]$PythonExe = "python",
    [string[]]$PyDeps = @()
)

$ErrorActionPreference = "Stop"
$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$PyScript = Join-Path $ScriptDir "build_seed.py"
$argList = @($PyScript)
if ($RepoRoot) { $argList += @("--repo-root", $RepoRoot) }
if ($OutDir) { $argList += @("--out-dir", $OutDir) }
if ($WorkDir) { $argList += @("--work-dir", $WorkDir) }
if ($PythonExe) { $argList += @("--python", $PythonExe) }
foreach ($d in $PyDeps) { $argList += @("--py-deps", $d) }

& $PythonExe @argList
exit $LASTEXITCODE
