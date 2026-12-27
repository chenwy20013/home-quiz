# home-quiz v1.0.2 发布说明（防火墙降级与失败清理加固）

- 发布分支：`chenwy2013/release-v1.0.2`
- 发布 tag：`v1.0.2`（annotated tag，本地创建，不 push）
- 基线提交：`f3a4ab3e0eeaaf681c556cb6152c48d4f981206a`（`main` / v1.0.1）
- 发布日期：2026-12-27
- 发布包：`D:\05 Project\home-quiz\release\home-quiz-1.0.2-win-x64.zip`（本机构建产物，不纳入 Git）
- 验收状态：已通过项目测试工程师独立黑盒盲测（AC 4/4、EDGE 7/7、两轮 Windows PowerShell 5.1 103 项独立冒烟全绿，P0/P1/P2 缺陷均为 0）及项目架构师终审，已合入 `main` 并打本地 tag `v1.0.2`。

## 1. 缺陷修复

### 1.1 P1：防火墙与公用网络降级误判

- **问题**：已有防火墙规则且当前网络为 Public 时，用户取消 UAC 后 `Invoke-FirewallEnsure` 仍因“规则已存在”返回 `configured`；`Ensure-Network.ps1` 在 Public→Private 自动切换失败时仍写 `STATUS=OK`，失败告警被隐藏窗口吞掉。
- **修复**：
  - `xzs-local/Ensure-Network.ps1`：规则创建并校验通过后，若仍有 Public 网络切换失败，写 `STATUS=PARTIAL`（不写 `OK`），`MESSAGE` / `ERROR` 均包含失败网络名与“手动将 Wi-Fi 改为专用网络”的提示，退出码仍为 0 不阻断本机启动；仅当规则校验通过且无失败网络时写 `STATUS=OK`。
  - `xzs-local/Start-Xzs.ps1` 的 `Invoke-FirewallEnsure`：提权调用后重新核验 `Test-FirewallReady` 与 `Test-HasPublicProfile`；仅当 `(STATUS=OK 或规则已就绪) 且无 Public 网络 且 STATUS≠PARTIAL` 才返回 `configured`。规则已就绪但仍为 Public 或返回 `PARTIAL` 时返回 `partial` 并携带非空 `Detail`（优先 `ERROR` / `MESSAGE` / 提权错误，否则给出公用网络未切换提示）；其余返回 `failed`。
  - `Show-FirewallResult`：`partial` 状态输出全黄色提示，明确说明“防火墙规则已就绪，但当前网络仍为公用网络（可能取消了管理员授权或自动切换失败），Pad 可能无法访问”，列出在 Windows 设置中把当前 Wi-Fi 改为“专用网络”的步骤并输出 `Detail`；`failed` 保持原有完整黄色手动指引；两者均不阻断本机 Web 启动。

### 1.2 P1：进程命令行路径边界匹配与 MySQL 失败清理

- **问题**：`Test-CommandLineHasPath` 仅做不区分大小写的子串匹配，`...\mysql-data` 会误匹配 `...\mysql-data-v2`、`...\mysql-data2`、`...\mysql-data_bak` 或子目录，存在误杀其他 MySQL 实例的风险；`Stop-MySqlByDataDir` 吞掉停止失败并直接记入已停止列表，超时后也可能假成功返回。
- **修复**：
  - `xzs-local/Start-Xzs.ps1` 与 `xzs-local/Stop-Xzs.ps1`：`Test-CommandLineHasPath` 规范化为 `/`、忽略大小写并去掉目标路径尾部 `/`，要求前边界为串首 / 空白 / `"` / `'` / `=`，后边界为串尾 / 空白 / `"` / `'`（或紧跟单个 `/` 再接上述边界或串尾）；拒绝同前缀与子路径误匹配。
  - `xzs-local/Start-Xzs.ps1` 的 `Stop-MySqlByDataDir`：仅在 `Refresh()` 后 `HasExited` 为真时才把包装进程 PID 记入已停止列表；MySQL 进程在下一轮快照确认消失后才计入；每轮轮询只查询一次 `Win32_Process`；5 秒超时后仍有匹配 `mysqld.exe` 或包装进程未退出时抛出含残留 PID 的中文异常，由外层 `catch` 写入 `$residualItems` 并打印黄色手动清理指引。

