# home-quiz release builder (Windows PowerShell 5.1 compatible)
# Assembles the offline one-click package staging tree, verifies inputs and contents,
# creates release\home-quiz-<version>-win-x64.zip (UTF-8 names) and release\build-report.md.
# All messages are ASCII so this script stays safe to parse without a BOM in PS 5.1.
[CmdletBinding()]
param(
    [string]$Version = '1.0.3',
    [string]$OutDir = '',
    [string]$AssetsRoot = '',
    [string]$MysqlZip = '',
    [string]$JarPath = '',
    [string]$XzsLicensePath = '',
    [string]$XzsPatchPath = '',
    [string]$SchemaPath = '',
    [string]$SeedPath = '',
    [string]$CredentialsPath = '',
    [string]$JreZip = '',
    [string]$JreCacheDir = '',
    [string]$JreUrl = 'https://github.com/adoptium/temurin11-binaries/releases/download/jdk-11.0.33.1%2B1/OpenJDK11U-jre_x64_windows_hotspot_11.0.33.1_1.zip'
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch {}

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition }
$repo = [IO.Path]::GetFullPath((Join-Path $scriptDir '..'))

if (-not $OutDir) { $OutDir = Join-Path $repo 'release' }
$OutDir = [IO.Path]::GetFullPath($OutDir)
if (-not $AssetsRoot) { $AssetsRoot = $repo }
$AssetsRoot = [IO.Path]::GetFullPath($AssetsRoot)
if (-not $JreCacheDir) { $JreCacheDir = Join-Path $AssetsRoot 'build-artifacts\cache' }
$JreCacheDir = [IO.Path]::GetFullPath($JreCacheDir)

if (-not $MysqlZip) { $MysqlZip = Join-Path $AssetsRoot 'xzs-local\mysql-8.4.13-winx64.zip' }
if (-not $JarPath) { $JarPath = Join-Path $AssetsRoot 'xzs-mysql\docker\release\xzs-3.9.0.jar' }
if (-not $XzsLicensePath) { $XzsLicensePath = Join-Path $AssetsRoot 'xzs-mysql\LICENSE' }
if (-not $XzsPatchPath) { $XzsPatchPath = Join-Path $AssetsRoot 'docs\release\xzs-3.9.0-home-quiz-v1.0.3.patch' }
if (-not $SchemaPath) { $SchemaPath = Join-Path $AssetsRoot 'xzs-mysql\sql\xzs-mysql.sql' }
if (-not $SeedPath) { $SeedPath = Join-Path $AssetsRoot 'build-artifacts\seed\xzs-seed.sql' }
if (-not $CredentialsPath) { $CredentialsPath = Join-Path $AssetsRoot 'build-artifacts\seed\seed-credentials.json' }
if (-not $JreZip) { $JreZip = Join-Path $JreCacheDir 'OpenJDK11U-jre_x64_windows_hotspot_11.0.33.1_1.zip' }

