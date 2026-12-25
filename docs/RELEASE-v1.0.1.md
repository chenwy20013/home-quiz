# home-quiz v1.0.1 发布说明（干净 Win11 虚拟机验收缺陷修复）

- 发布分支：`chenwy2013/release-v1.0.1`
- 发布 tag：`v1.0.1`（annotated tag，本地创建，不 push）
- 基线提交：`4f3fffc`（v1.0.0 / main）
- 发布日期：2026-12-25
- 发布包：`D:\05 Project\home-quiz\release\home-quiz-1.0.1-win-x64.zip`（不纳入 Git）
- 上一版 `release\home-quiz-1.0.0-win-x64.zip` 保持不变（258,092,393 字节，SHA256 `26836204e3b4acaa832e9740b8dae60b767b9a890593754c813a2b945edb225b`）。

本版本基于项目测试工程师在干净 Windows 11 虚拟机（未安装 VC++ 2015–2022 Redistributable、公用网络、无防火墙规则）实测 v1.0.0 发现的 1 个 P0 阻断缺陷与 2 个 P1 体验缺陷，完成打包层与脚本层的根治修复，并重新打包、扩展冒烟断言后全部通过。

### 干净 Win11 虚拟机验收结论与 F1 补丁（2026-12-25 后续）

- 项目测试工程师在干净 Windows 11 虚拟机对 `855f48d` 构建的 v1.0.1 完成全量实测：三项专项修复（P0 内置 VC++ 运行库 DLL、P1 消除 PowerShell 端口探测防火墙弹窗、P1 消除 OpenJDK 防火墙弹窗）**全部实测 PASS**；T1–T8 全流程在最终有效轮**全部 PASS**。
- 在第 2 次干净快照冷启动中暴露 F1 健壮性竞态：冷启动（可能叠加 Defender 扫描）时 `mysqld.exe` 从启动到开始 InnoDB 初始化停滞约 88 秒；`Wait-MySqlListener` 默认 60 秒超时后进入 `catch`，旧逻辑仅在 `Get-ListenerAny` 找到端口监听者时才 `Stop-Process`，未监听时直接 `Remove-Item mysql-data`，导致后台仍在启动的 `mysqld.exe` 锁住 `#ib_16384_*.dblwr` 并报 InnoDB OS error 3，且残留半成品 `mysql-data` 阻塞下次双击启动。
- F1 修复（`xzs-local/Start-Xzs.ps1`）：
  1. `Wait-MySqlListener` 默认超时由 60 秒提高到 **180 秒**（3 分钟），首次启动等待时打印“请耐心等待、不要关闭窗口”的提示；
  2. 新增 `Stop-MySqlByDataDir([string]$TargetDataDir, $Process)`：通过 `Get-CimInstance Win32_Process -Filter "Name='mysqld.exe'"` 按命令行中的目标 `dataDir` 查找全部 `mysqld.exe`（不依赖端口监听，未监听也能杀），结束传入的包装进程树并最多等待 5 秒（200ms 轮询）确认退出；
  3. 首次初始化失败清理条件扩展为 `(-not $initCompleted)` 且（`$mysqlStartedByUs` 或 `$dataDir` 为本次新建）；清理顺序改为先 `Stop-MySqlByDataDir`，再对 `mysql-data` 最多重试 5 次（间隔 500ms）删除，并清理本次新建的 `mysql-root.ini` / `application-local.properties`；若最终仍有残留则列出路径并输出明确中文提示，请用户手动删除 `mysql-data` 后再双击重试，不再静默吞错；
  4. 未改动已验证通过的三项修复逻辑（内置运行库 DLL / 仅回环端口探测 / 先防火墙后 Web）。
- 配套文档微调（F3/F4）：`使用说明.txt` 将后续启动时间放宽为“一般只需十几秒到一分钟左右（电脑刚开机或首次被安全软件扫描时会稍慢，请耐心等待窗口显示就绪）”，并补充首次自动打开 Edge 出现欢迎引导页时点击‘在不使用你的数据情况下开始’的提示。
- `tools/smoke-test.ps1` 新增 3 项 F1 回归静态断言（`Wait-MySqlListener` 默认超时 `>=180`、首次启动耐心提示、初始化失败清理按 `Win32_Process`/`dataDir` 停止 `mysqld` 且带重试与手动删除提示），总断言数由 86 增至 **89**，全量实跑 **89/89 PASS**。

