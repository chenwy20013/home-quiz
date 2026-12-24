# home-quiz v1.0.0 发布说明

- 发布分支：`chenwy2013/release-v1.0.0`
- 发布 tag：`v1.0.0`（annotated tag）
- 发布日期：2026-12-24
- 发布包：`D:\05 Project\home-quiz\release\home-quiz-1.0.0-win-x64.zip`（本机构建产物，不纳入 Git）

## 1. 版本说明

v1.0.0 是 home-quiz 首个面向非技术家庭用户的离线一键安装包：解压即用，内置运行环境（Temurin JRE 11、MySQL 8.4.13、学之思 `xzs-3.9.0.jar`、全新种子题库），无需另外安装 Java / MySQL / Python，也无需联网。家长可按 `使用说明.txt` 双击 `启动家庭刷题.cmd`，Pad 与电脑连接同一家庭 Wi-Fi 后即可在浏览器刷高三生物 / 化学试卷。

### 相对旧环境的改动

- **去硬编码**：启动 / 停止 / 备份脚本全部按“脚本所在目录的上一级为包根”定位资源；不再出现 `D:\05`、`XiaoXin` 等本机路径。`Start-Xzs.ps1` 按 `xzs-local\jre\bin\java.exe` → `HOMEQUIZ_JAVA` → `JAVA_HOME` 查找 Java，缺失时输出中文错误提示，不再依赖外部固定路径的 JRE。
- **Windows PowerShell 5.1 兼容**：全部 `.ps1` 为 UTF-8 with BOM + CRLF，仅用 PS 5.1 语法（不使用 PS 7 的 `Start-Process -Environment`、`GetHexString` 等）；`.cmd` 为纯 ASCII + CRLF + 无 BOM，规避 cmd 对 UTF-8 中文的解析问题；运行时生成的 `application-local.properties` 与 `mysql-root.ini` 为 UTF-8 无 BOM。
- **便携 JRE / MySQL**：内置 Temurin JRE 11.0.33.1+1；内置 MySQL 8.4.13 Win64 并剥离 34 个 `.pdb` 调试符号（约 726.8 MB），保留 LICENSE / README / 其余全部程序与库文件。首启自动 `mysqld --initialize-insecure`、导入种子库、创建最小权限 `xzs_app` 账号并设置随机 root 密码；`mysqld` 仅监听 `127.0.0.1`，Web 监听 `0.0.0.0`（Pad 局域网访问），默认端口 3308 / 8000 被占用时自动探测附近空闲高位端口并写入配置。
- **种子库**：全新空库种子 `seed\xzs-seed.sql`（45,766,629 字节）：2 个科目、2,396 题（生物 1,000 / 化学 1,396）、121 卷（生物 50 卷随机试练卷 01–50，每卷 20 题；化学 71 卷 = 化学选择题随机试练卷 18 套 + 化学双练随机试练卷 53 套，含 20 题 pilot 单独成卷）、2 个账号（`admin` role=3，`student` user_level=12），全部题目 `grade_level=12` 且恰好一次入卷；答题 / 消息 / 任务 / 日志 / token 等运行表为空。与旧运行时库的差异：旧库为生物 51 卷（含历史 10 题试练卷）、化学 70 卷，合计同为 121 卷；新种子库不再包含历史 10 题试练卷、旧 `bio_trial` 账号与旧答题记录，改用全新空白题库（20 题 pilot 使化学由 70 卷变为 71 卷，生物由 51 卷变为 50 卷）。
- **局域网与防火墙**：`Ensure-Network.ps1` 由 `Start-Xzs.ps1` 通过 UAC 提权调用，仅添加一条 `home-quiz Web <端口>` 入站 TCP 专用网络规则，并尝试把 Public 网络配置切换为 Private；不开放 MySQL 端口。UAC 取消或配置失败不阻断启动，而是输出中文手动指引；`-SkipFirewall` 可跳过（自动化测试用）。
- **备份与精确启停**：新增 `Stop-Xzs.ps1`（按配置端口与完整路径精确匹配本包 jar / mysql-data，先 `mysqladmin shutdown` 优雅关闭 MySQL，超时才仅强制结束本包 `mysqld.exe`，绝不误杀其他 java/mysqld）、`Backup-Xzs.ps1`（`mysqldump --single-transaction --databases xzs` 输出到 `backups\home-quiz-backup-<时间>.sql` 并校验非空、`CREATE TABLE`、`INSERT INTO`）。
- **根目录入口**：`启动家庭刷题.cmd`、`停止家庭刷题.cmd`、`备份数据.cmd`；保留 `Start-Local.cmd`、`Stop-All.cmd` 兼容入口；`Start-Tunnel.cmd` / `Check-GoStatus.*` / `cloudflared.exe` 仅留在开发仓库，不进发布包。
- **发布流水线**：新增 `tools/build-release.ps1`（输入 SHA256 校验、组装 staging、剥离 pdb、禁止项/个人路径/编码断言、生成 `CHECKSUMS.sha256`、手工 UTF-8 `/` 路径 zip、完整解压往返校验、`release\build-report.md`）与 `tools/smoke-test.ps1`（干净 ASCII 目录端到端验证 75 项断言、`release\smoke-report.md`）；`.gitignore` 放行 5 个 `xzs-local` 脚本并忽略 `/build-artifacts/`、`/release/`。