### 1.3 P2：预先存在空 `mysql-data` 的首启失败清理与退出码位宽

- **问题**：用户预先创建空 `xzs-local\mysql-data` 后首次初始化失败时，旧清理条件只覆盖“本次新建目录”或“已启动 MySQL”，不会清理该空目录及半成品；`Get-MySqlExitHint` 参数为 `[int]`，无符号退出码 `3221225781` 会触发位宽溢出。
- **修复**：
  - `xzs-local/Start-Xzs.ps1` 主流程入口记录 `$dataDirExistedBefore` 与 `$dataDirWasEmptyBefore`（目录存在且 `Get-ChildItem -Force` 为空）；首次初始化失败清理条件扩展为 `(-not $initCompleted) -and ($mysqlStartedByUs -or $dataDirCreatedByUs -or $dataDirWasEmptyBefore)`。
  - 清理时仅在 `mysql-data` 存在时调用 `Stop-MySqlByDataDir`，清理本次新建的 `mysql-root.ini` / `application-local.properties`，并最多重试 5 次删除 `mysql-data`；仍有残留时保留原黄色手动删除提示。
  - `Get-MySqlExitHint([int64]$ExitCode)`：`-1073741515` 与 `3221225781` 均返回缺少 VC++ 运行库的中文提示且不溢出；`1` 返回空串。

### 1.4 P2：合规文档、冒烟回归与版本更新

