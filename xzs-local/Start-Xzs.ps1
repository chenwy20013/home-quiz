$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$repo = [IO.Path]::GetFullPath((Join-Path $root '..\xzs-mysql'))
$mysqlHome = Join-Path $root 'mysql-8.4.13-winx64'
$mysqlServer = Join-Path $mysqlHome 'bin\mysqld.exe'
$mysqlClient = Join-Path $mysqlHome 'bin\mysql.exe'
$java = 'C:\Program Files\Android\Android Studio\jbr\bin\java.exe'
$jar = Join-Path $repo 'docker\release\xzs-3.9.0.jar'
$sql = Join-Path $repo 'sql\xzs-mysql.sql'
$data = Join-Path $root 'mysql-data'
$logs = Join-Path $root 'logs'
$config = Join-Path $root 'application-local.properties'
$mysqlPort = 3308
$webPort = 8000

function Get-Listener([int]$port) {
    Get-NetTCPConnection -LocalAddress '127.0.0.1' -LocalPort $port -State Listen -ErrorAction SilentlyContinue |
        Select-Object -First 1
}

function Wait-Listener([int]$port, [Diagnostics.Process]$process, [string]$log) {
    for ($i = 0; $i -lt 30; $i++) {
        if (Get-Listener $port) { return }
        if ($process.HasExited) { throw "Process exited. See $log" }
        Start-Sleep -Seconds 1
    }
    throw "Port $port did not open. See $log"
}

New-Item -ItemType Directory -Path $logs -Force | Out-Null
foreach ($path in $mysqlServer, $mysqlClient, $java, $jar, $sql) {
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw "Missing dependency $path" }
}

$db = Get-Listener $mysqlPort
if ($db -and (Get-Process -Id $db.OwningProcess).Path -ne $mysqlServer) {
    throw "Port $mysqlPort belongs to a different process"
}

$installed = Test-Path -LiteralPath $config
if (!$installed) {
    if ($db -or (Test-Path -LiteralPath $data)) { throw "Existing database without application configuration" }
    & $mysqlServer --initialize-insecure --console "--basedir=$mysqlHome" "--datadir=$data" 2> (Join-Path $logs 'mysql-init.log')
    if ($LASTEXITCODE -ne 0) { throw 'MySQL initialization failed' }
}

if (!$db) {
    $dbError = Join-Path $logs 'mysql-stderr.log'
    $proc = Start-Process -FilePath $mysqlServer -ArgumentList @(
        '--console', ('--basedir="{0}"' -f $mysqlHome), ('--datadir="{0}"' -f $data),
        '--bind-address=127.0.0.1', "--port=$mysqlPort", '--mysqlx=0'
    ) -WorkingDirectory $root -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $logs 'mysql-stdout.log') -RedirectStandardError $dbError
    Wait-Listener $mysqlPort $proc $dbError
}

if (!$installed) {
    $rootPassword = [Security.Cryptography.RandomNumberGenerator]::GetHexString(40)
    $appPassword = [Security.Cryptography.RandomNumberGenerator]::GetHexString(40)
    $sqlPath = $sql.Replace('\', '/')
    @"
SOURCE $sqlPath
CREATE USER 'xzs_app'@'127.0.0.1' IDENTIFIED BY '$appPassword';
GRANT SELECT, INSERT, UPDATE, DELETE ON xzs.* TO 'xzs_app'@'127.0.0.1';
ALTER USER 'root'@'localhost' IDENTIFIED BY '$rootPassword';
"@ | & $mysqlClient --host=127.0.0.1 "--port=$mysqlPort" --user=root --protocol=TCP --default-character-set=utf8mb4
    if ($LASTEXITCODE -ne 0) { throw 'Official MySQL seed import failed' }
    @"
[client]
host=127.0.0.1
port=$mysqlPort
user=root
password=$rootPassword
"@ | Set-Content -LiteralPath (Join-Path $root 'mysql-root.ini') -Encoding utf8
    $logPath = $logs.Replace('\', '/')
    @"
spring.datasource.url=jdbc:mysql://127.0.0.1:$mysqlPort/xzs?useSSL=false&useUnicode=true&serverTimezone=Asia/Shanghai&characterEncoding=UTF-8&allowPublicKeyRetrieval=true
spring.datasource.username=xzs_app
spring.datasource.password=$appPassword
logging.path=$logPath
server.address=127.0.0.1
server.port=$webPort
"@ | Set-Content -LiteralPath $config -Encoding utf8
}

$web = Get-Listener $webPort
if ($web) {
    $command = (Get-CimInstance Win32_Process -Filter "ProcessId=$($web.OwningProcess)").CommandLine
    if ($command -notlike "*$jar*") { throw "Port $webPort belongs to a different process" }
} else {
    $webError = Join-Path $logs 'web-stderr.log'
    $settings = ConvertFrom-StringData (Get-Content -LiteralPath $config -Raw)
    $environment = @{
        SPRING_DATASOURCE_URL = $settings.'spring.datasource.url'
        SPRING_DATASOURCE_USERNAME = $settings.'spring.datasource.username'
        SPRING_DATASOURCE_PASSWORD = $settings.'spring.datasource.password'
        LOGGING_PATH = $settings.'logging.path'
        SERVER_ADDRESS = $settings.'server.address'
        SERVER_PORT = $settings.'server.port'
    }
    $proc = Start-Process -FilePath $java -ArgumentList @(
        '-Duser.timezone=Asia/Shanghai', '-jar', ('"{0}"' -f $jar), '--spring.profiles.active=prod'
    ) -Environment $environment -WorkingDirectory $root -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $logs 'web-stdout.log') -RedirectStandardError $webError
    Wait-Listener $webPort $proc $webError
}
"Student: http://127.0.0.1:$webPort/student"
"Admin:   http://127.0.0.1:$webPort/admin"

