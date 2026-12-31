# Reproducible xzs backend build script (Windows PowerShell 5.1 compatible).
# Steps: build vue student/admin -> sync into xzs static resources -> mvnw package
# -> copy jar to xzs-mysql\docker\release\xzs-3.9.0.jar and print size/SHA256.
# All messages are ASCII so this script stays safe to parse without a BOM in PS 5.1.
[CmdletBinding()]
param(
    [string]$JavaHome = 'D:\Android\Jdk17',
    [string]$RepoRoot = '',
    [string]$XzsDir = '',
    [string]$VueDir = '',
    [string]$JarOut = '',
    [switch]$SkipFrontend,
    [switch]$SkipMaven
)

$ErrorActionPreference = 'Stop'
try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false) } catch {}

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition }
if (-not $RepoRoot) { $RepoRoot = [IO.Path]::GetFullPath((Join-Path $scriptDir '..')) }
$RepoRoot = [IO.Path]::GetFullPath($RepoRoot)
if (-not $XzsDir) { $XzsDir = Join-Path $RepoRoot 'xzs-mysql\source\xzs' }
$XzsDir = [IO.Path]::GetFullPath($XzsDir)
if (-not $VueDir) { $VueDir = Join-Path $RepoRoot 'xzs-mysql\source\vue' }
$VueDir = [IO.Path]::GetFullPath($VueDir)
if (-not $JarOut) { $JarOut = Join-Path $RepoRoot 'xzs-mysql\docker\release\xzs-3.9.0.jar' }
$JarOut = [IO.Path]::GetFullPath($JarOut)

if (-not $JavaHome) {
    if ($env:JAVA_HOME) { $JavaHome = $env:JAVA_HOME } else { $JavaHome = 'D:\Android\Jdk17' }
}

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Write-Step([string]$Message) { Write-Host ("[build-xzs] " + $Message) }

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

function Invoke-Cmd([string]$WorkDir, [string]$CommandLine) {
    Write-Step ("RUN " + $CommandLine)
    Push-Location -LiteralPath $WorkDir
    $prevPref = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & cmd.exe /d /c $CommandLine
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevPref
        Pop-Location
    }
    if ($code -ne 0) { throw ("Command failed with exit code " + $code + ": " + $CommandLine) }
}

function Get-RemoteFile([string]$Url, [string]$Destination) {
    $destDir = Split-Path -Parent $Destination
    if ($destDir -and -not (Test-Path -LiteralPath $destDir -PathType Container)) {
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
    }
    Write-Step ("DOWNLOAD " + $Url)
    try {
        Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing -TimeoutSec 120
    } catch {
        if (Test-Path -LiteralPath $Destination) { Remove-Item -LiteralPath $Destination -Force -ErrorAction SilentlyContinue }
        throw ("Failed to download " + $Url + ": " + $_.Exception.Message)
    }
}

function Build-VueProject([string]$Name) {
    $proj = Join-Path $VueDir $Name
    if (-not (Test-Path -LiteralPath $proj -PathType Container)) { throw ("Missing vue project: " + $proj) }
    $nm = Join-Path $proj 'node_modules'
    if (-not (Test-Path -LiteralPath $nm -PathType Container)) {
        $zip = Join-Path $proj 'node_modules.zip'
        if (-not (Test-Path -LiteralPath $zip -PathType Leaf)) { throw ("Missing node_modules and node_modules.zip in " + $proj) }
        Write-Step ("Extracting " + $zip)
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zip, $proj)
    }
    $nodeSass = Join-Path $nm 'node-sass'
    if (Test-Path -LiteralPath $nodeSass) {
        Write-Step ("Removing incompatible node-sass under Node 26: " + $nodeSass)
        Remove-Item -LiteralPath $nodeSass -Recurse -Force
    }
    $sassPkg = Join-Path $nm 'sass\package.json'
    if (-not (Test-Path -LiteralPath $sassPkg -PathType Leaf)) {
        Invoke-Cmd $proj 'npm install --no-save --no-audit --no-fund sass@1.77.8'
    }
    $prevNodeOptions = $env:NODE_OPTIONS
    $env:NODE_OPTIONS = '--openssl-legacy-provider'
    try {
        Invoke-Cmd $proj 'npm run build'
    } finally {
        if ($null -eq $prevNodeOptions) { Remove-Item Env:NODE_OPTIONS -ErrorAction SilentlyContinue } else { $env:NODE_OPTIONS = $prevNodeOptions }
    }
    $outName = $Name -replace '^xzs-', ''
    $outDir = Join-Path $proj $outName
    if (-not (Test-Path -LiteralPath (Join-Path $outDir 'index.html') -PathType Leaf)) {
        throw ("Vue build output missing index.html: " + $outDir)
    }
    $dest = Join-Path $XzsDir ("src\main\resources\static\" + $outName)
    if (Test-Path -LiteralPath $dest) { Remove-Item -LiteralPath $dest -Recurse -Force }
    New-Item -ItemType Directory -Path $dest -Force | Out-Null
    Copy-Item -Path (Join-Path $outDir '*') -Destination $dest -Recurse -Force
    Write-Step ("Synced " + $outDir + " -> " + $dest)
}

