# 家庭刷题系统（home-quiz）

面向高中阶段家庭自主刷题的本地部署环境，当前基于学之思开源考试系统 `xzs-mysql`（3.9.0）提供高三生物、化学试卷练习。

## 快速启停

- `Start-Local.cmd`：启动本地 MySQL（`127.0.0.1:3308`）与学之思 Web（`127.0.0.1:8000`）。
- `Start-Tunnel.cmd`：启动本地服务并开启 Cloudflare 临时公网隧道。
- `Stop-All.cmd`：精确停止本项目的 `cloudflared.exe`、`xzs-3.9.0.jar`，并优雅关闭端口 `3308` 的 MySQL。

访问入口：

- 学生端：`http://127.0.0.1:8000/student/index.html`
- 管理端：`http://127.0.0.1:8000/admin/index.html`

## 当前题库

| 学科 | 题量 | 试卷 |
|---|---:|---:|
| 生物 | 1,000 | 51 套（1 套 10 题试练卷 + 随机试练卷 01–50） |
| 化学 | 1,396 | 70 套 |

全部题目归属高三（`grade_level = 12`），题号、答案、解析与配图均已校验。

## v1.0.2 离线一键发布包（当前修复版）

在 v1.0.1（`f3a4ab3`）基础上完成 4 项 P1/P2 缺陷修复并重新打包，已通过黑盒盲测（AC 4/4、EDGE 7/7、两轮 103 项独立冒烟全过）与架构师终审，合入 `main` 并打本地 tag `v1.0.2`（发布分支 `chenwy2013/release-v1.0.2`）：

