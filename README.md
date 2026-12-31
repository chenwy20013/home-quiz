# 青卷（qingjuan）

面向高中阶段家庭自主刷题的本地部署环境，当前基于学之思开源考试系统 `xzs-mysql`（3.9.0）提供高三生物、化学试卷练习。应用正式名称为 **青卷**（学生端无副标；管理端为 **青卷 · 管理端**），仓库与根目录统一为 `qingjuan`（`D:\05 Project\qingjuan`）。

## 快速启停

- `Start-Local.cmd`：启动本地 MySQL（`127.0.0.1:3308`）与学之思 Web（`127.0.0.1:8000`）。
- `Start-Tunnel.cmd`：启动本地服务并开启 Cloudflare 临时公网隧道（**高风险，本版本未修改该脚本**：会把包含管理端的整站暴露到公网，叠加初始弱口令与开放注册风险；必须先改强密码、不对公网开放管理端并短开即关，详见下方 v1.0.3 风险说明）。
- `Stop-All.cmd`：精确停止本项目的 `cloudflared.exe`、`xzs-3.9.0.jar`，并优雅关闭端口 `3308` 的 MySQL。
- 根目录中文启动入口：`启动青卷.cmd`（启动）、`停止青卷.cmd`（停止）、`备份数据.cmd`（备份）；`xzs-local\Start-Xzs.ps1 -LoopbackOnly` 可用于仅本机回环调试（仅监听 `127.0.0.1`，不触发防火墙弹窗）。

访问入口：

- 学生端：`http://127.0.0.1:8000/student/index.html`
- 管理端：`http://127.0.0.1:8000/admin/index.html`

## 当前题库

| 学科 | 题量 | 试卷 |
|---|---:|---:|
| 生物 | 1,000 | 51 套（1 套 10 题试练卷 + 随机试练卷 01–50） |
| 化学 | 1,396 | 70 套 |

全部题目归属高三（`grade_level = 12`），题号、答案、解析与配图均已校验。

## v1.0.3 离线一键发布包（Phase 2 青卷 v2.1 UI 重设计 + Phase 1 后端修复 / 当前版本）

在 v1.0.2（`722ed47`）基础上完成审计问题修复（Phase 1 基线 `2b073bc`）与已锁定 PRD v2.1 的「青卷」整体 UI 重设计（Phase 2），并完成 Phase 3 全量更名与复验后重新打包。发布分支 `chenwy2013/release-v1.0.3`（未合入 `main`、未 push），上游二开：`xzs-mysql` 的 v1.0.3 二开分支（最新提交 `9ceaae3`，基于 `3b95aa8`）：

- **发布包**：`D:\05 Project\qingjuan\release\qingjuan-1.0.3-win-x64.zip`（本机构建产物，不纳入 Git；**258,714,671 字节 / 246.73 MB**，SHA256 `4fe8c7004035ef1a01e1534d51570630bd5d0b655115e718c0537e783158bfc7`，**639 个文件**；v1.0.0/v1.0.1/v1.0.2 历史 zip 保持不变）。
- **上游 xzs 二开（jar 文件名仍为 `xzs-3.9.0.jar`，但内容为基于上游 3.9.0 的二开版本）**：jar 大小 **40,020,039 字节**，SHA256 `bdf68d9443320a6ff8ef7c4c5a123f9f83b4ea129d96a8b1c65a800134be6985`；
  - **B-01 学生拿卷去答案**：`POST /api/student/exam/paper/select/{id}` 返回前将全部题目 `correct`、`correctArray`、`analyze` 置为 `null`；试卷不存在返回 `code=2` “试卷不存在”；管理端 `examPaperToVM` 与交卷后 `/read/{id}` 不受影响；
  - **B-02 答卷 read/edit 越权与不存在友好错误**：`read/{id}` 与 `edit` 校验答卷存在且 `createUser == 当前用户`，越权或不存在统一返回 `code=403`（“无权访问该答卷”/“无权操作该答卷”），不返回 500、不泄露存在性；
  - **B-03 综合简答题批改 SQL 修复（D-01）**：`ExamPaperQuestionCustomerAnswerMapper.xml` 由多语句 `updateScore` 改为单条 `updateScoreById`（按 `id` 且限定 `exam_paper_answer_id` 更新 `customer_score`、`do_right`），在 `judge` 事务内逐条更新并校验条目归属当前答卷，未开启 `allowMultiQueries=true`；
  - 答卷分页响应 VM 增加 `examPaperId` 字段（不改库结构），供学生端试卷中心标记已做/未做。