## 1. 缺陷 1（P0 阻断）：干净 Win11 缺少 VC++ 运行库导致 MySQL 系列二进制启动崩溃（`-1073741515` / `0xC0000135`）

### 根因

干净 Win11 的 `System32` 缺少 `vcruntime140.dll`、`vcruntime140_1.dll`、`msvcp140.dll`，`mysqld.exe` / `mysql.exe` / `mysqladmin.exe` / `mysqldump.exe` 启动时因 `STATUS_DLL_NOT_FOUND`（退出码 `-1073741515` / `0xC0000135`）立即崩溃；包内 Temurin JRE 11 的 `jre\bin` 已自带 app-local VC++ 运行库与 UCRT（含 `api-ms-win-crt-*`）。

### 打包层修复

- 新增 `tools/Pe-Imports.ps1`（纯 Windows PowerShell 5.1 实现的 PE32/PE32+ 导入表解析函数 `Get-PeImportedDlls`），不依赖 Python。
- `tools/build-release.ps1` 解压 MySQL 后实际解析 `mysqld.exe`、`mysql.exe`、`mysqladmin.exe`、`mysqldump.exe` 的 PE 导入表，逐项核对其全部非系统 DLL 依赖：
  - 已在 `mysql-8.4.13-winx64\bin\` 随 MySQL 自带的 4 个 DLL：`abseil_dll.dll`、`libcrypto-3-x64.dll`、`libprotobuf-lite.dll`、`libssl-3-x64.dll`；
  - Windows 系统 DLL（OS allowlist）：`KERNEL32.dll`、`USER32.dll`、`SHELL32.dll`、`ADVAPI32.dll`、`Secur32.dll`、`dbghelp.dll`、`RPCRT4.dll`、`WS2_32.dll`、`DNSAPI.dll`；
  - 其余非系统依赖全部从包内 `xzs-local\jre\bin\`（Temurin JRE 11.0.33.1+1，与 JRE 版本一致、随包合法分发）复制到 `xzs-local\mysql-8.4.13-winx64\bin\`，并校验复制前后 SHA256 一致。若任一非系统依赖在 `mysql\bin` / `jre\bin` / OS allowlist 中都无法解析，构建直接失败。
- 共复制 **17 个 DLL**（16 个直接被 4 个 MySQL 二进制导入的 VC++/UCRT DLL + 1 个配套 UCRT 基库 `ucrtbase.dll`）：

| DLL | 大小（字节） | SHA256（与 `jre\bin` 一致） |
|---|---:|---|
| `msvcp140.dll` | 575,056 | `a4c2229bdc2a2a630acdc095b4d86008e5c3e3bc7773174354f3da4f5beb9cde` |
| `vcruntime140.dll` | 119,888 | `02c6aa0e6e624411a9f19b0360a7865ab15908e26024510e5c38a9c08362c35a` |
| `vcruntime140_1.dll` | 49,640 | `7dd9aa02e271c68ca6d5f18d651d23a15d7259715af43326578f7dde27f37637` |
| `ucrtbase.dll` | 1,361,448 | `2e5fb14b7bf8540278f3614a12f0226e56a7cc9e64b81cbd976c6fcf2f71cbfb` |
| `api-ms-win-crt-conio-l1-1-0.dll` | 22,056 | `b762061b688aae679afe788904d2c9970f74a7dac98f3b42463d08f25e483d3f` |
| `api-ms-win-crt-convert-l1-1-0.dll` | 26,056 | `ebb2ae5535a64f65daeab8235585114fc9dd2cf1a49f5852d446250b998b6ae4` |
| `api-ms-win-crt-environment-l1-1-0.dll` | 22,080 | `17d63275d00bdd8670422b95bd264c532998e0a1b041079e54fce4b6b7a55819` |
| `api-ms-win-crt-filesystem-l1-1-0.dll` | 22,056 | `9a9e2a65a281644e368d0f272b95ba5f6b445d1c35910d06056c5ebeb77402db` |
| `api-ms-win-crt-heap-l1-1-0.dll` | 22,096 | `bab9ac3ec83e380ae51e4295ef3bf2c738627812d3a49d1e713661abbc8dc57a` |
| `api-ms-win-crt-locale-l1-1-0.dll` | 22,080 | `bd14c67ea28e21d6257ad780a37122c9b5773f69e693f5db6bffaee4d839526e` |
| `api-ms-win-crt-math-l1-1-0.dll` | 30,248 | `606d66d82db562ea7979179d06486a0f94d079941d26b80a1e2c49d29959df6f` |
| `api-ms-win-crt-multibyte-l1-1-0.dll` | 30,248 | `95f49efbe8107786733fa7c474025cf3fee0ac632f240367b296c736d06572aa` |
| `api-ms-win-crt-runtime-l1-1-0.dll` | 26,152 | `c5902934d026d7e15fbe9917d474f3322846a41a25e66f4b2b1f758801879f4b` |
| `api-ms-win-crt-stdio-l1-1-0.dll` | 26,168 | `a9c5a153d8c0286f9b41a2b1c65854ad9e6471b8755b7de87bae4470e60bcab6` |
| `api-ms-win-crt-string-l1-1-0.dll` | 26,176 | `25b8f83a7767211b11132775a0e27a45aa4ec8ab4e6572599f9c172ae3606b40` |
| `api-ms-win-crt-time-l1-1-0.dll` | 22,096 | `7c7f6393f06de11750adb09cc5698ae55cd9fb27b2e51e207286feb1b5b2b156` |
| `api-ms-win-crt-utility-l1-1-0.dll` | 21,952 | `d8ba5f17b9ffcbf3aeaf3fa1da226832d2fa90f81acce0cd669464e76ce434ac` |

- PE 导入表核验结果：`mysqld.exe` 28/28、`mysql.exe` 23/23、`mysqladmin.exe` 21/21、`mysqldump.exe` 21/21 条直接导入全部在 `mysql\bin` 或 OS allowlist 中解析；`mysql_pe_imports_resolved` 检查 `unresolved=0`（详见 `release\build-report.md`）。
- `CHECKSUMS.sha256` 在复制完成后生成，自动覆盖新增的 17 个 DLL（637 条 = 638 文件 − 自身）。

### 脚本层纵深防御

- `xzs-local\Start-Xzs.ps1`、`Stop-Xzs.ps1`、`Backup-Xzs.ps1` 启动时调用 `Add-JreBinToPath`：若 `xzs-local\jre\bin` 存在，将其规范化为绝对路径并前置写入当前进程 `$env:PATH`（去重，保留原 PATH 顺序）；确保 `mysqld.exe` / `mysql.exe` / `mysqladmin.exe` / `mysqldump.exe` 在开发目录未打包或独立调用场景也可加载运行库。
- `Start-Xzs.ps1` 新增 `Get-MySqlExitHint`：当 `mysqld.exe` / `mysql.exe` 退出码为 `-1073741515`（`0xC0000135` / `3221225781`）时，在所有 MySQL 启动/初始化/导入/校验/建账号失败信息中附加中文提示：缺少 VC++ 运行库 DLL，请确认发布包完整解压且 `xzs-local\mysql-8.4.13-winx64\bin` 与 `xzs-local\jre\bin` 完整。

## 2. 缺陷 2（P1 体验）：端口探测绑定 `0.0.0.0` 触发多余的 Windows 防火墙对 PowerShell 的拦截弹窗

### 根因与修复（`xzs-local\Start-Xzs.ps1`）

- 根因：`Find-FreePort` 曾以 `[System.Net.IPAddress]::Any`（`0.0.0.0`）创建 `TcpListener`，在 `powershell.exe` 中必然触发 Windows 防火墙“是否允许 Windows PowerShell 访问公用/专用网络”弹窗。
- 修复：`Test-PortFree` 先用 `Get-ListenerAny $Port`（`Get-NetTCPConnection -LocalPort $Port -State Listen` 及 `IPGlobalProperties.GetActiveTcpListeners()`）确认任意本地地址未被占用，再用 `TcpListener([System.Net.IPAddress]::Loopback, $Port)`（仅 `127.0.0.1`）做本地可绑定校验；`Find-FreePort` 移除 `-Address` 参数，所有调用处均不再传入 `IPAddress.Any`（脚本中 `IPAddress]::Any` / `IPAddress::Any` 出现次数为 0）。

## 3. 缺陷 3（P1 体验）：先启动 Java 后配防火墙导致额外 `OpenJDK Platform binary` 弹窗

### 根因与修复

- 根因：v1.0.0 先 `Start-WebProcess` 启动监听 `0.0.0.0` 的 `java.exe`，再调用 `Ensure-Network.ps1`，用户会先看到 OpenJDK 防火墙弹窗，再看到 `Windows PowerShell` 的 UAC 弹窗。
- `Start-Xzs.ps1` 调整顺序：无论首次初始化分支还是已初始化重启分支，只要未指定 `-SkipFirewall`，都在确定 `$webPort`、解析 `$java` 后，于调用 `Start-WebProcess` **之前**直接执行 `Invoke-FirewallEnsure -Port $webPort -JavaPath $java`，并用 `Show-FirewallResult` 输出结果；已初始化且 Web 已在运行时同样执行检查/修补规则。UAC 点“否”或配置失败仍只打印黄色手动指引并继续启动 Web（不阻断本机服务）。
- `Ensure-Network.ps1`：
  - 新增可选参数 `[string]$JavaPath = ''`（不传时保持向后兼容）；
  - 顺序改为：**先将 `Public` 网络配置切换为 `Private`** → 清理旧 `home-quiz Web *` 规则 → 创建唯一新规则 `home-quiz Web <端口>`（`Inbound / Allow / TCP / LocalPort <端口> / Profile Private / Enabled True`）；
  - 当 `$JavaPath` 对应文件存在时，创建规则同时指定 `-Program $javaFull`（仅允许当前包内 `java.exe`），并通过 `Get-NetFirewallApplicationFilter` 校验规则的 `Program` 与当前 `java.exe` 完整路径一致，否则报错；`JavaPath` 无效时回退为不绑定程序的端口规则；
  - 防火墙规则仍只放行 Web TCP 端口，不开放 MySQL 端口；结果仍写入 `logs\network-result.txt`。
- `Start-Xzs.ps1` 的 `Test-FirewallReady` 增加 `[string]$JavaPath = ''` 参数：传入有效 `JavaPath` 时同时用 `Get-NetFirewallApplicationFilter` 校验已有规则的 `Program` 与当前包内 `java.exe` 完整路径一致；用户移动整个安装目录后路径变化会自动判定为未就绪并触发 `Ensure-Network.ps1` 更新规则。

## 4. 版本、打包与冒烟更新

- `tools/build-release.ps1` 默认 `-Version` 升级为 `1.0.1`，生成包内 `VERSION` 为 `home-quiz 1.0.1`；新增 `tools/Pe-Imports.ps1` 并在 `build-report.md` 增加 VC++ 运行库清单/PE 导入核验报表。
- `docs/release/使用说明.txt` 更新版本与目录提示（`home-quiz v1.0.1`、`home-quiz-1.0.1-win-x64.zip`、`D:\home-quiz-1.0.1`）；`docs/release/xzs-SOURCE-OFFER.txt` 更新为 1.0.1；`README.md` 增加 v1.0.1 说明。
- `tools/smoke-test.ps1` 保留原有 75 项断言，新增 11 项 v1.0.1 专项断言与 3 项 F1 回归断言（共 **89 项**）：PE 导入表解析与依赖解析、17 个运行库 DLL 齐全且与 JRE 哈希一致、`ucrtbase.dll` 一致性、极简 PATH 下 4 个 MySQL 二进制 `--version`、`Start-Xzs.ps1` 禁止 `IPAddress.Any` 与仅回环探测、防火墙先于 Web 启动、缺少 VC++ 运行库错误提示、3 个脚本 PATH 前置、`Ensure-Network.ps1` 顺序/Program 契约、全部包内 `.ps1` 在 Windows PowerShell 5.1 下解析 0 错误；以及 F1 的默认超时 `>=180`、首次启动耐心提示、按 `Win32_Process`/`dataDir` 清理失败初始化等断言。另将打包脚本的启动/停止/备份及 4 个 `--version` 检查统一在子进程 `PATH=C:\Windows\System32` 极简环境下执行（脚本内部自行前置 `jre\bin`），验证不依赖外部 PATH 工具或 Python/PS7。

## 5. 构建与冒烟结果（2026-12-25 实际执行）

### 发布包

- Zip：`D:\05 Project\home-quiz\release\home-quiz-1.0.1-win-x64.zip`（F1 补丁后重新构建，覆盖旧 v1.0.1 zip）
- 大小：**259,136,089 字节（247.13 MB）**
- SHA256：**`b95741624c5efbb74dc5b4d0d4c94e60d795c87525305d459f46c98a735df321`**
- 文件数：**638**（v1.0.0 的 621 + 新增 17 个运行库 DLL）；条目均以 `/` 分隔位于 `home-quiz-1.0.1/` 下，中文文件名 UTF-8 保持正常
- Staging：`release\staging\home-quiz-1.0.1\`，**751,734,167 字节（716.91 MB）**，638 文件，`CHECKSUMS.sha256` 637 条
- 构建断言全部 PASS：4 个输入资产 SHA256 匹配、PE 导入 0 未解析、禁止项 0、个人路径泄漏扫描 17 文件 0 命中、ps1 BOM/CRLF 与 cmd ASCII 契约 0 问题、必需文件 29 项齐全、zip 全量解压往返 638 文件 0 不一致
- 报告：`D:\05 Project\home-quiz\release\build-report.md`

### 冒烟测试（`release\smoke-report.md`）

- 结果：**PASS（89 通过 / 0 失败）**；Windows PowerShell 5.1.26100.10248；`Expand-Archive` 解压 zip 到 `C:\Users\Public\hq-smoke-*` 独立 ASCII 临时目录，使用 19000/19080 高位端口，结束后清理临时目录（主环境 3308/8000 与主 `mysql-data` 未触碰）。
- v1.0.1 新增 14 项断言实测（11 项专项 + 3 项 F1 回归）：

| 断言 | 结果 | 实测详情 |
|---|---|---|
| `mysql_binaries_pe_import_tables_parsed` | PASS | binaries=4, parsed=4, errors=0 |
| `mysql_pe_non_system_imports_resolved` | PASS | unresolved=0；MySQL 自带 4 个 DLL；来自 `jre\bin` 的运行库 16 个 |
| `mysql_vc_runtime_dlls_complete_and_match_jre` | PASS | runtimeDlls=16；`msvcp140.dll`/`vcruntime140.dll`/`vcruntime140_1.dll` 齐全；`api-ms-win-crt-*` 13 个；SHA256 不一致 0 |
| `mysql_ucrtbase_dll_present_and_matches_jre` | PASS | `ucrtbase.dll` 位于 `mysql\bin` 且哈希与 `jre\bin` 相同 |
| `mysql_binaries_minimal_path_version_exit0` | PASS | 子进程 PATH 仅 `C:\Windows\System32`：`mysqld.exe` exit=0 Ver 8.4.13；`mysql.exe` exit=0 Ver 8.4.13；`mysqladmin.exe` exit=0 Ver 8.4.13；`mysqldump.exe` exit=0 Ver 8.4.13 |
| `start_script_port_probe_no_any_bind` | PASS | `IPAddress.Any=False`；`Find-FreePort -Address=False`；仅回环 `TcpListener` 校验=True |
| `start_script_firewall_before_start_web_process` | PASS | 防火墙调用行 673,719 均早于 Web 启动行 679,735，顺序成立 |
| `start_script_missing_vc_runtime_error_hint` | PASS | 覆盖 `-1073741515` / `0xC0000135` 中文提示（含 `mysql-8.4.13-winx64\bin` / `jre\bin` 指引） |
| `launcher_scripts_prepend_jre_bin_to_path` | PASS | `Start-Xzs.ps1` / `Stop-Xzs.ps1` / `Backup-Xzs.ps1` 均定义并调用 `Add-JreBinToPath`（去重前置） |
| `ensure_network_public_first_program_rule` | PASS | `-JavaPath`=True、`-Program $javaFull`=True、`Get-NetFirewallApplicationFilter`=True、顺序 Public→清理旧规则→新建规则=True |
| `package_ps1_parse_windows_powershell_51` | PASS | runnerPS=5.1.26100.10248，包内 4 个 `.ps1` 解析错误 0 |
| `start_script_mysql_wait_timeout_ge_180` | PASS | Wait-MySqlListener 默认 TimeoutSec=180（要求 >=180） |
| `start_script_first_init_patience_hint` | PASS | 首次启动输出“请耐心等待 / 3 分钟 / 不要关闭窗口”提示 |
| `start_script_init_failure_cleanup_by_datadir` | PASS | Stop-MySqlByDataDir=True、Win32_Process=True、dataDirMatch=True、cleanupCall=True、noListenerOnly=True、retry5=True、manualHint=True |

- 原有 75 项全部通过（子进程同样在极简 PATH 下运行打包脚本）：首次启动退出码 0 且来源 `seed\xzs-seed.sql`；配置无 BOM、`server.address=0.0.0.0`、`server.port=19000`、JDBC `127.0.0.1:19080/xzs`；mysqld 仅 `127.0.0.1:19080`、java 为包内 JRE 监听 `0.0.0.0:19000`；本机与局域网 `192.168.2.12:19000` 的 `/student/index.html`、`/admin/index.html` 均 HTTP 200（len 3237 / 4827）；题库 2396（生物 1000 / 化学 1396）、试卷 121（50/71）、用户 2、表 13、入卷 2396 且无遗漏重复、运行表全空；admin/student 登录 HTTP 200 code=1，学生可见 121 卷；幂等重启配置哈希/mtime/PID 不变；备份 45,766,826 字节且包含 `CREATE TABLE` / `INSERT INTO` 及 `USE xzs` 语句；停止端口释放且残留 0；停止后再启动无重导库、HTTP 200、数据仍在（2396/2/事件 2）；最终停止与重复停止均退出 0。

## 6. 干净 Win11 验收进展与后续复测重点

- 已由项目测试工程师在干净 Win11 虚拟机完成（`855f48d` 构建的 v1.0.1）：三项专项修复（VC++ 运行库 DLL、消除 PowerShell 防火墙弹窗、消除 OpenJDK 防火墙弹窗）**全部实测 PASS**；T1–T8 全流程在最终有效轮**全部 PASS**。
- 本轮 F1 补丁修改了 `Start-Xzs.ps1` 的等待超时与失败清理逻辑并重新打包；脚本语法解析与 89 项自动化冒烟全部 PASS，但仍建议在干净 VM 冷启动场景复测以下内容：

1. **F1 冷启动与失败清理复测（干净 Win11 快照，建议叠加 Defender 首扫）**：首次双击 `启动家庭刷题.cmd` 应最多等待 180 秒，窗口显示“请耐心等待……最长等待约 3 分钟”提示，不再在 60 秒时误判超时；冷启动缓慢时最终能完成初始化并显示地址。若人为制造初始化失败/超时，确认 `mysqld.exe`（即使尚未监听端口）被按 `dataDir` 杀干净、`mysql-data` 重试删除成功且无残留阻塞下次启动；若仍无法清理，窗口应明确列出残留路径并提示手动删除 `mysql-data` 后再双击重试。
   - 自动化限制说明：本次自动化冒烟所在开发机 `System32` 自带 `vcruntime140/140_1/msvcp140/ucrtbase`，即使将子进程 PATH 限制为 `C:\Windows\System32`，Windows DLL 搜索仍会命中系统目录；缺库场景的自动证据是 PE 导入表全覆盖 + 17 个 app-local DLL 与 JRE 哈希一致 + 目录内文件存在，最终确认以项目测试工程师在干净 VM 的实测为准。
2. **真实 UAC / 防火墙弹窗体验（已在干净 VM 实测 PASS，可在不同网络环境继续抽测）**：首次启动先出现 UAC 询问，同意后规则 `home-quiz Web <端口>` 绑定当前 `java.exe` 且仅专用网络；不再出现多余的 Windows PowerShell 端口绑定弹窗与 OpenJDK 弹窗；点“否”时只打印手动指引并继续本机启动；Public→Private 切换正常；移动整个目录后重新启动会触发规则更新。
3. **真实 Pad / 手机浏览器访问、作答交卷、查看解析；电脑重启后再启动；笔记本休眠策略；访客 Wi-Fi/AP 隔离场景；真实鼠标双击 `.cmd` 与 Edge 首次欢迎引导页提示（同 v1.0.0 待验收项）。**

## 7. 已知残留风险与边界

- 本版修复未改变 v1.0.0 的其余安全边界：HTTP 明文、同 Wi-Fi 可访问管理端、上游开放学生注册接口、上游 jar 未修改、`mysql-root.ini`/`application-local.properties`/`初始账号密码.txt` 含明文凭据、家庭自用不公开传播与 AGPLv3 合规要求（见 `docs/RELEASE-v1.0.0.md` 第 6 节）。
- 防火墙规则 `-Program` 绑定 `java.exe` 的绝对路径：移动安装目录后首次启动会重新请求管理员权限更新规则；这是预期行为，但会增加一次 UAC 提示。
- 自动化未实际提权修改防火墙、未真正切换网络配置；相关代码经过语法解析、静态契约断言及项目测试工程师的干净 VM 实测，不同 Windows/网络环境仍建议抽测。
- 冷启动等待上限已提高到 180 秒；极端慢盘或安全软件长时间阻塞超过 180 秒时仍会超时失败，但失败清理现会先按 `dataDir` 清理 `mysqld.exe` 并重试删除残留，无法删除时会明确提示手动处理。F1 补丁的冷启动场景尚待干净 VM 最终复测确认。