- `docs/release/xzs-SOURCE-OFFER.txt` 升至 `1.0.2`，在 MySQL 说明中披露：`xzs-local\mysql-8.4.13-winx64\` 除移除 `*.pdb` 外，另在 `bin\` 目录附带从包内 Temurin JRE（`xzs-local\jre\bin\`）复制的 17 个 Microsoft VC++/UCRT 运行库 DLL 以支持干净 Windows 启动，MySQL 主程序未修改。
- `docs/release/使用说明.txt` 更新为 v1.0.2，压缩包与解压目录示例同步为 `home-quiz-1.0.2`。
- `tools/build-release.ps1` 默认 `-Version` 升级为 `1.0.2`；`launcher_encoding_contract` 补强为实际检查包内 4 个 `.ps1` 的 UTF-8 BOM、无裸 LF 与 Windows PowerShell AST 解析 0 错误，`.cmd` 保持纯 ASCII 无 BOM。
- `tools/smoke-test.ps1` 移除版本硬编码（标题、PackageDir 目录、报告），修复 `Add-JreBinToPath` 恒真断言（要求存在独立调用行，定义未调用或删除调用均判失败），并新增 v1.0.2 隔离回归断言（详见第 3 节）。

## 2. 构建与发布包（2026-12-27 实际执行）

- 构建命令（Windows PowerShell 5.1）：
  `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-release.ps1 -Version 1.0.2 -OutDir "D:\05 Project\home-quiz\release" -AssetsRoot "D:\05 Project\home-quiz"`
- 构建结果：`BUILD OK`，退出码 0。
- 发布包：`D:\05 Project\home-quiz\release\home-quiz-1.0.2-win-x64.zip`
  - 大小：**259,137,821 字节（247.13 MB）**
  - SHA256：**`897f1bcf6f3ee0ded69ac0f92ea8d1375686753a6edb483cd84020639a0d1b83`**
  - 文件数：**638**，条目均以 `/` 分隔位于 `home-quiz-1.0.2/` 下，中文文件名 UTF-8 正常
- Staging：`release\staging\home-quiz-1.0.2\`，**751,741,437 字节（716.92 MB）**，638 个文件，`CHECKSUMS.sha256` 637 条
- 构建断言全部 PASS：
  - 4 个输入资产 SHA256 匹配（`xzs-3.9.0.jar`、MySQL zip、Temurin JRE zip、种子 SQL）；
  - 4 个 MySQL 二进制 PE 导入 0 未解析，从 `jre\bin` 复制 17 个运行库 DLL 且逐个校验 SHA256；
  - 禁止项 0 命中（检查时 637 文件 / 123 目录）；个人路径泄漏扫描 17 个文本文件 0 命中；
  - 编码契约 0 问题（`.ps1` BOM + CRLF + PS5.1 解析，`.cmd` ASCII 无 BOM）；
  - 必需文件 29 项齐全；zip 条目 638、全量解压往返 638 文件 0 不一致。
- 既有发布包保持不变：
  - `home-quiz-1.0.0-win-x64.zip`：258,092,393 字节，SHA256 `26836204e3b4acaa832e9740b8dae60b767b9a890593754c813a2b945edb225b`
  - `home-quiz-1.0.1-win-x64.zip`：259,136,089 字节，SHA256 `b95741624c5efbb74dc5b4d0d4c94e60d795c87525305d459f46c98a735df321`

## 3. 冒烟测试（`release\smoke-report.md`）

- 运行命令（Windows PowerShell 5.1）：
  `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\smoke-test.ps1 -ZipPath "D:\05 Project\home-quiz\release\home-quiz-1.0.2-win-x64.zip" -CredentialsPath "D:\05 Project\home-quiz\build-artifacts\seed\seed-credentials.json" -ReportPath "D:\05 Project\home-quiz\release\smoke-report.md" -UseExpandArchive`
- 结果：**PASS（103 通过 / 0 失败 / 103 项断言）**，退出号 0；Windows PowerShell 5.1.26100.10248；`Expand-Archive` 解压至独立 ASCII 临时目录，使用高位端口 `19000/19080`，结束后进程残留 0、临时目录已清理；未触碰主工作区 `xzs-local\mysql-data`、端口 `3308/8000` 或宿主机真实防火墙。
- 全流程实测：首次启动使用 `seed\xzs-seed.sql` 退出码 0；题库 2396（生物 1000 / 化学 1396）、试卷 121（生物 50 / 化学 71）、账号 2；admin/student 登录 API HTTP 200 且 `code=1`；幂等重启配置哈希/mtime/PID 不变；备份文件 45,766,826 字节且包含 `CREATE TABLE` / `INSERT INTO` / `USE xzs`；停止后端口释放、残留进程 0；停止后重启数据保持；最终停止与重复停止退出码 0。
- 新增 14 项 v1.0.2 回归断言实测全部 PASS（总断言数由 89 增至 103）：

| 断言 | 覆盖 | 实测摘要 |
|---|---|---|
| `ensure_network_partial_protocol_on_switch_failure` | EDGE-02 | 桩测 `Ensure-Network.ps1`：模拟 Public 网络 `HomeWiFi` 切换失败，退出码 0、`STATUS=PARTIAL`，`MESSAGE`/`ERROR` 均含网络名与手动切专用提示 |
| `firewall_public_cancel_uac_returns_partial_yellow_guidance` | EDGE-01 | 桩测已有规则 + Public + 取消 UAC：返回 `partial`、`Detail` 非空、`Show-FirewallResult` 全黄色输出并含手动切专用步骤与 `Detail` |
| `firewall_partial_protocol_result_shows_detail_and_manual_steps` | EDGE-02 | 桩测 `STATUS=PARTIAL` 协议结果：返回 `partial`，黄色输出含失败网络名、手动步骤与 `Detail` |
| `cmdline_path_boundary_exact_start` / `cmdline_path_boundary_exact_stop` | EDGE-03 | Start/Stop 的 `Test-CommandLineHasPath` 各跑 11 组用例全过：精确目标与尾斜杠为真，`-v2`/`2`/`_bak`/子路径/错前边界为假 |
| `mysql_stop_confirms_exit_and_single_process_query` | EDGE-04 | 桩测 mysqld 43210 与包装进程 40001 关闭后均确认记入；轮询查询 2 次；函数内 `Win32_Process` 查询仅 1 处 |
| `mysql_stop_timeout_throws_residual_pids` | EDGE-04 | 桩测进程拒绝退出：5 秒后抛中文超时异常，含残留 PID 43211 与包装 PID 40001，不返回假成功 |
| `mysql_exit_hint_int64_signed_unsigned` | EDGE-06 | `-1073741515` 与 `[int64]3221225781` 均返回缺 VC++ 提示且含 `0xC0000135`，`1` 返回空串，无溢出 |
| `first_start_empty_mysql_data_init_failure_cleanup` | EDGE-05 | 隔离假包预建空 `mysql-data`，假 `mysqld.exe` 写入半成品后退出码 1：Start 退出码 1，数据目录/配置文件清理，输出含清理与初始化失败提示 |
| `add_jre_bin_assertion_not_vacuous` | EDGE-07 | 三份真实启动脚本“定义+调用”通过；删除调用行或仅有定义均被判定失败 |
| `package_ps1_bom_crlf_ps51_contract`、`repo_modified_ps1_bom_crlf_ps51_contract`、`package_cmd_ascii_no_bom` | AC-04 | 包内 4 个 `.ps1` 与仓库 5 个修改 `.ps1` BOM+CRLF+PS5.1 解析 0 问题；包内 6 个 `.cmd` 纯 ASCII 无 BOM |
| `package_docs_version_and_dll_disclosure_102` | AC-03 | 包内 `VERSION=home-quiz 1.0.2`，使用说明为 1.0.2 且无 1.0.1 残留，SOURCE-OFFER 披露 17 个 VC++/UCRT DLL 与 MySQL 未修改 |

## 4. 待人工/干净机验收与已知限制

- 自动化冒烟对真实防火墙与 UAC 路径使用 `-SkipFirewall` 跳过；EDGE-01/02 通过隔离桩测验证脚本行为，**未修改宿主机真实防火墙或网络配置**。建议在干净 Windows 11 虚拟机（已有旧规则、当前 Wi-Fi 为公用网络）复测：
  1. 取消 UAC：不误报配置成功，窗口出现黄色“防火墙规则已就绪，但当前网络仍为公用网络”提示与手动将 Wi-Fi 设为专用网络的步骤，且继续启动本机 Web；
  2. 同意 UAC 但 Public→Private 切换失败：出现上述黄色提示，`logs\network-result.txt` 为 `STATUS=PARTIAL`，包含失败网络名；
  3. 真实 Pad 通过同一专用 Wi-Fi 访问学生端、登录、作答与交卷（同 v1.0.1 待人工项）。
- EDGE-05 的自动证据为隔离假包中的假 `mysqld.exe` 失败路径；真实 MySQL 首次初始化失败（如磁盘权限）及 180 秒冷启动超时清理仍建议在干净虚拟机复测。
- 本版未改变 v1.0.0/v1.0.1 的其他边界与残余风险：HTTP 明文、同 Wi-Fi 可访问管理端、上游开放学生注册接口、上游 jar 未修改、`mysql-root.ini`/`application-local.properties`/`初始账号密码.txt` 含明文凭据、AGPLv3 合规要求，以及防火墙 `-Program` 绑定当前 `java.exe` 绝对路径导致移动目录后首次启动会增加一次 UAC 提示；详见 `docs/RELEASE-v1.0.0.md` 与 `docs/RELEASE-v1.0.1.md`。
- 未重建种子库；未修改 `tools/build_seed.py`、`scratch/*.py`、`tools/Pe-Imports.ps1`、`*.cmd`、`Check-GoStatus.*` 或 `docs/handoff/`（不纳入 Git）。