- 发布包位置：`D:\05 Project\home-quiz\release\home-quiz-1.0.2-win-x64.zip`（本机构建产物，不纳入 Git；大小 **259,137,821 字节 / 247.13 MB**，SHA256 `897f1bcf6f3ee0ded69ac0f92ea8d1375686753a6edb483cd84020639a0d1b83`，**638 个文件**；v1.0.0 与 v1.0.1 zip 保持不变）。
- P1 防火墙降级修复：`Ensure-Network.ps1` 在 Public→Private 切换失败时写 `STATUS=PARTIAL`（不写 `OK`）；`Invoke-FirewallEnsure` 在提权后重新核验规则与 Public 网络，仅规则就绪且无 Public/非 `PARTIAL` 才返回 `configured`，否则返回 `partial`/`failed`；`Show-FirewallResult` 对 `partial` 输出全黄色提示、手动将 Wi-Fi 改为“专用网络”的步骤及 `Detail`，不阻断本机 Web 启动。
- P1 进程路径边界与 MySQL 清理修复：`Start-Xzs.ps1` / `Stop-Xzs.ps1` 的 `Test-CommandLineHasPath` 改为精确边界匹配，拒绝 `mysql-data-v2`、`mysql-data2`、`mysql-data_bak` 及子路径误杀；`Stop-MySqlByDataDir` 仅在确认进程退出后记入已停止列表、每轮仅查询一次 `Win32_Process`，5 秒超时仍存活时抛出含残留 PID 的中文异常并进入外层残留清理提示。
- P2 空 `mysql-data` 首启失败清理与退出码修复：主流程入口记录 `$dataDirWasEmptyBefore`，预先存在空 `mysql-data` 时首次初始化失败也会停止 MySQL、清理本次配置并重试删除数据目录；`Get-MySqlExitHint([int64])` 同时支持 `-1073741515` 与 `3221225781`，无位宽溢出。
- 合规、文档与冒烟：`docs/release/xzs-SOURCE-OFFER.txt` 升至 `1.0.2` 并披露向 `mysql-8.4.13-winx64\bin\` 复制的 17 个 VC++/UCRT 运行库 DLL；`docs/release/使用说明.txt` 更新为 1.0.2；`tools/build-release.ps1` 默认版本升至 `1.0.2` 并实检 `.ps1` BOM/CRLF/PS5.1 解析；`tools/smoke-test.ps1` 修复 `Add-JreBinToPath` 恒真断言并新增 14 项 v1.0.2 回归断言。
- 构建/冒烟命令：`powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-release.ps1 -Version 1.0.2 -OutDir "D:\05 Project\home-quiz\release" -AssetsRoot "D:\05 Project\home-quiz"`；`powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\smoke-test.ps1 -ZipPath "D:\05 Project\home-quiz\release\home-quiz-1.0.2-win-x64.zip" -CredentialsPath "D:\05 Project\home-quiz\build-artifacts\seed\seed-credentials.json" -ReportPath "D:\05 Project\home-quiz\release\smoke-report.md" -UseExpandArchive`（Windows PowerShell 5.1，**103 项断言全部 PASS / 0 FAIL**；报告见 `release\build-report.md`、`release\smoke-report.md`，不纳入 Git）。
- 验收边界：自动化冒烟对真实防火墙/UAC 使用 `-SkipFirewall`，EDGE-01/02/05 等由隔离桩测与假 `mysqld.exe` 假包验证，未修改宿主机真实防火墙；干净 Win11 虚拟机的真实 UAC/防火墙与 Pad 人工验收项见 `docs/RELEASE-v1.0.2.md`。

## v1.0.1 离线一键发布包（历史版本）

针对干净 Windows 11 虚拟机验收发现的问题，v1.0.1 在 `4f3fffc`（v1.0.0）基础上修复并重新打包，发布分支 `chenwy2013/release-v1.0.1`（tag `v1.0.1`）：

- 发布包位置：`D:\05 Project\home-quiz\release\home-quiz-1.0.1-win-x64.zip`（本机构建产物，不纳入 Git；大小 **259,136,089 字节 / 247.13 MB**，SHA256 `b95741624c5efbb74dc5b4d0d4c94e60d795c87525305d459f46c98a735df321`，**638 个文件**；上一版 v1.0.0 zip 保持不变）。
- P0 修复（干净 Win11 缺少 VC++ 运行库导致 MySQL 退出码 `-1073741515` / `0xC0000135`）：构建脚本用 `tools/Pe-Imports.ps1` 解析 `mysqld.exe` / `mysql.exe` / `mysqladmin.exe` / `mysqldump.exe` 全部 PE 导入表，从包内 `jre\bin` 复制 17 个 app-local 运行库 DLL（`msvcp140.dll`、`vcruntime140.dll`、`vcruntime140_1.dll`、`ucrtbase.dll` 及 13 个 `api-ms-win-crt-*`）到 `mysql-8.4.13-winx64\bin\` 并校验 SHA256；`Start-Xzs.ps1` / `Stop-Xzs.ps1` / `Backup-Xzs.ps1` 启动时前置去重写入 `jre\bin` 到 PATH；`Start-Xzs.ps1` 对 `-1073741515` / `0xC0000135` 输出清晰中文提示。
- P1 修复（防火墙多余弹窗）：端口探测仅用 `Get-ListenerAny` + `TcpListener(Loopback, Port)`，不再绑定 `0.0.0.0`；防火墙配置提前到 `Start-WebProcess` 之前执行，`Ensure-Network.ps1` 先切换 Public→Private、再清理旧规则并创建绑定当前包内 `java.exe` 的专用网络规则（`-Program $javaFull`），`Test-FirewallReady` 同步校验 `Program` 路径，失败/取消 UAC 仍优雅降级继续本机启动。
- F1 冷启动健壮性补丁（干净 Win11 第 2 次冷启动暴露）：`Wait-MySqlListener` 默认超时由 60 秒提高到 180 秒并在首次启动打印耐心等待提示；新增 `Stop-MySqlByDataDir` 按 `Win32_Process` 命令行 `dataDir` 结束所有 `mysqld.exe`（不依赖端口监听），首次初始化失败时停止进程树、重试删除 `mysql-data` 并清理本次生成的 `mysql-root.ini` / `application-local.properties`，残留无法删除时输出明确中文手动清理指引。
- 验收状态：干净 Win11 虚拟机对初版 v1.0.1 的三项专项修复与 T1–T8 全流程最终有效轮均实测 PASS；F1 补丁后 89 项自动化冒烟全部 PASS，建议在干净 VM 冷启动场景复测 F1。
- 版本与文档：`tools/build-release.ps1` 默认 `1.0.1`，包内 `VERSION` / `使用说明.txt` / `licenses\xzs-SOURCE-OFFER.txt` 同步更新（`使用说明.txt` 含启动耗时与 Edge 首次欢迎页提示）；详细修复说明、实测结果与干净机复测项见 `docs/RELEASE-v1.0.1.md`。
- 构建/冒烟命令：`tools/build-release.ps1 -Version 1.0.1 -OutDir "<repo>\release" -AssetsRoot "<assets-repo>"`；`tools/smoke-test.ps1 -ZipPath "<repo>\release\home-quiz-1.0.1-win-x64.zip" -CredentialsPath "<repo>\build-artifacts\seed\seed-credentials.json" -ReportPath "<repo>\release\smoke-report.md" -UseExpandArchive`（Windows PowerShell 5.1，**89 项断言全部 PASS**；报告见 `release\build-report.md`、`release\smoke-report.md`，不纳入 Git）。
- 种子库、题量（2,396 题 / 121 卷 / 2 账号）与日常使用流程同 v1.0.0；见下方 v1.0.0 章节与包内 `使用说明.txt`。

## v1.0.0 离线一键发布包

v1.0.0 发布分支为 `chenwy2013/release-v1.0.0`（tag `v1.0.0`），面向非技术家庭用户提供解压即用的离线安装包。

- 发布包位置：`D:\05 Project\home-quiz\release\home-quiz-1.0.0-win-x64.zip`（本机构建产物，不纳入 Git；zip 约 246 MB，解压后约 715 MB、621 个文件）。
- 发布包内置：Temurin JRE 11.0.33.1+1、MySQL 8.4.13 Win64（已删除 34 个 `.pdb` 调试符号，约 −693 MB）、`xzs-3.9.0.jar`、`seed\xzs-seed.sql`（45.8 MB 种子库）、启动/停止/备份脚本、`使用说明.txt`、`初始账号密码.txt`、许可证与源码获取说明。无需安装 Java / MySQL / Python。
- 种子库题量与旧运行时库的差异：新种子库共 2,396 题 / 121 卷 / 2 个账号（`admin` 与 `student`，均为高三 `grade_level = 12`），其中生物 1,000 题 / 50 卷（生物 · 随机试练卷 01–50，每卷 20 题），化学 1,396 题 / 71 卷（化学选择题 · 随机试练卷 18 套 + 化学双练 · 随机试练卷 53 套，含 20 题 pilot 单独成卷）。旧运行时库为生物 51 卷（含历史 10 题试练卷）、化学 70 卷，合计同为 121 卷；种子库不包含历史 10 题试练卷、旧 `bio_trial` 账号及旧答题/日志记录，全部为全新空库。
- 构建脚本：`tools/build-release.ps1 -Version 1.0.0 -OutDir "<repo>\release" -AssetsRoot "<assets-repo>"`（默认 `OutDir` 为当前 repo 的 `release\`、`AssetsRoot` 为当前 repo；JRE 缓存位于 `<AssetsRoot>\build-artifacts\cache\`，缺失时自动下载并校验 SHA256；每次构建校验 jar / MySQL zip / JRE zip / seed 的 SHA256，生成 `release\build-report.md`）。
- 冒烟脚本：`tools/smoke-test.ps1 -ZipPath "<repo>\release\home-quiz-1.0.0-win-x64.zip" -CredentialsPath "<repo>\build-artifacts\seed\seed-credentials.json" -ReportPath "<repo>\release\smoke-report.md"`（Windows PowerShell 5.1 兼容；在 `C:\Users\Public\hq-smoke-*` 独立 ASCII 临时目录解压并运行，使用高位端口 `19000/19080`，不触碰主环境 `3308/8000`、主 `mysql-data` 与真实防火墙；结束后自动停止进程并清理临时目录，生成 `release\smoke-report.md`）。
- 种子库重建脚本：`tools/build_seed.py`、`tools/build-seed.ps1`（产物在 `build-artifacts\seed\`，含 `xzs-seed.sql` 与仅限本地的 `seed-credentials.json`）。
- 使用流程简述：把 zip 解压到全英文无空格路径（如 `D:\home-quiz`）→ 双击 `启动家庭刷题.cmd`（首次按提示允许 UAC / 防火墙“专用网络”，首次启动约 1–2 分钟）→ Pad 连接同一 Wi-Fi，打开窗口显示的学生端地址 `http://<局域网IP>:<端口>/student/index.html` → 用 `初始账号密码.txt` 中的学生账号登录，家长用管理端 `http://127.0.0.1:<端口>/admin/index.html` 并在首次登录后修改管理员密码 → 不用时双击 `停止家庭刷题.cmd`，定期双击 `备份数据.cmd`。
- 详细发布说明、已自动验证项与待真机人工验收项见 `docs/RELEASE-v1.0.0.md`；本机构建与冒烟报告见 `release\build-report.md`、`release\smoke-report.md`（均不纳入 Git）。