$Expected = @{
    Jar     = '14eb9450f5e5f0c99ea09bc30527214246ceef0dfe2e44fc786b14f0d89148cc'
    Mysql   = 'e9cd98b1d23f122987b1afca26ad942efec5891481103d48ae3cde237fa3ea54'
    Jre     = '030d00896d3f2c1078e9f7e958b8e5c98c3334d3f4c50276fced97f43e65db19'
    Seed    = '0c1d0fd81626ac39fd0149cfe7bd20fb5f733d5394aa0d6b5d3d5bac70701492'
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

$peImportsPath = Join-Path $scriptDir 'Pe-Imports.ps1'
if (-not (Test-Path -LiteralPath $peImportsPath -PathType Leaf)) { throw ("Missing helper script: " + $peImportsPath) }
. $peImportsPath

function Write-Step([string]$Message) { Write-Host ("[build] " + $Message) }
function Format-Bytes([int64]$Bytes) {
    if ($Bytes -ge 1GB) { return ("{0:N2} GB ({1} bytes)" -f ($Bytes / 1GB), $Bytes) }
    if ($Bytes -ge 1MB) { return ("{0:N2} MB ({1} bytes)" -f ($Bytes / 1MB), $Bytes) }
    return ("{0:N0} bytes" -f $Bytes)
}
function Get-Sha256([string]$Path) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $stream = [System.IO.File]::OpenRead($Path)
    try {
        $hash = $sha.ComputeHash($stream)
    } finally {
        $stream.Dispose()
        $sha.Dispose()
    }
    return ([BitConverter]::ToString($hash) -replace '-', '').ToLowerInvariant()
}
function Get-RelPath([string]$BaseDir, [string]$FullPath) {
    $b = [IO.Path]::GetFullPath($BaseDir).TrimEnd('\') + '\'
    $f = [IO.Path]::GetFullPath($FullPath)
    if ($f.StartsWith($b, [StringComparison]::OrdinalIgnoreCase)) { return $f.Substring($b.Length) }
    return $f
}
function Get-TreeSize([string]$Dir) {
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return [int64]0 }
    $m = Get-ChildItem -LiteralPath $Dir -Recurse -File -Force -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum
    if ($null -eq $m.Sum) { return [int64]0 }
    return [int64]$m.Sum
}
function Get-TreeFileCount([string]$Dir) {
    if (-not (Test-Path -LiteralPath $Dir -PathType Container)) { return 0 }
    return @(Get-ChildItem -LiteralPath $Dir -Recurse -File -Force -ErrorAction SilentlyContinue).Count
}
function Assert-FileHash([string]$Label, [string]$Path, [string]$ExpectedHash) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw ("Missing input " + $Label + ": " + $Path) }
    $actual = Get-Sha256 $Path
    if ($actual -ne $ExpectedHash.ToLowerInvariant()) {
        throw ($Label + " SHA256 mismatch for " + $Path + "`r`n  expected: " + $ExpectedHash.ToLowerInvariant() + "`r`n  actual:   " + $actual)
    }
    return $actual
}
function Copy-FileStrict([string]$Source, [string]$Destination) {
    if (-not (Test-Path -LiteralPath $Source -PathType Leaf)) { throw ("Missing file to copy: " + $Source) }
    $dir = Split-Path -Parent $Destination
    if ($dir -and -not (Test-Path -LiteralPath $dir -PathType Container)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
    Copy-Item -LiteralPath $Source -Destination $Destination -Force
}

$reportLines = New-Object System.Collections.Generic.List[string]
$checks = New-Object System.Collections.Generic.List[string]
function Add-Check([string]$Name, [bool]$Ok, [string]$Detail) {
    $status = 'PASS'
    if (-not $Ok) { $status = 'FAIL' }
    $line = ("{0}: {1} :: {2}" -f $status, $Name, $Detail)
    $script:checks.Add($line) | Out-Null
    Write-Step $line
    if (-not $Ok) { throw ("Check failed: " + $Name + " (" + $Detail + ")") }
}

$exitCode = 0
try {
    Write-Step ("Version " + $Version)
    Write-Step ("Repo    " + $repo)
    Write-Step ("Assets  " + $AssetsRoot)
    Write-Step ("OutDir  " + $OutDir)

    if ($Version -notmatch '^[0-9A-Za-z._-]+$') { throw ("Invalid -Version: " + $Version) }
    $pkgName = "home-quiz-$Version"
    $zipName = "home-quiz-$Version-win-x64.zip"

    # ------------------------------------------------------------------
    # 1. Validate inputs
    # ------------------------------------------------------------------
    Write-Step 'Validating input assets...'
    $inputChecks = @()
    $jarSha = Assert-FileHash 'xzs jar' $JarPath $Expected.Jar
    $inputChecks += ("xzs-3.9.0.jar: " + $JarPath + " | " + (Get-Item -LiteralPath $JarPath).Length + " bytes | sha256=" + $jarSha + " | expected=" + $Expected.Jar + " | OK")
    $mysqlSha = Assert-FileHash 'mysql zip' $MysqlZip $Expected.Mysql
    $inputChecks += ("mysql zip: " + $MysqlZip + " | " + (Get-Item -LiteralPath $MysqlZip).Length + " bytes | sha256=" + $mysqlSha + " | expected=" + $Expected.Mysql + " | OK")
    $seedSha = Assert-FileHash 'seed sql' $SeedPath $Expected.Seed
    $inputChecks += ("seed sql: " + $SeedPath + " | " + (Get-Item -LiteralPath $SeedPath).Length + " bytes | sha256=" + $seedSha + " | expected=" + $Expected.Seed + " | OK")

    if (-not (Test-Path -LiteralPath $JreZip -PathType Leaf)) {
        $jreDir = Split-Path -Parent $JreZip
        if ($jreDir -and -not (Test-Path -LiteralPath $jreDir -PathType Container)) {
            New-Item -ItemType Directory -Path $jreDir -Force | Out-Null
        }
        Write-Step ("JRE cache not found, downloading: " + $JreUrl)
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch {}
        $oldPref = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        & curl.exe -L --fail --silent --show-error -o $JreZip $JreUrl
        $curlCode = $LASTEXITCODE
        $ErrorActionPreference = $oldPref
        if ($curlCode -ne 0 -or -not (Test-Path -LiteralPath $JreZip -PathType Leaf)) {
            if (Test-Path -LiteralPath $JreZip) { Remove-Item -LiteralPath $JreZip -Force -ErrorAction SilentlyContinue }
            Write-Step 'curl.exe failed or missing, falling back to Invoke-WebRequest...'
            Invoke-WebRequest -Uri $JreUrl -OutFile $JreZip -UseBasicParsing
        }
    }
    $jreSha = Assert-FileHash 'jre zip' $JreZip $Expected.Jre
    $inputChecks += ("jre zip: " + $JreZip + " | " + (Get-Item -LiteralPath $JreZip).Length + " bytes | sha256=" + $jreSha + " | expected=" + $Expected.Jre + " | OK")

    foreach ($req in @($XzsLicensePath, $XzsPatchPath, $SchemaPath, $CredentialsPath)) {
        if (-not (Test-Path -LiteralPath $req -PathType Leaf)) { throw ("Missing required input: " + $req) }
    }
    $templateDir = Join-Path $repo 'docs\release'
    foreach ($tpl in @('使用说明.txt', '初始账号密码.template.txt', 'xzs-SOURCE-OFFER.txt')) {
        $tp = Join-Path $templateDir $tpl
        if (-not (Test-Path -LiteralPath $tp -PathType Leaf)) { throw ("Missing release template: " + $tp) }
    }
    $cred = Get-Content -LiteralPath $CredentialsPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $adminUser = [string]$cred.admin.username
    $adminPass = [string]$cred.admin.password
    $studentUser = [string]$cred.student.username
    $studentPass = [string]$cred.student.password
    if (-not $adminUser -or -not $adminPass -or -not $studentUser -or -not $studentPass) {
        throw ("Credentials JSON is missing admin/student username or password: " + $CredentialsPath)
    }

    $rootCmds = @('启动家庭刷题.cmd', '停止家庭刷题.cmd', '备份数据.cmd', 'Start-Local.cmd', 'Stop-All.cmd')
    $xzsScripts = @('Start-Xzs.ps1', 'Start-Xzs.cmd', 'Stop-Xzs.ps1', 'Backup-Xzs.ps1', 'Ensure-Network.ps1')
    foreach ($f in $rootCmds) {
        $p = Join-Path $repo $f
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw ("Missing launcher file in repo: " + $p) }
    }
    foreach ($f in $xzsScripts) {
        $p = Join-Path $repo ('xzs-local\' + $f)
        if (-not (Test-Path -LiteralPath $p -PathType Leaf)) { throw ("Missing script file in repo: " + $p) }
    }

    # ------------------------------------------------------------------
    # 2. Prepare staging
    # ------------------------------------------------------------------
    $stagingRoot = Join-Path $OutDir 'staging'
    $stagingDir = Join-Path $stagingRoot $pkgName
    if ($stagingDir.Length -lt 10) { throw ("Refusing to use unsafe staging path: " + $stagingDir) }
    if (-not (Test-Path -LiteralPath $OutDir -PathType Container)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
    if (Test-Path -LiteralPath $stagingDir) {
        Write-Step ("Cleaning previous staging: " + $stagingDir)
        Remove-Item -LiteralPath $stagingDir -Recurse -Force
    }
    New-Item -ItemType Directory -Path $stagingDir -Force | Out-Null
    $stagingDir = [IO.Path]::GetFullPath($stagingDir)

    # Root launchers
    Write-Step 'Copying root launchers and templates...'
    foreach ($f in $rootCmds) { Copy-FileStrict (Join-Path $repo $f) (Join-Path $stagingDir $f) }
    Copy-FileStrict (Join-Path $templateDir '使用说明.txt') (Join-Path $stagingDir '使用说明.txt')

    # Initial credentials (UTF-8 with BOM, CRLF)
    $credTemplate = [IO.File]::ReadAllText((Join-Path $templateDir '初始账号密码.template.txt'), [Text.Encoding]::UTF8)
    $credText = $credTemplate.Replace('{{ADMIN_USER}}', $adminUser).Replace('{{ADMIN_PASS}}', $adminPass).Replace('{{STUDENT_USER}}', $studentUser).Replace('{{STUDENT_PASS}}', $studentPass)
    $credText = ($credText -replace "`r`n", "`n") -replace "`n", "`r`n"
    if ($credText -match '\{\{[A-Z_]+\}\}') { throw 'Unreplaced placeholder remains in initial credentials file.' }
    [IO.File]::WriteAllText((Join-Path $stagingDir '初始账号密码.txt'), $credText, (New-Object System.Text.UTF8Encoding($true)))

    # VERSION
    [IO.File]::WriteAllText((Join-Path $stagingDir 'VERSION'), "home-quiz $Version`r`n", (New-Object System.Text.UTF8Encoding($false)))

    # xzs-local scripts
    $stagingXzsLocal = Join-Path $stagingDir 'xzs-local'
    New-Item -ItemType Directory -Path $stagingXzsLocal -Force | Out-Null
    foreach ($f in $xzsScripts) { Copy-FileStrict (Join-Path $repo ('xzs-local\' + $f)) (Join-Path $stagingXzsLocal $f) }

    # ------------------------------------------------------------------
    # 3. Extract JRE and MySQL
    # ------------------------------------------------------------------
    Write-Step 'Extracting JRE...'
    $jreTmp = Join-Path $stagingRoot '_jre_extract'
    if (Test-Path -LiteralPath $jreTmp) { Remove-Item -LiteralPath $jreTmp -Recurse -Force }
    [System.IO.Compression.ZipFile]::ExtractToDirectory($JreZip, $jreTmp)
    $jreTop = @(Get-ChildItem -LiteralPath $jreTmp -Directory)
    if ($jreTop.Count -ne 1) { throw ("Unexpected JRE zip layout, top-level dirs: " + $jreTop.Count) }
    $jreTarget = Join-Path $stagingXzsLocal 'jre'
    Move-Item -LiteralPath $jreTop[0].FullName -Destination $jreTarget
    Remove-Item -LiteralPath $jreTmp -Recurse -Force -ErrorAction SilentlyContinue
    if (-not (Test-Path -LiteralPath (Join-Path $jreTarget 'bin\java.exe') -PathType Leaf)) { throw 'JRE extraction missing bin\java.exe' }

    Write-Step 'Extracting MySQL...'
    $mysqlTmp = Join-Path $stagingRoot '_mysql_extract'
    if (Test-Path -LiteralPath $mysqlTmp) { Remove-Item -LiteralPath $mysqlTmp -Recurse -Force }
    [System.IO.Compression.ZipFile]::ExtractToDirectory($MysqlZip, $mysqlTmp)
    $mysqlTop = @(Get-ChildItem -LiteralPath $mysqlTmp -Directory)
    if ($mysqlTop.Count -ne 1) { throw ("Unexpected MySQL zip layout, top-level dirs: " + $mysqlTop.Count) }
    $mysqlTarget = Join-Path $stagingXzsLocal 'mysql-8.4.13-winx64'
    $mysqlTopDir = $mysqlTop[0].FullName
    $mysqlBefore = Get-TreeSize $mysqlTopDir
    $pdbFiles = @(Get-ChildItem -LiteralPath $mysqlTopDir -Recurse -File -Filter '*.pdb')
    $pdbBytes = [int64]0
    foreach ($pf in $pdbFiles) { $pdbBytes += $pf.Length }
    foreach ($pf in $pdbFiles) { Remove-Item -LiteralPath $pf.FullName -Force }
    $mysqlAfter = Get-TreeSize $mysqlTopDir
    Move-Item -LiteralPath $mysqlTopDir -Destination $mysqlTarget
    Remove-Item -LiteralPath $mysqlTmp -Recurse -Force -ErrorAction SilentlyContinue
    Write-Step ("Stripped " + $pdbFiles.Count + " .pdb files, saved " + (Format-Bytes $pdbBytes))

    # ------------------------------------------------------------------
    # 3b. MySQL PE dependency check + copy bundled VC++ runtime DLLs app-local
    # ------------------------------------------------------------------
    Write-Step 'Checking MySQL PE imports and copying bundled VC++ runtime DLLs...'
    $mysqlBinDir = Join-Path $mysqlTarget 'bin'
    $jreBinDir = Join-Path $jreTarget 'bin'
    $mysqlPeExes = @('mysqld.exe', 'mysql.exe', 'mysqladmin.exe', 'mysqldump.exe')
    $osSystemDlls = @('kernel32.dll', 'user32.dll', 'shell32.dll', 'advapi32.dll', 'secur32.dll', 'dbghelp.dll', 'rpcrt4.dll', 'ws2_32.dll', 'dnsapi.dll')
    $osSet = @{}
    foreach ($s in $osSystemDlls) { $osSet[$s.ToLowerInvariant()] = $true }
    $peImportsByExe = @{}
    $allImports = New-Object System.Collections.Generic.List[string]
    foreach ($exe in $mysqlPeExes) {
        $exePath = Join-Path $mysqlBinDir $exe
        if (-not (Test-Path -LiteralPath $exePath -PathType Leaf)) { throw ("Missing MySQL binary: " + $exePath) }
        $imports = @(Get-PeImportedDlls -Path $exePath)
        if ($imports.Count -eq 0) { throw ("Failed to parse PE import table: " + $exePath) }
        $peImportsByExe[$exe] = $imports
        foreach ($dll in $imports) {
            $key = $dll.ToLowerInvariant()
            if (-not $allImports.Contains($key)) { $allImports.Add($key) | Out-Null }
        }
    }

    $copiedRuntime = New-Object System.Collections.Generic.List[object]
    foreach ($dllLower in $allImports) {
        $destDll = Join-Path $mysqlBinDir $dllLower
        if (Test-Path -LiteralPath $destDll -PathType Leaf) { continue }
        if ($osSet.ContainsKey($dllLower)) { continue }
        $candidate = Join-Path $jreBinDir $dllLower
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            throw ("MySQL binary imports DLL not found in mysql\bin, jre\bin or OS allowlist: " + $dllLower)
        }
        $srcHash = Get-Sha256 $candidate
        Copy-Item -LiteralPath $candidate -Destination $destDll -Force
        if ((Get-Sha256 $destDll) -ne $srcHash) { throw ("Copied runtime DLL hash mismatch: " + $dllLower) }
        $copiedRuntime.Add([pscustomobject]@{
            Name   = $dllLower
            Source = ('xzs-local\jre\bin\' + $dllLower)
            Size   = (Get-Item -LiteralPath $destDll).Length
            Sha256 = $srcHash
        }) | Out-Null
    }

    # Companion UCRT base so app-local api-ms-win-crt-* imports are complete on clean systems.
    $ucrtSrc = Join-Path $jreBinDir 'ucrtbase.dll'
    $ucrtDest = Join-Path $mysqlBinDir 'ucrtbase.dll'
    if ((Test-Path -LiteralPath $ucrtSrc -PathType Leaf) -and -not (Test-Path -LiteralPath $ucrtDest -PathType Leaf)) {
        $ucrtHash = Get-Sha256 $ucrtSrc
        Copy-Item -LiteralPath $ucrtSrc -Destination $ucrtDest -Force
        if ((Get-Sha256 $ucrtDest) -ne $ucrtHash) { throw 'Copied ucrtbase.dll hash mismatch.' }
        $copiedRuntime.Add([pscustomobject]@{
            Name   = 'ucrtbase.dll'
            Source = 'xzs-local\jre\bin\ucrtbase.dll'
            Size   = (Get-Item -LiteralPath $ucrtDest).Length
            Sha256 = $ucrtHash
        }) | Out-Null
    }

    $unresolvedImports = New-Object System.Collections.Generic.List[string]
    foreach ($exe in $mysqlPeExes) {
        foreach ($dll in @($peImportsByExe[$exe])) {
            $key = $dll.ToLowerInvariant()
            if ($osSet.ContainsKey($key)) { continue }
            if (Test-Path -LiteralPath (Join-Path $mysqlBinDir $key) -PathType Leaf) { continue }
            $unresolvedImports.Add($exe + ' -> ' + $dll) | Out-Null
        }
    }
    Add-Check 'mysql_pe_imports_resolved' ($unresolvedImports.Count -eq 0 -and $copiedRuntime.Count -gt 0) ("binaries=" + $mysqlPeExes.Count + ", copiedRuntimeDlls=" + $copiedRuntime.Count + ", unresolved=" + $unresolvedImports.Count + $(if ($unresolvedImports.Count -gt 0) { " -> " + ($unresolvedImports -join '; ') } else { '' }))
    $copiedNames = @($copiedRuntime | ForEach-Object { $_.Name })
    foreach ($reqDll in @('msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll', 'api-ms-win-crt-runtime-l1-1-0.dll', 'ucrtbase.dll')) {
        if ($copiedNames -notcontains $reqDll) { throw ("Required VC++ runtime DLL was not copied: " + $reqDll) }
    }
    Write-Step ("Copied " + $copiedRuntime.Count + " runtime DLLs from jre\bin -> mysql\bin: " + ($copiedNames -join ', '))

    # ------------------------------------------------------------------
    # 4. xzs jar, schema, seed, licenses
    # ------------------------------------------------------------------
    Write-Step 'Copying xzs jar, schema, seed and license files...'
    $jarDest = Join-Path $stagingDir 'xzs-mysql\docker\release\xzs-3.9.0.jar'
    Copy-FileStrict $JarPath $jarDest
    if ((Get-Sha256 $jarDest) -ne $Expected.Jar) { throw 'Copied jar hash mismatch.' }
    Copy-FileStrict $XzsLicensePath (Join-Path $stagingDir 'xzs-mysql\LICENSE')
    Copy-FileStrict $SchemaPath (Join-Path $stagingDir 'xzs-mysql\sql\xzs-mysql.sql')
    $seedDest = Join-Path $stagingDir 'seed\xzs-seed.sql'
    Copy-FileStrict $SeedPath $seedDest
    if ((Get-Sha256 $seedDest) -ne $Expected.Seed) { throw 'Copied seed hash mismatch.' }

    $licDir = Join-Path $stagingDir 'licenses'
    New-Item -ItemType Directory -Path $licDir -Force | Out-Null
    Copy-FileStrict $XzsLicensePath (Join-Path $licDir 'xzs-AGPLv3.txt')
    Copy-FileStrict (Join-Path $mysqlTarget 'LICENSE') (Join-Path $licDir 'MySQL-LICENSE.txt')
    Copy-FileStrict (Join-Path $mysqlTarget 'README') (Join-Path $licDir 'MySQL-README.txt')
    Copy-FileStrict (Join-Path $templateDir 'xzs-SOURCE-OFFER.txt') (Join-Path $licDir 'xzs-SOURCE-OFFER.txt')
    Copy-FileStrict $XzsPatchPath (Join-Path $licDir 'xzs-3.9.0-home-quiz-v1.0.3.patch')

    # ------------------------------------------------------------------
    # 5. Forbidden content checks
    # ------------------------------------------------------------------
    Write-Step 'Running forbidden path/content checks...'
    $allFiles = @(Get-ChildItem -LiteralPath $stagingDir -Recurse -File -Force)
    $allDirs = @(Get-ChildItem -LiteralPath $stagingDir -Recurse -Directory -Force)
    $prohibitedHits = New-Object System.Collections.Generic.List[string]
    $allowedTopFiles = @('启动家庭刷题.cmd', '停止家庭刷题.cmd', '备份数据.cmd', 'Start-Local.cmd', 'Stop-All.cmd', '使用说明.txt', '初始账号密码.txt', 'VERSION', 'CHECKSUMS.sha256')
    $allowedTopDirs = @('xzs-local', 'xzs-mysql', 'seed', 'licenses')

    foreach ($item in @($allFiles) + @($allDirs)) {
        $rel = (Get-RelPath $stagingDir $item.FullName) -replace '\\', '/'
        $top = ($rel -split '/')[0]
        if ($item.PSIsContainer) {
            if ($allowedTopDirs -notcontains $top) { $prohibitedHits.Add("unexpected top-level dir: $rel") | Out-Null }
        } else {
            if ($allowedTopFiles -notcontains $top -and $allowedTopDirs -notcontains $top) { $prohibitedHits.Add("unexpected top-level file: $rel") | Out-Null }
        }
        if ($rel -match '(^|/)\.git') { $prohibitedHits.Add("git metadata: $rel") | Out-Null }
        if ($rel -match '^AGENTS\.md$' -or $rel -match '^README\.md$' -or $rel -match '^Check-GoStatus\.') { $prohibitedHits.Add("forbidden root file: $rel") | Out-Null }
        if ($rel -match '^Start-Tunnel\.cmd$') { $prohibitedHits.Add("tunnel launcher: $rel") | Out-Null }
        if ($rel -match '(?i)cloudflared') { $prohibitedHits.Add("cloudflared: $rel") | Out-Null }
        if ($rel -match '^(scratch|backups|build-artifacts|logs|release)(/|$)') { $prohibitedHits.Add("dev/runtime dir: $rel") | Out-Null }
        if ($rel -match '(?i)^xzs-local/(mysql-data|logs|backups)(/|$)') { $prohibitedHits.Add("runtime data: $rel") | Out-Null }
        if ($rel -match '(?i)^xzs-local/(application-local\.properties|mysql-root\.ini)$') { $prohibitedHits.Add("runtime config: $rel") | Out-Null }
        if ($rel -match '(?i)\.(zip|pdb|log)$') { $prohibitedHits.Add("forbidden file type: $rel") | Out-Null }
        if (-not $item.PSIsContainer -and $rel -match '(?i)^xzs-mysql/' -and $rel -notmatch '(?i)^xzs-mysql/(LICENSE$|sql/xzs-mysql\.sql$|docker/release/xzs-3\.9\.0\.jar$)') {
            $prohibitedHits.Add("xzs-mysql source/extra file: $rel") | Out-Null
        }
    }
    Add-Check 'forbidden_paths' ($prohibitedHits.Count -eq 0) ("files=" + $allFiles.Count + ", dirs=" + $allDirs.Count + ", hits=" + $prohibitedHits.Count + $(if ($prohibitedHits.Count -gt 0) { " -> " + ($prohibitedHits -join '; ') } else { '' }))

    $textExt = @('.txt', '.cmd', '.ps1', '.md', '.properties', '.ini', '.sql', '.json', '.bat', '.xml', '.yml', '.yaml', '.cfg', '.conf')
    $patterns = @('D:\05', 'D:/05', 'XiaoXin')
    $textHits = New-Object System.Collections.Generic.List[string]
    $scannedText = 0
    foreach ($f in $allFiles) {
        $rel = (Get-RelPath $stagingDir $f.FullName) -replace '\\', '/'
        if ($rel -match '(?i)^xzs-local/(jre|mysql-8\.4\.13-winx64)/') { continue }
        if ($rel -match '(?i)^seed/') { continue }
        if ($textExt -notcontains $f.Extension.ToLowerInvariant()) { continue }
        $scannedText++
        $text = [IO.File]::ReadAllText($f.FullName, [Text.Encoding]::UTF8)
        foreach ($pat in $patterns) {
            if ($text.IndexOf($pat, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                $textHits.Add($rel + ' :: ' + $pat) | Out-Null
            }
        }
    }
    Add-Check 'personal_path_leak_scan' ($textHits.Count -eq 0) ("scanned=" + $scannedText + " text files (seed/binary dirs skipped), hits=" + $textHits.Count + $(if ($textHits.Count -gt 0) { " -> " + ($textHits -join '; ') } else { '' }))

    # Encoding assertions for launcher files
    $encodingProblems = New-Object System.Collections.Generic.List[string]
    foreach ($f in @('Start-Xzs.ps1', 'Stop-Xzs.ps1', 'Backup-Xzs.ps1', 'Ensure-Network.ps1')) {
        $p = Join-Path $stagingXzsLocal $f
        $b = [IO.File]::ReadAllBytes($p)
        if ($b.Length -lt 3 -or $b[0] -ne 0xEF -or $b[1] -ne 0xBB -or $b[2] -ne 0xBF) { $encodingProblems.Add($f + ': missing UTF-8 BOM') | Out-Null }
        if ($b -contains 0) { $encodingProblems.Add($f + ': contains NUL') | Out-Null }
        $bareLf = 0
        for ($bi = 0; $bi -lt $b.Length; $bi++) {
            if ($b[$bi] -eq 10 -and ($bi -eq 0 -or $b[$bi - 1] -ne 13)) { $bareLf++ }
        }
        if ($bareLf -gt 0) { $encodingProblems.Add($f + ': bare LF count=' + $bareLf) | Out-Null }
        $parseTokens = $null
        $parseErrors = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($p, [ref]$parseTokens, [ref]$parseErrors)
        if ($parseErrors -and $parseErrors.Count -gt 0) { $encodingProblems.Add($f + ': PS parse errors=' + $parseErrors.Count) | Out-Null }
    }
    $cmdFiles = @()
    foreach ($f in $rootCmds) { $cmdFiles += (Join-Path $stagingDir $f) }
    $cmdFiles += (Join-Path $stagingXzsLocal 'Start-Xzs.cmd')
    foreach ($p in $cmdFiles) {
        $b = [IO.File]::ReadAllBytes($p)
        $nonAscii = 0
        for ($i = 0; $i -lt $b.Length; $i++) { if ($b[$i] -gt 127) { $nonAscii++ } }
        if ($nonAscii -gt 0) { $encodingProblems.Add((Split-Path -Leaf $p) + ': non-ASCII bytes=' + $nonAscii) | Out-Null }
        if ($b.Length -ge 3 -and $b[0] -eq 0xEF -and $b[1] -eq 0xBB -and $b[2] -eq 0xBF) { $encodingProblems.Add((Split-Path -Leaf $p) + ': has BOM') | Out-Null }
    }
    Add-Check 'launcher_encoding_contract' ($encodingProblems.Count -eq 0) ("ps1 BOM/CRLF contract + cmd ASCII/no-BOM, problems=" + $encodingProblems.Count + $(if ($encodingProblems.Count -gt 0) { " -> " + ($encodingProblems -join '; ') } else { '' }))

    # Required files
    $required = @(
        '启动家庭刷题.cmd', '停止家庭刷题.cmd', '备份数据.cmd', 'Start-Local.cmd', 'Stop-All.cmd',
        '使用说明.txt', '初始账号密码.txt', 'VERSION',
        'xzs-local\Start-Xzs.cmd', 'xzs-local\Start-Xzs.ps1', 'xzs-local\Stop-Xzs.ps1', 'xzs-local\Backup-Xzs.ps1', 'xzs-local\Ensure-Network.ps1',
        'xzs-local\jre\bin\java.exe', 'xzs-local\jre\NOTICE',
        'xzs-local\mysql-8.4.13-winx64\bin\mysqld.exe', 'xzs-local\mysql-8.4.13-winx64\bin\mysql.exe',
        'xzs-local\mysql-8.4.13-winx64\bin\mysqldump.exe', 'xzs-local\mysql-8.4.13-winx64\bin\mysqladmin.exe',
        'xzs-local\mysql-8.4.13-winx64\LICENSE', 'xzs-local\mysql-8.4.13-winx64\README',
        'xzs-mysql\docker\release\xzs-3.9.0.jar', 'xzs-mysql\LICENSE', 'xzs-mysql\sql\xzs-mysql.sql',
        'seed\xzs-seed.sql',
        'licenses\xzs-AGPLv3.txt', 'licenses\MySQL-LICENSE.txt', 'licenses\MySQL-README.txt', 'licenses\xzs-SOURCE-OFFER.txt', 'licenses\xzs-3.9.0-home-quiz-v1.0.3.patch'
    )
    $missing = @()
    foreach ($r in $required) {
        if (-not (Test-Path -LiteralPath (Join-Path $stagingDir $r) -PathType Leaf)) { $missing += $r }
    }
    Add-Check 'required_files' ($missing.Count -eq 0) ("expected=" + $required.Count + ", missing=" + $missing.Count + $(if ($missing.Count -gt 0) { " -> " + ($missing -join '; ') } else { '' }))

    # ------------------------------------------------------------------
    # 6. CHECKSUMS.sha256 (all files except itself)
    # ------------------------------------------------------------------
    Write-Step 'Generating CHECKSUMS.sha256...'
    $checksumPath = Join-Path $stagingDir 'CHECKSUMS.sha256'
    $filesForSums = @(Get-ChildItem -LiteralPath $stagingDir -Recurse -File -Force | Where-Object { $_.FullName -ne $checksumPath } | Sort-Object @{ Expression = { (Get-RelPath $stagingDir $_.FullName).Replace('\', '/') } })
    $sumLines = New-Object System.Collections.Generic.List[string]
    foreach ($f in $filesForSums) {
        $rel = (Get-RelPath $stagingDir $f.FullName) -replace '\\', '/'
        $sumLines.Add(((Get-Sha256 $f.FullName) + '  ' + $rel)) | Out-Null
    }
    $sumText = ($sumLines -join "`r`n") + "`r`n"
    [IO.File]::WriteAllText($checksumPath, $sumText, (New-Object System.Text.UTF8Encoding($false)))
    $stagingFiles = @(Get-ChildItem -LiteralPath $stagingDir -Recurse -File -Force)
    $stagingSize = Get-TreeSize $stagingDir
    Add-Check 'checksums_file' ($sumLines.Count -eq ($stagingFiles.Count - 1)) ("entries=" + $sumLines.Count + ", stagingFiles=" + $stagingFiles.Count)
    Add-Check 'staging_tree' ($stagingFiles.Count -gt 0 -and $stagingSize -gt 0) ("files=" + $stagingFiles.Count + ", size=" + (Format-Bytes $stagingSize))

    # ------------------------------------------------------------------
    # 7. Build zip
    # ------------------------------------------------------------------
    # Build the archive manually with ZipArchive: .NET Framework's
    # ZipFile.CreateFromDirectory writes backslash entry names on Windows,
    # which violates the zip spec (entries must use '/'). Manual creation
    # also lets us pass Encoding.UTF8 so Chinese file names are flagged/read
    # correctly by Windows Explorer and other zip tools.
    $zipPath = Join-Path $OutDir $zipName
    if (Test-Path -LiteralPath $zipPath) { Remove-Item -LiteralPath $zipPath -Force }
    Write-Step ("Creating zip (UTF-8 names): " + $zipPath)
    $sortedStagingFiles = @($stagingFiles | Sort-Object @{ Expression = { (Get-RelPath $stagingDir $_.FullName).Replace('\', '/') } })
    $fs = [IO.File]::Open($zipPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
    try {
        $archive = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create, $true, [Text.Encoding]::UTF8)
        try {
            foreach ($sf in $sortedStagingFiles) {
                $rel = (Get-RelPath $stagingDir $sf.FullName) -replace '\\', '/'
                $entryName = $pkgName + '/' + $rel
                [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($archive, $sf.FullName, $entryName, [System.IO.Compression.CompressionLevel]::Optimal)
            }
        } finally {
            $archive.Dispose()
        }
    } finally {
        $fs.Dispose()
    }

    $zipInfo = Get-Item -LiteralPath $zipPath
    $zipSha = Get-Sha256 $zipPath
    $archive = [System.IO.Compression.ZipFile]::OpenRead($zipPath)
    try {
        $zipEntries = @($archive.Entries | Where-Object { -not $_.FullName.EndsWith('/') })
    } finally {
        $archive.Dispose()
    }
    Add-Check 'zip_entry_count' ($zipEntries.Count -eq $stagingFiles.Count) ("zipFiles=" + $zipEntries.Count + ", stagingFiles=" + $stagingFiles.Count)

    $badEntryNames = @($zipEntries | Where-Object { $_.FullName.Contains('\') -or -not $_.FullName.StartsWith($pkgName + '/') })
    Add-Check 'zip_entry_paths' ($badEntryNames.Count -eq 0) ("slash-separated under " + $pkgName + "/, bad=" + $badEntryNames.Count)

    $hasChineseEntry = $false
    foreach ($e in $zipEntries) {
        if ($e.FullName -eq ($pkgName + '/启动家庭刷题.cmd')) { $hasChineseEntry = $true }
    }
    Add-Check 'zip_chinese_entry_names' $hasChineseEntry ("entry " + $pkgName + "/启动家庭刷题.cmd present=" + $hasChineseEntry)

    # Round-trip extraction and hash verification
    Write-Step 'Verifying zip by full extraction...'
    $verifyDir = Join-Path $stagingRoot ('_verify_' + $PID)
    if (Test-Path -LiteralPath $verifyDir) { Remove-Item -LiteralPath $verifyDir -Recurse -Force }
    [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $verifyDir)
    $verifyRoot = Join-Path $verifyDir $pkgName
    $verifyFiles = @(Get-ChildItem -LiteralPath $verifyRoot -Recurse -File -Force)
    $mismatch = New-Object System.Collections.Generic.List[string]
    if ($verifyFiles.Count -ne $stagingFiles.Count) { $mismatch.Add("file count " + $verifyFiles.Count + " != " + $stagingFiles.Count) | Out-Null }
    foreach ($sf in $stagingFiles) {
        $rel = Get-RelPath $stagingDir $sf.FullName
        $vf = Join-Path $verifyRoot $rel
        if (-not (Test-Path -LiteralPath $vf -PathType Leaf)) { $mismatch.Add("missing " + ($rel -replace '\\', '/')) | Out-Null; continue }
        $vi = Get-Item -LiteralPath $vf
        if ($vi.Length -ne $sf.Length) { $mismatch.Add("size mismatch " + ($rel -replace '\\', '/')) | Out-Null; continue }
        if ($sf.Length -lt 8MB) {
            if ((Get-Sha256 $vf) -ne (Get-Sha256 $sf.FullName)) { $mismatch.Add("hash mismatch " + ($rel -replace '\\', '/')) | Out-Null }
        }
    }
    Add-Check 'zip_roundtrip_extract' ($mismatch.Count -eq 0) ("extractedFiles=" + $verifyFiles.Count + ", mismatches=" + $mismatch.Count + $(if ($mismatch.Count -gt 0) { " -> " + ($mismatch -join '; ') } else { '' }))
    Add-Check 'zip_chinese_on_disk' ((Test-Path -LiteralPath (Join-Path $verifyRoot '启动家庭刷题.cmd') -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $verifyRoot '初始账号密码.txt') -PathType Leaf)) 'Extracted 启动家庭刷题.cmd and 初始账号密码.txt found'
    if (Test-Path -LiteralPath $verifyDir) { Remove-Item -LiteralPath $verifyDir -Recurse -Force -ErrorAction SilentlyContinue }

    # ------------------------------------------------------------------
    # 8. Build report
    # ------------------------------------------------------------------
    $reportPath = Join-Path $OutDir 'build-report.md'
    $lines = @()
    $lines += '# home-quiz v' + $Version + ' build report'
    $lines += ''
    $lines += '- Generated: ' + (Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz')
    $lines += '- Version: ' + $Version
    $lines += '- OutDir: `' + $OutDir + '`'
    $lines += '- Zip: `' + $zipPath + '`'
    $lines += ('- Zip size: ' + (Format-Bytes $zipInfo.Length) + ' (`' + $zipInfo.Length + '` bytes)')
    $lines += '- Zip SHA256: `' + $zipSha + '`'
    $lines += ('- Zip file entries: ' + $zipEntries.Count + ' (staging files: ' + $stagingFiles.Count + ')')
    $lines += '- Staging dir: `' + $stagingDir + '`'
    $lines += ('- Staging size: ' + (Format-Bytes $stagingSize) + ' (`' + $stagingSize + '` bytes), files: ' + $stagingFiles.Count)
    $lines += '- CHECKSUMS.sha256 entries: ' + $sumLines.Count
    $lines += ''
    $lines += '## Input asset verification'
    $lines += ''
    $lines += '| Asset | Path | Size (bytes) | SHA256 (actual) | Expected | Result |'
    $lines += '|---|---|---:|---|---|---|'
    $lines += '| xzs-3.9.0.jar | `' + $JarPath + '` | ' + (Get-Item -LiteralPath $JarPath).Length + ' | `' + $jarSha + '` | `' + $Expected.Jar + '` | OK |'
    $lines += '| mysql-8.4.13-winx64.zip | `' + $MysqlZip + '` | ' + (Get-Item -LiteralPath $MysqlZip).Length + ' | `' + $mysqlSha + '` | `' + $Expected.Mysql + '` | OK |'
    $lines += '| Temurin JRE 11 zip | `' + $JreZip + '` | ' + (Get-Item -LiteralPath $JreZip).Length + ' | `' + $jreSha + '` | `' + $Expected.Jre + '` | OK |'
    $lines += '| seed xzs-seed.sql | `' + $SeedPath + '` | ' + (Get-Item -LiteralPath $SeedPath).Length + ' | `' + $seedSha + '` | `' + $Expected.Seed + '` | OK |'
    $lines += ''
    $lines += '## MySQL PDB strip'
    $lines += ''
    $lines += ('- Removed .pdb files: ' + $pdbFiles.Count)
    $lines += ('- MySQL tree before strip: ' + (Format-Bytes $mysqlBefore))
    $lines += ('- PDB bytes removed: ' + (Format-Bytes $pdbBytes))
    $lines += ('- MySQL tree after strip: ' + (Format-Bytes $mysqlAfter))
    $lines += ''
    $lines += '## MySQL VC++ runtime DLLs (app-local copied from bundled JRE)'
    $lines += ''
    $lines += ('- Source: `xzs-local\jre\bin\` (Temurin JRE 11.0.33.1+1) -> `xzs-local\mysql-8.4.13-winx64\bin\`')
    $lines += ('- Copied runtime DLL count: ' + $copiedRuntime.Count)
    $lines += ''
    $lines += '| DLL | Size (bytes) | SHA256 |'
    $lines += '|---|---:|---|'
    foreach ($rt in $copiedRuntime) {
        $lines += ('| `' + $rt.Name + '` | ' + $rt.Size + ' | `' + $rt.Sha256 + '` |')
    }
    $lines += ''
    $lines += '### PE import verification (4 MySQL binaries)'
    $lines += ''
    $lines += '| Binary | Direct imports | Resolved in mysql\bin or OS allowlist |'
    $lines += '|---|---:|---|'
    foreach ($exe in $mysqlPeExes) {
        $imports = @($peImportsByExe[$exe])
        $resolvedCount = 0
        foreach ($dll in $imports) {
            $key = $dll.ToLowerInvariant()
            if ($osSet.ContainsKey($key) -or (Test-Path -LiteralPath (Join-Path $mysqlBinDir $key) -PathType Leaf)) { $resolvedCount++ }
        }
        $lines += ('| `' + $exe + '` | ' + $imports.Count + ' | ' + $resolvedCount + '/' + $imports.Count + ' |')
    }
    $lines += ''
    foreach ($exe in $mysqlPeExes) {
        $lines += ('- `' + $exe + '` imports: ' + (@($peImportsByExe[$exe]) -join ', '))
    }
    $lines += ''
    $lines += '## Automated checks'
    $lines += ''
    foreach ($c in $checks) { $lines += '- ' + $c }
    $lines += ''
    $lines += '## Zip contents (top level)'
    $lines += ''
    $lines += '```'
    foreach ($f in @(Get-ChildItem -LiteralPath $stagingDir -Force | Sort-Object Name)) {
        $lines += $f.Name
    }
    $lines += '```'
    $lines += ''
    [IO.File]::WriteAllText($reportPath, (($lines -join "`r`n") + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))

    Write-Step ("BUILD OK")
    Write-Step ("Zip: " + $zipPath)
    Write-Step ("Zip bytes: " + $zipInfo.Length + " | files: " + $zipEntries.Count + " | sha256: " + $zipSha)
    Write-Step ("Staging bytes: " + $stagingSize + " | files: " + $stagingFiles.Count)
    Write-Step ("Report: " + $reportPath)
}
catch {
    $exitCode = 1
    Write-Host ("[build] ERROR: " + $_.Exception.Message) -ForegroundColor Red
    Write-Host ("[build] At: " + $_.InvocationInfo.PositionMessage) -ForegroundColor DarkYellow
}
exit $exitCode