## 2. 发布包内容与校验和

- Zip：`release\home-quiz-1.0.0-win-x64.zip`
- Zip 大小：**258,092,393 字节（246.14 MB）**
- Zip SHA256：`26836204e3b4acaa832e9740b8dae60b767b9a890593754c813a2b945edb225b`
- Zip 文件条目数：**621**（顶层目录 `home-quiz-1.0.0/`，条目路径均为 `/` 分隔，中文文件名 UTF-8 编码）
- Staging：`release\staging\home-quiz-1.0.0\`，大小 **749,295,121 字节（714.58 MB）**，文件数 621
- `CHECKSUMS.sha256`：620 条（除自身外全部文件 SHA256），格式 `<sha256>  <相对路径>`

### 顶层结构

```
home-quiz-1.0.0/
  启动家庭刷题.cmd
  停止家庭刷题.cmd
  备份数据.cmd
  Start-Local.cmd
  Stop-All.cmd
  使用说明.txt
  初始账号密码.txt        （UTF-8 with BOM；含 admin / student 明文初始密码，仅随包分发，不入 Git）
  VERSION
  CHECKSUMS.sha256
  xzs-local/
    Start-Xzs.ps1  Start-Xzs.cmd  Stop-Xzs.ps1  Backup-Xzs.ps1  Ensure-Network.ps1
    jre/                  （Temurin JRE 11.0.33.1+1，含 legal/、NOTICE、release）
    mysql-8.4.13-winx64/  （已删除 *.pdb；含 LICENSE、README、bin/lib/share/...）
  xzs-mysql/
    docker/release/xzs-3.9.0.jar
    LICENSE
    sql/xzs-mysql.sql
  seed/
    xzs-seed.sql
  licenses/
    xzs-AGPLv3.txt
    MySQL-LICENSE.txt
    MySQL-README.txt
    xzs-SOURCE-OFFER.txt
```

未入包（已由自动断言确认）：`.git*`、`AGENTS.md`、根 `README.md`、`Check-GoStatus.*`、`Start-Tunnel.cmd`、`cloudflared*`、`scratch/`、`源题库PDF/`、`backups/`、`mysql-data/`、`logs/`、`application-local.properties`、`mysql-root.ini`、`build-artifacts/`、`release/`、任意 `.zip` / `.pdb` / `.log`、`xzs-mysql` 源码与其他文件。

### 输入资产校验（`release\build-report.md`）

| 资产 | 大小（字节） | SHA256 | 结果 |
|---|---:|---|---|
| `xzs-mysql\docker\release\xzs-3.9.0.jar` | 40,541,502 | `744a519d43f955d4e4d0c6e67248ffb19551d8675e1331de902c71ab4ca71c01` | 匹配 |
| `xzs-local\mysql-8.4.13-winx64.zip` | 281,154,912 | `e9cd98b1d23f122987b1afca26ad942efec5891481103d48ae3cde237fa3ea54` | 匹配 |
| Temurin JRE 11 zip（缓存于 `build-artifacts\cache\`） | 43,599,429 | `030d00896d3f2c1078e9f7e958b8e5c98c3334d3f4c50276fced97f43e65db19` | 匹配 |
| `build-artifacts\seed\xzs-seed.sql` | 45,766,629 | `0c1d0fd81626ac39fd0149cfe7bd20fb5f733d5394aa0d6b5d3d5bac70701492` | 匹配 |

MySQL 剥离 `.pdb`：移除 34 个文件，1,263,141,970 字节 → 536,347,730 字节（−726,794,240 字节，约 −693.13 MB）。

## 3. 构建与冒烟命令

> 工作树：`C:\Users\XiaoXin\orca\workspaces\home-quiz\sandtiger`（分支 `chenwy2013/release-v1.0.0`）。资源目录与最终 `release` 输出位于主工作树 `D:\05 Project\home-quiz`。

构建（Windows PowerShell 5.1）：

```powershell
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "tools\build-release.ps1" `
  -Version 1.0.0 `
  -OutDir "D:\05 Project\home-quiz\release" `
  -AssetsRoot "D:\05 Project\home-quiz"
```