function Ensure-MavenWrapper([string]$Xzs) {
    $wrapperDir = Join-Path $Xzs '.mvn\wrapper'
    $wrapperJar = Join-Path $wrapperDir 'maven-wrapper.jar'
    $wrapperProps = Join-Path $wrapperDir 'maven-wrapper.properties'
    if (-not (Test-Path -LiteralPath $wrapperJar -PathType Leaf)) {
        Get-RemoteFile 'https://repo.maven.apache.org/maven2/org/apache/maven/wrapper/maven-wrapper/3.1.0/maven-wrapper-3.1.0.jar' $wrapperJar
    }
    if (-not (Test-Path -LiteralPath $wrapperProps -PathType Leaf)) {
        if (-not (Test-Path -LiteralPath $wrapperDir -PathType Container)) {
            New-Item -ItemType Directory -Path $wrapperDir -Force | Out-Null
        }
        $props = @(
            'distributionUrl=https://repo.maven.apache.org/maven2/org/apache/maven/apache-maven/3.9.9/apache-maven-3.9.9-bin.zip',
            'wrapperUrl=https://repo.maven.apache.org/maven2/org/apache/maven/wrapper/maven-wrapper/3.3.2/maven-wrapper-3.3.2.jar'
        ) -join "`r`n"
        [IO.File]::WriteAllText($wrapperProps, ($props + "`r`n"), (New-Object System.Text.UTF8Encoding($false)))
    }
}

$exitCode = 0
try {
    Write-Step ("RepoRoot " + $RepoRoot)
    Write-Step ("XzsDir   " + $XzsDir)
    Write-Step ("VueDir   " + $VueDir)
    Write-Step ("JarOut   " + $JarOut)

    if (-not (Test-Path -LiteralPath (Join-Path $XzsDir 'mvnw.cmd') -PathType Leaf)) { throw ("Missing mvnw.cmd in " + $XzsDir) }
    $javaExe = Join-Path $JavaHome 'bin\java.exe'
    if (-not (Test-Path -LiteralPath $javaExe -PathType Leaf)) { throw ("Missing java.exe under -JavaHome: " + $JavaHome) }

    if (-not $SkipFrontend) {
        Build-VueProject 'xzs-student'
        Build-VueProject 'xzs-admin'
    }

    if (-not $SkipMaven) {
        Ensure-MavenWrapper $XzsDir
        $prevJavaHome = $env:JAVA_HOME
        $prevPath = $env:PATH
        $env:JAVA_HOME = $JavaHome
        $env:PATH = (Join-Path $JavaHome 'bin') + ';' + $prevPath
        try {
            Invoke-Cmd $XzsDir 'mvnw.cmd -B -DskipTests clean package'
        } finally {
            if ($null -eq $prevJavaHome) { Remove-Item Env:JAVA_HOME -ErrorAction SilentlyContinue } else { $env:JAVA_HOME = $prevJavaHome }
            $env:PATH = $prevPath
        }
    }

    $builtJar = Join-Path $XzsDir 'target\xzs-3.9.0.jar'
    if (-not (Test-Path -LiteralPath $builtJar -PathType Leaf)) { throw ("Missing built jar: " + $builtJar) }
    $outDir = Split-Path -Parent $JarOut
    if (-not (Test-Path -LiteralPath $outDir -PathType Container)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }
    Copy-Item -LiteralPath $builtJar -Destination $JarOut -Force
    $jarItem = Get-Item -LiteralPath $JarOut
    $sha = Get-Sha256 $JarOut
    Write-Step ("JAR: " + $JarOut)
    Write-Step ("JAR_BYTES: " + $jarItem.Length)
    Write-Step ("JAR_SHA256: " + $sha)
    Write-Step 'BUILD-XZS OK'
} catch {
    $exitCode = 1
    Write-Host ("[build-xzs] ERROR: " + $_.Exception.Message) -ForegroundColor Red
    Write-Host ("[build-xzs] At: " + $_.InvocationInfo.PositionMessage) -ForegroundColor DarkYellow
}
exit $exitCode