- **Phase 2 青卷 v2.1 UI 重设计（PRD v2.1 / prototype 已锁定）**：
  - **设计系统**：学生端与管理端分别新增 `styles/tokens.scss` + `styles/element-override.scss`，集中落地暖纸白 / 柔绿纸护眼切换、标准 17px / 大字 19px 字号切换（纯 CSS 属性 + `localStorage`）、暖纸/墨青/生物青绿/化学靛蓝/语义色令牌、本地离线字体栈、`tabular-nums` 等宽数字、全局按钮/输入/题号/选项 ≥44px 触控热区；全站零 Emoji 图标、零外链字体/统计/头像；`position: sticky` 元素到滚动根之间无 `overflow: hidden/auto/scroll` 祖先，横向防溢出统一 `overflow-x: clip`（横屏答题卡 296px 侧栏、竖屏底部操作条、管理端深石板青侧栏均实测吸顶/吸底）。
  - **学生端 7 页**：登录（暖纸卡片、「青卷」无副标、密码显隐 44px、隐藏注册、忘记密码中文弹窗、失败保留账号与 `role="alert"`）；首页（无轮播、空任务/时段节隐藏、草稿恢复提示条、生物/化学双卡与进度、响应式推荐卷、最近记录）；试卷中心（生物/化学分段、全部/未做/已做、名称实时搜索不失焦+一键清空、客户端 20 条/页分页与中文空态重置）；答题页（64px sticky 顶栏、等宽倒计时 ≤5 分钟琥珀预警、草稿恢复提示/清空重做、单列 ≥52px 选项与字母徽标、多选全取消/简答清空即时回退绿标、ImageLightbox 读图灯箱 1.0×/1.5×/2.0×、横屏 sticky 答题卡+“只看未答题”/竖屏底部操作条与答题卡弹窗、交卷二次确认含未答题号与防重、离开确认、无效 id/断网中文错误面板）；结果/批改/解析页（成绩概览、全部/错题/待批改筛选、客观题只读禁用与绿/红高亮、主观题 ≥44px 给分芯片与提交批改闭环、暖灰解析块）；考试记录（卡片列表、状态标签、≥44px 去批改/查看解析、中文空态/断网重试）；错题本（学科筛选、横屏 340px 列表+详情分栏、竖屏点击自动滚动至详情、原图灯箱、误选/正确答案/解析）。
  - **管理端 4 页**：登录（「青卷 · 管理端」、暖纸卡片、密码显隐、黄色同密/公网隧道安全提示）；概览首页（暖纸 4 张 KPI 卡 + 自适应趋势图表）；学生账号列表与试卷列表（深石板青 `#1E2A32` 侧栏、平板竖屏横向滑动导航零页面溢出、关键词实时过滤不失焦、无匹配中文空态与「重置搜索」、表格横向滚动容器、操作按钮/分页 ≥44px）；保留原有查询/分页/编辑/删除/日志/启停用功能。