- 若在主仓库根目录运行，`-OutDir` 与 `-AssetsRoot` 均默认为当前 repo，可不传；JRE zip 不存在时默认下载到 `<AssetsRoot>\build-artifacts\cache\OpenJDK11U-jre_x64_windows_hotspot_11.0.33.1_1.zip` 并校验 SHA256。
- 产出：`<OutDir>\staging\home-quiz-1.0.0\`、`<OutDir>\home-quiz-1.0.0-win-x64.zip`、`<OutDir>\build-report.md`。

端到端冒烟（Windows PowerShell 5.1，使用系统内置 `Expand-Archive` 解压发布包）：

```powershell
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "tools\smoke-test.ps1" `
  -ZipPath "D:\05 Project\home-quiz\release\home-quiz-1.0.0-win-x64.zip" `
  -CredentialsPath "D:\05 Project\home-quiz\build-artifacts\seed\seed-credentials.json" `
  -ReportPath "D:\05 Project\home-quiz\release\smoke-report.md" `
  -UseExpandArchive
```

- 也可传 `-PackageDir <staging 包目录>`；默认参数 `-WebPort 19000 -MySqlPort 19080`，拒绝使用 `3308/8000`；默认在 `C:\Users\Public\hq-smoke-<时间>-<PID>` 解压运行，`finally` 中停止本包进程并删除临时目录（`-KeepWork` 可保留排查）。
- 产出：`release\smoke-report.md`（与 `release\build-report.md` 均不纳入 Git）。

## 4. 已自动验证项

以下均为 2026-12-24 实际执行结果；最终冒烟报告 `release\smoke-report.md` 为 **PASS：75 通过 / 0 失败**（Windows PowerShell 5.1.26100.10248，Windows NT 10.0.26300.0）。

### 4.1 构建与包体断言（`release\build-report.md`）

- 4 个输入资产 SHA256 全部匹配（jar / MySQL zip / JRE zip / seed）。
- `forbidden_paths`：遍历 620 文件 + 123 目录，禁止项命中 0。
- `personal_path_leak_scan`：17 个文本文件（`D:\05`、`D:/05`、`XiaoXin`）命中 0（seed、JRE/MySQL 二进制目录按约定跳过；seed 由 seed 构建流水线单独扫描）。
- `launcher_encoding_contract`：4 个 `.ps1` 为 UTF-8 BOM；6 个 `.cmd` 全 ASCII 且无 BOM；问题 0。
- `required_files`：29 项必需文件全部存在。
- `checksums_file`：620 条，与 staging 621 文件（除自身）一致。
- `zip_entry_count` = 621；`zip_entry_paths` 全部为 `/` 分隔且位于 `home-quiz-1.0.0/` 下；中文条目 `home-quiz-1.0.0/启动家庭刷题.cmd` 存在。
- `zip_roundtrip_extract`：完整解压 621 文件，逐一比对大小/小文件哈希，0 不一致；解压后磁盘中文文件名正确。

### 4.2 首次启动与配置（冒烟）

- 包体布局：20 项中文/关键文件全部存在；禁止项 0；启动前无 `application-local.properties`、`mysql-root.ini`、`mysql-data`；19000/19080 空闲。
- 首次启动命令：`powershell.exe -NoProfile -ExecutionPolicy Bypass -File <包根>\xzs-local\Start-Xzs.ps1 -NoOpenBrowser -NoPause -SkipFirewall -MysqlStartPort 19080 -WebStartPort 19000`，退出码 **0**。
- 输出显示导入来源为 `...\seed\xzs-seed.sql`（`outLen=952`，未出现回退 `xzs-mysql\sql\xzs-mysql.sql`）；`mysql-import-err.log` 为 0 字节。
- 生成的 `application-local.properties` 与 `mysql-root.ini` 均为 UTF-8 无 BOM；`server.address=0.0.0.0`；`server.port=19000`；`mysql-root.ini` port=19080；`spring.datasource.url=jdbc:mysql://127.0.0.1:19080/xzs?...`；`mysql-data` 与 `logs` 已在 `xzs-local` 下创建。
- 监听：mysqld 仅 `127.0.0.1:19080`（1 个监听，所属 `mysqld.exe` 命令行含本包根路径）；java 监听 `0.0.0.0:19000`，进程为包内 `xzs-local\jre\bin\java.exe`（非系统 Java）。
- HTTP 200：本机 `127.0.0.1:19000/student/index.html`（len 3237）与 `/admin/index.html`（len 4827）；局域网 `192.168.5.166:19000` 同两路径均 HTTP 200（len 3237 / 4827）。