## 目录说明

- `AGENTS.md`：项目边界、端口、备份与验收规则。
- `scratch/import_chem_pilot.py`、`scratch/import_chem_batch.py`：题库校验、配图裁切、数据库备份与分批入库脚本。
- `scratch/*_batches/`：已复核的批次 JSON 产物（配图为入库时按坐标生成，不单独入库）。
- `生物真题试练/`：历史 10 题试练包归档。
- `xzs-local/`：本地运行环境与数据（**不纳入版本库**）。
- `xzs-mysql/`：上游学之思考试系统仓库（独立 Git 仓库，**不纳入版本库**）。
- `源题库PDF/`：原始题库 PDF，只读素材（**不纳入版本库**）。
- `backups/`：数据库备份（**不纳入版本库**）。

## 不纳入版本管理的内容

以下内容体积大、包含本机密钥或可重新生成，已在 `.gitignore` 中排除：

- `xzs-local/` 下的数据库数据、MySQL/cloudflared 二进制、日志、`application-local.properties`、`mysql-root.ini` 等；
- `源题库PDF/`、`backups/`；
- `scratch/.venv/`、渲染出的页面图片、拼图、探针目录、缓存与临时分片。

新环境复用时，需要自行准备 `xzs-mysql/` 上游仓库和 `xzs-local/` 运行环境，再使用上述脚本按批次重建题库。