- **Phase 1 纯行为修复保留**：答题页取消/顶部交卷/二次确认/刷新恢复作答与剩余时间/离开提醒、答题卡复位与填空响应式、批改页客观题只读、`request.js` 中文错误与核心页面重试/无效 id 兜底、移除百度统计外链、本地头像回退。Phase 2 未新增后端接口、未修改数据库表结构、未修改任何账号口令与 `Start-Tunnel.cmd`。
- **构建与合规**：新增 `tools/build-xzs.ps1`（前端构建并同步静态资源 → `mvnw.cmd` 打包 → 输出 jar 与 SHA256；Node 26 下以 `sass@1.77.8` 最小替换 `node-sass` 并设置 `NODE_OPTIONS=--openssl-legacy-provider`）；重新生成 AGPLv3 二开补丁 `docs/release/xzs-3.9.0-qingjuan-v1.0.3.patch`（342,951 字节，随发布包 `licenses\` 分发，排除压缩静态产物与二进制 jar）；`docs/release/xzs-SOURCE-OFFER.txt` 升至 `1.0.3` 并披露二开事实、Phase 1 修复 + Phase 2 UI 重设计修改摘要、构建与源码获取方式；`docs/RELEASE-v1.0.3.md` 记录完整变更、实测结果与边界。
- **弱口令与改强密码要求（重要）**：初始学生密码为 6 位纯数字**弱口令**，管理端与学生端若使用同一密码（同密码风险）则学生端泄露即等同管理端失守；为遵守红线本版本**未修改运行库与种子库任何账号口令**，请首次使用后立即分别改为不同的**强密码**（建议 ≥12 位，含大小写字母、数字与符号，不含姓名/生日/连续数字）。学生端登录页“忘记密码?”仅提示联系家长在管理端重置。
- **公网隧道暴露面风险（重要）**：`Start-Tunnel.cmd` **未作任何修改**；开启 Cloudflare 临时公网隧道会把**包含管理端的整站**暴露到公网，任何拿到链接者可访问学生端、管理端登录页并可触达上游开放注册入口，叠加弱口令与开放注册存在被登录/滥用风险。强烈建议**不对公网开放管理端**；如确需使用，必须先把两端改成不同强密码并**短开即关**（用完立即 Ctrl+C 关闭），不要转发链接到公开场合。
- **含图题 2x 源图清晰度限制**：含图题按 `max-width:100%; height:auto` 不拉伸超过原始尺寸；受原始题库配图分辨率上限限制，在 2x/3x 高分屏或放大查看时个别配图可能略糊，本版本未重制题库图片，必要时可放大页面或对照纸质原书。
- **构建/冒烟命令（Windows PowerShell 5.1）**：
  `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-xzs.ps1 -JavaHome "D:\Android\Jdk17"`；
  `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-release.ps1 -Version 1.0.3`；
  `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\smoke-test.ps1 -ZipPath "D:\05 Project\qingjuan\release\qingjuan-1.0.3-win-x64.zip" -CredentialsPath "D:\05 Project\qingjuan\build-artifacts\seed\seed-credentials.json" -ReportPath "D:\05 Project\qingjuan\release\smoke-report.md" -UseExpandArchive`（Windows PowerShell 5.1，冒烟使用固定目录 `C:\Users\Public\qingjuan-smoke` 与 `-LoopbackOnly`，**124 项断言全部 PASS / 0 FAIL**；连续两次运行解压后的 `java.exe` 路径均为 `C:\Users\Public\qingjuan-smoke\unzipped\qingjuan-1.0.3\xzs-local\jre\bin\java.exe`，Web 仅监听 `127.0.0.1`；报告见 `release\smoke-report.md`、`release\build-report.md`，不纳入 Git）。
- **开发自测 UI 实测（非真机验收）**：在隔离发布包（`release\staging\qingjuan-1.0.3`，端口 19100/19010，种子空库）上以 Microsoft Edge headless CDP 在 1280×800 与 800×1280 遍历学生端 7 页 + 管理端 4 页执行 80 项自动化检查全部 PASS：含品牌/无注册/忘记密码/密码显隐、主题与字号切换、sticky 顶栏/答题卡/移动底栏/管理端侧栏、零横向溢出、单列选项热区与字号、灯箱 1.0×→2.0×、多选全取消绿标复位、草稿刷新恢复与继续练习横幅、交卷确认与批改闭环（提交后记录变“已完成”）、错题本分栏与详情切换、管理端 KPI/图表/搜索不失焦/中文空态重置/表格内滚动；无未捕获运行时错误。真机与正式黑盒验收仍由测试工程师执行。
- **Phase 3 收尾（全量更名与冒烟防弹窗）**：项目根目录统一为 `D:\05 Project\qingjuan`；根目录中文启动脚本更名为 `启动青卷.cmd` / `停止青卷.cmd`；包名、补丁名、备份前缀、`VERSION` 与文档统一为 `青卷` / `qingjuan`。`xzs-local\Start-Xzs.ps1` 新增 `-LoopbackOnly` 开关：开启时以 `--server.address=127.0.0.1` 仅监听本机回环、不触发 Windows 防火墙弹窗，默认仍保持 `server.address=0.0.0.0` 以保证局域网 Pad 访问。`tools\smoke-test.ps1` 默认工作目录固定为 `C:\Users\Public\qingjuan-smoke`（测前清空复用、测后清理）并传入 `-LoopbackOnly`，在报告中输出并断言 `java.exe` 完整路径与 `127.0.0.1` 仅回环监听；不清理或修改宿主机已有防火墙规则。新路径 `D:\05 Project\qingjuan` 下已复验：`build-release.ps1 -Version 1.0.3` 全部 PASS，连续两次冒烟 124/124 PASS 且 `java.exe` 路径一致，本机 `xzs-local\Start-Xzs.cmd -NoPause -NoOpenBrowser -SkipFirewall` 启停就绪、无残留进程（本机 `xzs-local` 无内置 JRE，实测经 `QINGJUAN_JAVA` 指定运行环境）。

## v1.0.2 离线一键发布包（历史版本）

在 v1.0.1（`f3a4ab3`）基础上完成 4 项 P1/P2 缺陷修复并重新打包，已通过黑盒盲测（AC 4/4、EDGE 7/7、两轮 103 项独立冒烟全过）与架构师终审，合入 `main` 并打本地 tag `v1.0.2`（发布分支 `chenwy2013/release-v1.0.2`）：

- 发布包：历史 v1.0.2 离线包（本机构建产物，不纳入 Git；大小 **259,137,821 字节 / 247.13 MB**，SHA256 `897f1bcf6f3ee0ded69ac0f92ea8d1375686753a6edb483cd84020639a0d1b83`，**638 个文件**；历史文件名与归档保持原样，见 `docs\RELEASE-v1.0.2.md`）。
- P1 防火墙降级修复：`Ensure-Network.ps1` 在 Public→Private 切换失败时写 `STATUS=PARTIAL`（不写 `OK`）；`Invoke-FirewallEnsure` 在提权后重新核验规则与 Public 网络，仅规则就绪且无 Public/非 `PARTIAL` 才返回 `configured`，否则返回 `partial`/`failed`；`Show-FirewallResult` 对 `partial` 输出全黄色提示、手动将 Wi-Fi 改为“专用网络”的步骤及 `Detail`，不阻断本机 Web 启动。
- P1 进程路径边界与 MySQL 清理修复：`Start-Xzs.ps1` / `Stop-Xzs.ps1` 的 `Test-CommandLineHasPath` 改为精确边界匹配，拒绝 `mysql-data-v2`、`mysql-data2`、`mysql-data_bak` 及子路径误杀；`Stop-MySqlByDataDir` 仅在确认进程退出后记入已停止列表、每轮仅查询一次 `Win32_Process`，5 秒超时仍存活时抛出含残留 PID 的中文异常并进入外层残留清理提示。
- P2 空 `mysql-data` 首启失败清理与退出码修复：主流程入口记录 `$dataDirWasEmptyBefore`，预先存在空 `mysql-data` 时首次初始化失败也会停止 MySQL、清理本次配置并重试删除数据目录；`Get-MySqlExitHint([int64])` 同时支持 `-1073741515` 与 `3221225781`，无位宽溢出。
- 合规、文档与冒烟：`docs/release/xzs-SOURCE-OFFER.txt` 升至 `1.0.2` 并披露向 `mysql-8.4.13-winx64\bin\` 复制的 17 个 VC++/UCRT 运行库 DLL；`docs/release/使用说明.txt` 更新为 1.0.2；`tools/build-release.ps1` 默认版本升至 `1.0.2` 并实检 `.ps1` BOM/CRLF/PS5.1 解析；`tools/smoke-test.ps1` 修复 `Add-JreBinToPath` 恒真断言并新增 14 项 v1.0.2 回归断言。
- 构建/冒烟：历史 v1.0.2 使用 `tools\build-release.ps1 -Version 1.0.2` 与对应版本发布包执行冒烟（Windows PowerShell 5.1，**103 项断言全部 PASS / 0 FAIL**；当时产物名见归档 `docs\RELEASE-v1.0.2.md`，报告见 `release\build-report.md`、`release\smoke-report.md`，不纳入 Git）。
- 验收边界：自动化冒烟对真实防火墙/UAC 使用 `-SkipFirewall`，EDGE-01/02/05 等由隔离桩测与假 `mysqld.exe` 假包验证，未修改宿主机真实防火墙；干净 Win11 虚拟机的真实 UAC/防火墙与 Pad 人工验收项见 `docs/RELEASE-v1.0.2.md`。

## v1.0.1 离线一键发布包（历史版本）

针对干净 Windows 11 虚拟机验收发现的问题，v1.0.1 在 `4f3fffc`（v1.0.0）基础上修复并重新打包，发布分支 `chenwy2013/release-v1.0.1`（tag `v1.0.1`）：

- 发布包：历史 v1.0.1 离线包（本机构建产物，不纳入 Git；大小 **259,136,089 字节 / 247.13 MB**，SHA256 `b95741624c5efbb74dc5b4d0d4c94e60d795c87525305d459f46c98a735df321`，**638 个文件**；历史文件名与归档保持原样，见 `docs\RELEASE-v1.0.1.md`）。
- P0 修复（干净 Win11 缺少 VC++ 运行库导致 MySQL 退出码 `-1073741515` / `0xC0000135`）：构建脚本用 `tools/Pe-Imports.ps1` 解析 `mysqld.exe` / `mysql.exe` / `mysqladmin.exe` / `mysqldump.exe` 全部 PE 导入表，从包内 `jre\bin` 复制 17 个 app-local 运行库 DLL（`msvcp140.dll`、`vcruntime140.dll`、`vcruntime140_1.dll`、`ucrtbase.dll` 及 13 个 `api-ms-win-crt-*`）到 `mysql-8.4.13-winx64\bin\` 并校验 SHA256；`Start-Xzs.ps1` / `Stop-Xzs.ps1` / `Backup-Xzs.ps1` 启动时前置去重写入 `jre\bin` 到 PATH；`Start-Xzs.ps1` 对 `-1073741515` / `0xC0000135` 输出清晰中文提示。
- P1 修复（防火墙多余弹窗）：端口探测仅用 `Get-ListenerAny` + `TcpListener(Loopback, Port)`，不再绑定 `0.0.0.0`；防火墙配置提前到 `Start-WebProcess` 之前执行，`Ensure-Network.ps1` 先切换 Public→Private、再清理旧规则并创建绑定当前包内 `java.exe` 的专用网络规则（`-Program $javaFull`），`Test-FirewallReady` 同步校验 `Program` 路径，失败/取消 UAC 仍优雅降级继续本机启动。
- F1 冷启动健壮性补丁（干净 Win11 第 2 次冷启动暴露）：`Wait-MySqlListener` 默认超时由 60 秒提高到 180 秒并在首次启动打印耐心等待提示；新增 `Stop-MySqlByDataDir` 按 `Win32_Process` 命令行 `dataDir` 结束所有 `mysqld.exe`（不依赖端口监听），首次初始化失败时停止进程树、重试删除 `mysql-data` 并清理本次生成的 `mysql-root.ini` / `application-local.properties`，残留无法删除时输出明确中文手动清理指引。
- 验收状态：干净 Win11 虚拟机对初版 v1.0.1 的三项专项修复与 T1–T8 全流程最终有效轮均实测 PASS；F1 补丁后 89 项自动化冒烟全部 PASS，建议在干净 VM 冷启动场景复测 F1。
- 版本与文档：`tools/build-release.ps1` 默认 `1.0.1`，包内 `VERSION` / `使用说明.txt` / `licenses\xzs-SOURCE-OFFER.txt` 同步更新（`使用说明.txt` 含启动耗时与 Edge 首次欢迎页提示）；详细修复说明、实测结果与干净机复测项见 `docs/RELEASE-v1.0.1.md`。
- 构建/冒烟：历史 v1.0.1 使用 `tools\build-release.ps1 -Version 1.0.1` 与对应版本发布包执行冒烟（Windows PowerShell 5.1，**89 项断言全部 PASS**；当时产物名见归档 `docs\RELEASE-v1.0.1.md`，报告见 `release\build-report.md`、`release\smoke-report.md`，不纳入 Git）。
- 种子库、题量（2,396 题 / 121 卷 / 2 账号）与日常使用流程同 v1.0.0；见下方 v1.0.0 章节与包内 `使用说明.txt`。

## v1.0.0 离线一键发布包

v1.0.0 发布分支为 `chenwy2013/release-v1.0.0`（tag `v1.0.0`），面向非技术家庭用户提供解压即用的离线安装包。

- 发布包：历史 v1.0.0 离线包（本机构建产物，不纳入 Git；zip 约 246 MB，解压后约 715 MB、621 个文件；历史文件名见归档 `docs\RELEASE-v1.0.0.md`）。
- 发布包内置：Temurin JRE 11.0.33.1+1、MySQL 8.4.13 Win64（已删除 34 个 `.pdb` 调试符号，约 −693 MB）、`xzs-3.9.0.jar`、`seed\xzs-seed.sql`（45.8 MB 种子库）、启动/停止/备份脚本、`使用说明.txt`、`初始账号密码.txt`、许可证与源码获取说明。无需安装 Java / MySQL / Python。
- 种子库题量与旧运行时库的差异：新种子库共 2,396 题 / 121 卷 / 2 个账号（`admin` 与 `student`，均为高三 `grade_level = 12`），其中生物 1,000 题 / 50 卷（生物 · 随机试练卷 01–50，每卷 20 题），化学 1,396 题 / 71 卷（化学选择题 · 随机试练卷 18 套 + 化学双练 · 随机试练卷 53 套，含 20 题 pilot 单独成卷）。旧运行时库为生物 51 卷（含历史 10 题试练卷）、化学 70 卷，合计同为 121 卷；种子库不包含历史 10 题试练卷、旧 `bio_trial` 账号及旧答题/日志记录，全部为全新空库。
- 构建脚本：`tools/build-release.ps1 -Version 1.0.0 -OutDir "<repo>\release" -AssetsRoot "<assets-repo>"`（默认 `OutDir` 为当前 repo 的 `release\`、`AssetsRoot` 为当前 repo；JRE 缓存位于 `<AssetsRoot>\build-artifacts\cache\`，缺失时自动下载并校验 SHA256；每次构建校验 jar / MySQL zip / JRE zip / seed 的 SHA256，生成 `release\build-report.md`）。
- 冒烟脚本：`tools\smoke-test.ps1`（Windows PowerShell 5.1 兼容；历史版本在独立 ASCII 临时目录解压并运行，使用高位端口 `19000/19080`，不触碰主环境 `3308/8000`、主 `mysql-data` 与真实防火墙；结束后自动停止进程并清理临时目录，生成 `release\smoke-report.md`）。
- 种子库重建脚本：`tools/build_seed.py`、`tools/build-seed.ps1`（产物在 `build-artifacts\seed\`，含 `xzs-seed.sql` 与仅限本地的 `seed-credentials.json`）。
- 使用流程简述：把 zip 解压到全英文无空格路径（如 `D:\qingjuan`）→ 双击 `启动青卷.cmd`（首次按提示允许 UAC / 防火墙“专用网络”，首次启动约 1–2 分钟）→ Pad 连接同一 Wi-Fi，打开窗口显示的学生端地址 `http://<局域网IP>:<端口>/student/index.html` → 用 `初始账号密码.txt` 中的学生账号登录，家长用管理端 `http://127.0.0.1:<端口>/admin/index.html` 并在首次登录后修改管理员密码 → 不用时双击 `停止青卷.cmd`，定期双击 `备份数据.cmd`。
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