### 4.3 数据库断言（首启后、登录前，使用包内 `mysql.exe` + `mysql-root.ini`）

- 题量：总 **2396**；生物 **1000**；化学 **1396**。
- 题目质量：`grade_level<>12 OR NULL` = **0**；`deleted<>b'0'` = **0**。
- 试卷：总 **121**；生物 **50**；化学 **71**；`grade_level<>12` = **0**；`paper_type=1` 且未删除 = **121**。
- 用户：总 **2**；`admin` role=3 未删除 = **1**；`student` user_level=12 未删除 = **1**。
- 表数量：`xzs` 库 **13** 张表。
- 入卷校验（`t_exam_paper.frame_text_content_id` → `t_text_content.content` JSON `questionItems`）：题目项总数 **2396**；去重题号数 **2396**；未入卷题数 **0**；非恰好出现一次的题号数 **0**；每卷 frame 题数与 `question_count` 不一致的卷数 **0**。
- 运行表全空：`t_exam_paper_answer, t_exam_paper_question_customer_answer, t_message, t_message_user, t_task_exam, t_task_exam_customer_answer, t_user_event_log, t_user_token` 行数 `0,0,0,0,0,0,0,0`。

### 4.4 登录 API 冒烟（验证种子 RSA 密文口令可被 jar 正确解密）

- `POST /api/user/login`（admin，明文密码取自 `seed-credentials.json`，报告不打印密码）：HTTP **200**，`code=1`，`response.userName=admin`。
- 带该会话 Cookie `POST /api/admin/user/current`：HTTP **200**，`code=1`，`userName=admin`。
- `POST /api/user/login`（student）：HTTP **200**，`code=1`，`response.userName=student`。
- 带该会话 Cookie `POST /api/student/user/current`：HTTP **200**，`code=1`，`userName=student`。
- 学生 `POST /api/student/exam/paper/pageList`（`paperType=1, levelId=12, pageSize=10`）：HTTP **200**，`code=1`，`total=121`，`listSize=10`。
- 登录后 `t_user_event_log` 行数变为 **2**（管理员与学生各一条登录事件），证明数据库写入链路正常，且题库仍为 2396。

### 4.5 幂等、备份、停止与重启

- **幂等重启（运行中再次启动）**：退出码 0；配置文件 SHA256 与 mtime 完全不变；MySQL / Web 进程 PID 未变（未重启、未重导库）；输出提示已在运行且无“题库数据导入完成”行。
- **备份**：`Backup-Xzs.ps1 -BackupDir <tmp>\backups-test` 退出码 0；生成 `home-quiz-backup-20261224-122849.sql`，**45,766,826 字节**；文件包含 `CREATE TABLE`、`INSERT INTO` 与 `USE xzs` 语句。
- **停止**：`Stop-Xzs.ps1` 退出码 0；MySQL 19080 与 Web 19000 端口均已释放；包内 java/mysqld 残留进程 **0**。
- **停止后再启动**：退出码 0；无 SQL 重新导入；配置未重写（SHA/mtime 不变）；19080/19000 恢复监听；`/student/index.html` HTTP 200；数据仍在（`t_question=2396`、`t_user=2`、`t_user_event_log=2`）。
- **最终停止**：`Stop-Xzs.ps1` 退出码 0，两端口释放，残留进程 0；服务已停止时再次调用 `Stop-Xzs.ps1` 仍退出 0。
- 清理：临时目录 `C:\Users\Public\hq-smoke-<时间>-<PID>` 已删除；全程未使用或修改主工作树 `mysql-data`、配置与 3308/8000 端口。

## 5. 待人工验收项

以下未在本机自动化中执行，须在真实家庭电脑 / Pad 上人工验收：

1. **干净 Win10 / Win11 电脑或朋友电脑首次运行**：从 zip 右键“全部解压缩”/资源管理器实际解压（非 PowerShell `Expand-Archive`），在含中文用户名的下载目录、桌面等错误路径下的报错提示；移动到 `D:\home-quiz` 后双击 `启动家庭刷题.cmd` 的实际窗口表现（含首次初始化 1–2 分钟、自动打开默认浏览器）。
2. **真实 UAC 与 Windows 防火墙**：首次启动弹出 UAC 时点“是”，确认自动创建 `home-quiz Web <端口>`（TCP 入站、专用网络）规则；点“否”时的中文手动指引；在“公用网络”Wi-Fi 下 `Ensure-Network.ps1` 将网络配置切换为“专用网络”的实际结果与权限错误路径（本机自动化均通过 `-SkipFirewall` 跳过，未改真实防火墙）。
3. **真实 Pad / 手机浏览器访问**：Pad 连接同一家庭 Wi-Fi，在浏览器打开窗口显示的学生端地址（`http://<局域网IP>:<端口>/student/index.html`，末尾无斜杠），完成登录、选题、作答、交卷、查看分数与解析、查看错题/原图；同时确认同一 Wi-Fi 下管理端 `http://<局域网IP>:<端口>/admin/index.html` 可登录并按说明修改 admin 密码。
4. **电脑重启后再启动**：重启 Windows 后双击 `启动家庭刷题.cmd` 能直接恢复原数据（不需要重新初始化），端口与地址正确显示。
5. **笔记本休眠策略**：合盖/空闲休眠后 Pad 断连情况；按说明将接通电源睡眠设为“从不”后的稳定性。
6. **公网 / 访客 Wi-Fi / 路由器隔离场景**：访客网络或开启 AP 隔离时 Pad 无法访问的提示与文档说明是否符合实际；`Start-Tunnel.cmd` / `cloudflared` 不在发布包内，不在本次交付范围。
7. **真实鼠标双击 `.cmd` 与窗口停留**：确认 `启动家庭刷题.cmd` 按任意键关窗后服务仍在后台运行；`停止家庭刷题.cmd`、`备份数据.cmd` 中文提示与退出码显示正常（自动化以管道/隐藏窗口调用验证了逻辑）。

## 6. 已知残留风险与边界

- **上游 jar 默认配置**：`xzs-3.9.0.jar` 为上游 xzs-mysql 3.9.0 未修改构建，内部可能保留默认七牛/上传/SSL 等配置项；本发布包通过外部 `application-local.properties` / 环境变量覆盖数据库、端口、日志路径等，未改 jar 内代码。与教学答题无关的外链/上传功能未逐项审计。
- **允许匿名学生注册**：上游开放 `POST /api/student/user/register` 接口，虽有初始账号，但局域网内访问者理论上可自助注册学生账号；家庭专用 Wi-Fi 下可接受，切勿暴露到公网或访客网络。
- **HTTP 明文与明文凭据**：Web 为 HTTP，无 TLS；`mysql-root.ini`、`application-local.properties` 与 `初始账号密码.txt` 含明文口令，仅保存在本机安装目录内。`初始账号密码.txt` 随包分发，请提醒朋友首次登录后修改 admin 密码并勿外传压缩包/文件夹。
- **同 Wi-Fi 可访问管理端**：Web 监听 `0.0.0.0`，同一 Wi-Fi 下设备可访问 `/admin/index.html`；仅依赖 admin 密码保护，建议仅家庭专用网络使用，并在首次登录后改密。防火墙规则仅放行 Web 端口（专用网络），MySQL 仅监听 `127.0.0.1`。
- **自动切换网络为专用**：`Ensure-Network.ps1` 会把检测到的 Public 网络配置改为 Private，可能影响 Windows 对该 Wi-Fi 的其他共享/发现策略；家庭环境通常可接受，取消 UAC 则不修改。该行为未在本机真实执行验证。
- **AGPLv3 合规**：`xzs-mysql` 以 AGPLv3 分发，包内附 `licenses\xzs-AGPLv3.txt` 与 `licenses\xzs-SOURCE-OFFER.txt`（声明未修改、给出 `https://github.com/mindskip/xzs-mysql` 3.9.0 源码获取方式）；MySQL 以 GPLv2 分发（附 LICENSE/README）；Temurin JRE 附 NOTICE 与 legal。家庭自用不公开传播；如对外分发须继续保留上述许可文件与源码获取说明。
- **未签名的 `.cmd` / `.ps1`**：Windows SmartScreen 可能对下载的 zip 提示“来自 Internet”；解压前需在文件属性中“解除锁定”或选择仍要运行，需在真机验收时确认体验与说明。
- **种子库与旧库差异**：不迁移旧运行时 `mysql-data` 中的历史答题/日志/`bio_trial` 与 10 题试练卷；如需保留旧记录，仅可继续使用旧环境，勿用新包覆盖旧 `mysql-data`。
- **MySQL `.pdb` 剥离**：已删除 34 个调试符号且冒烟（初始化、导入、查询、备份、重启）全部通过；仅影响调试符号，不影响运行，但未做长时间压力测试。
