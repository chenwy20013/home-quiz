# 青卷（home-quiz v1.0.3）Phase 2 UI 重设计开发任务清单（TASKS）

> **历史过程快照说明（2026-12-31 归档加注）**：本文档头部所列旧路径 `D:\05 Project\home-quiz` 及阶段基线提交 `2b073bc`、`c7d8d91`（含文中过程记录的 `9ceaae3`、`1536d55`）均为当时开发阶段历史过程快照，原文过程记录予以保留；现项目根目录为 `D:\05 Project\qingjuan`，最终交付提交见 `git log`（业务代码终版 `79051f0` / 上游二开 `xzs-mysql` `home-quiz/v1.0.3` @ `30411f5`）。文首「严禁合入 `main` 或 `git push`」为当时开发阶段约束，主人已于 2026-12-31 拍板合并 `main` 并推送。

- **目标仓库**：`D:\05 Project\home-quiz`（分支 `chenwy2013/release-v1.0.3`，当前基线 `2b073bc`）
- **上游二开仓库**：`D:\05 Project\home-quiz\xzs-mysql`（分支 `home-quiz/v1.0.3`，当前基线 `c7d8d91`）
- **输入依据**：
  - 已锁定 PRD：`D:\05 Project\home-quiz\docs\handoff\PRD.md`（v2.1 `LOCKED`）
  - 高保真原型：`D:\05 Project\home-quiz\docs\handoff\prototype.html`
  - 技术契约：`D:\05 Project\home-quiz\docs\handoff\SPEC.md`
- **编码风格与红线**：
  - 遵循 `ponytail` 原则：最小完整改动，集中通过 `tokens.scss` + `element-override.scss` 落地样式，不引重型依赖、不新增后端接口、不改数据库表结构；
  - 保留 Phase 1 全部后端修复（B-01/B-02/B-03）与纯行为修复，绝不回滚；
  - 严禁修改 `Start-Tunnel.cmd`、严禁修改运行库/种子库口令、严禁写临时文件到 `D:\` 根目录、严禁合入 `main` 或 `git push`；
  - 同类报错满 3 次立即熔断回报；完工回报 ≤10 行禁贴长日志。

## 执行状态（2026-12-31 开发自测完成）

- [x] P2-T1 设计令牌与 ElementUI 覆盖层、ImageLightbox、StatePanel（学生端/管理端 tokens.scss + element-override.scss；护眼/字号切换；sticky 零 overflow 祖先）
- [x] P2-T2 学生端 7 页（登录/首页/试卷中心/答题/批改/解析/记录/错题本）
- [x] P2-T3 管理端 4 页（登录/概览 KPI+图表/学生账号列表/试卷列表；深石板青侧栏与竖屏横向导航）
- [x] P2-T4 全量重建、补丁、文档、发布包与冒烟回归

### 交付记录

- 上游二开分支：`xzs-mysql` `home-quiz/v1.0.3` @ `9ceaae3`（Phase 2 提交；保留 Phase 1 后端修复 B-01/B-02/B-03）。
- 二开 jar：`xzs-mysql/docker/release/xzs-3.9.0.jar`，40,020,039 字节，SHA256 `bdf68d9443320a6ff8ef7c4c5a123f9f83b4ea129d96a8b1c65a800134be6985`。
- 补丁：`docs/release/xzs-3.9.0-home-quiz-v1.0.3.patch`，342,951 字节（相对 `3b95aa8` 源码 diff，排除 static 与 jar；反向 apply --check 通过）。
- 发布包：`release/home-quiz-1.0.3-win-x64.zip`，258,715,548 字节，SHA256 `62b6b440e2682a00ec34781872174ba6aee7d513ce0433ca3256a2f9cbeb577a`，639 个文件。
- 改动主要文件：学生端 `src/styles/{tokens,element-override,index}.scss`、`src/components/{ImageLightbox,StatePanel}.vue`、`src/utils/preferences.js`、`public/index.html`、`src/main.js`、`src/layout/index.vue`、`src/utils/request.js`、7 页视图及答题组件；管理端 `src/styles/{tokens,element-override,index}.scss`、`public/index.html`、`src/main.js`、`src/utils/request.js`、`src/layout/{index,Navbar,Sidebar,AppMain}`、4 页视图；主仓库 `tools/build-release.ps1`、`tools/smoke-test.ps1`、`docs/release/*`、`docs/RELEASE-v1.0.3.md`、`README.md`、`docs/handoff/PRD.md`（纳入提交）。
- 构建命令：`powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-xzs.ps1` → `BUILD-XZS OK`（jar SHA 如上）。
- 发布命令：`powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-release.ps1 -Version 1.0.3` → `BUILD OK`（全部断言 PASS）。
- 冒烟命令：`powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\smoke-test.ps1 -ZipPath ...\release\home-quiz-1.0.3-win-x64.zip -CredentialsPath ...\build-artifacts\seed\seed-credentials.json -ReportPath ...\release\smoke-report.md -UseExpandArchive` → `passed=124 failed=0 exit=0`。
- UI 自测（非正式验收）：Edge headless CDP 在隔离发布包（19100/19010，种子空库）1280×800/800×1280 执行 80 项检查全部 PASS，脚本与日志在 `D:\05 Project\90 临时文件\qingjuan-ui-verify*`（测试期间发现并修复：试卷中心分页页码未定义、管理端学科下拉初始未回填，均已重打包复测）。
- 红线核对：`git diff main -- Start-Tunnel.cmd` 为空；运行库/种子口令未改；未合入 `main`、未 push。
- 未验证/待测试工程师：正式黑盒 P-AC-01~12 / T-AC-01~02、AVD `MiPad8_API35` 与小米 Pad 8 真机触控/浏览器复验；防火墙/UAC 真实路径仍为人工项。

---

## 任务拆解（按依赖顺序）

### P2-T1：建立「青卷」设计令牌与 ElementUI 样式覆盖层
- 在 `xzs-student/src/styles/` 与 `xzs-admin/src/styles/` 分别建立 `tokens.scss` 与 `element-override.scss`，完整实现 SPEC §2.1 / PRD §3 CSS 变量、护眼切换（默认暖纸白 + `[data-theme="sage"]` 柔绿纸）、字号切换（标准 17px / 大字 19px）、全局触控热区 ≥44px 与 `tabular-nums`。
- 检查并确保所有 `position: sticky` 元素到滚动根之间**零** `overflow: hidden/auto/scroll` 祖先（横向防溢出统一 `overflow-x: clip`）。
- 封装轻量读图放大灯箱组件 `ImageLightbox.vue`（支持 1.0×/1.5×/2.0× 缩放，关闭按钮 ≥44×44px）与统一中文错误/空态提示块；全站不使用 Emoji 图标。

### P2-T2：落地学生端 7 页（对照 `prototype.html` 与 SPEC §3）
1. `public/index.html`（`<title>青卷</title>`，无百度统计）与 `src/layout/index.vue`（64px sticky 顶栏、品牌「青卷」无副标、4 主入口、护眼/字号轻量切换、本地头像回退、精简合规页脚）。
2. `views/login/index.vue`：暖纸登录卡、主标题「青卷」、密码显隐 ≥44px、隐藏注册入口、忘记密码中文弹窗、错误保留账号。
3. `views/dashboard/index.vue`：无轮播、隐藏空任务/时段节、条件渲染“继续上次练习”草稿入口、生物/化学双卡、无同图占位卡的响应式推荐卷与最近记录。
4. `views/paper/index.vue`：学科切换 + 全部/未做/已做筛选 + 卷名实时搜索（不失焦 + 一键清空）+ 卡片行列表 + 客户端分页 + 中文空态重置。
5. `views/exam/paper/do.vue` + `QuestionEdit.vue`：64px sticky 顶栏（返回+标题+等宽倒计时+交卷）、草稿恢复条、单列竖排 ≥52px 选项、读图画框与灯箱、横屏 296px sticky 答题卡侧栏（含“只看未答题”）+ 竖屏底部 sticky 操作条与答题卡弹窗、多选全取消/简答清空立即复位绿标、交卷二次确认（含未答题数/题号）与离开提醒、缺/无效 id 与断网兜底。
6. `views/exam/paper/edit.vue`、`read.vue`、`QuestionAnswerShow.vue`：成绩概览卡 + 全部/错题/待批改筛选 + 客观题强制只读禁用 + 主观题 ≥44px 打分按钮闭环 + 暖灰解析块与灯箱。
7. `views/record/index.vue` 与 `views/question-error/index.vue`：考试记录卡片/列表与 ≥44px 操作；错题本学科筛选 + 横屏双栏/竖屏上下流（点选平滑滚至详情）+ 原图灯箱。

### P2-T3：落地管理端 4 页轻量统一重设计（SPEC §4）
- `xzs-admin/public/index.html`：`<title>青卷 · 管理端</title>`，确保无 `hm.baidu.com`。
- 壳体与侧栏：暖纸画布 + 深石板青 `#1E2A32` 侧栏，品牌「青卷 · 管理端」，平板竖屏（800×1280）无横向溢出，操作按钮与表单控件 ≥44px。
- 4 个核心页面：登录页（含“勿与学生同密码/公网隧道前改强密码”黄色提示条）、概览首页（4 张 KPI 卡 + 自适应图表）、学生账号列表与试卷管理列表（支持关键词过滤不失焦 + 无匹配中文空态与重置按钮 + 大热区操作）。

### P2-T4：全量重建 Jar、发布包、文档与冒烟验证
- 执行 `tools/build-xzs.ps1` 重新构建前端（学生端+管理端）与二开 `xzs-mysql\docker\release\xzs-3.9.0.jar`，记录新 SHA256。
- 在 `xzs-mysql` 的 `home-quiz/v1.0.3` 分支提交 Phase 2 改动，并重新导出补丁覆盖 `docs/release/xzs-3.9.0-home-quiz-v1.0.3.patch`（仅源码可读补丁）。
- 更新主仓库：
  - `tools/build-release.ps1`：更新 `$Expected.Jar` 为最新二开 jar SHA256；
  - `tools/smoke-test.ps1`：新增「青卷」/「青卷 · 管理端」静态标题与无 `hm.baidu.com` 断言（保留原有全部 121 项断言）；
  - 更新 `docs/RELEASE-v1.0.3.md`、`README.md`、`docs/release/使用说明.txt`、`docs/release/xzs-SOURCE-OFFER.txt` 反映「青卷」v2.1 UI 重设计 + Phase 1 后端修复；
  - 将已锁定的 `docs/handoff/PRD.md`（`LOCKED`）纳入本分支提交（不提交 `TEST_REPORT.md` 或临时证据）。
- 实跑 `tools/build-release.ps1` 与 `tools/smoke-test.ps1`（Windows PowerShell 5.1），要求 100% PASS。
- 核对红线：`git diff main -- Start-Tunnel.cmd` 为空、种子与运行库口令未改、无散落临时文件，提交到 `chenwy2013/release-v1.0.3`（不合入 `main`、不 push），≤10 行简明回报架构设计师。


---

## Phase 3：全量改名（青卷 / qingjuan）、目录重命名与冒烟防火墙弹窗修复

> 主人拍板：根目录改名为纯英文 `D:\05 Project\qingjuan`（避开 MySQL 8.4 中文路径限制）；同步全量清除现役代码/文档/脚本中的 `home-quiz` 与“家庭刷题系统”残留；并入修复冒烟测试重复触发 Windows 防火墙弹窗。

### P3-T1：并入修复冒烟测试重复触发防火墙弹窗
1. `xzs-local/Start-Xzs.ps1`：新增 `-LoopbackOnly` 开关参数；开启时以 `--server.address=127.0.0.1` 启动 Web（仅监听本地回环，不触发 Windows 防火墙入站弹窗），未开启时保持默认 `0.0.0.0`（保证局域网 Pad 正常访问）。
2. `tools/smoke-test.ps1`：
   - 将默认临时解压目录从随机 `C:\Users\Public\hq-smoke-<时间戳>` 改为固定目录 `C:\Users\Public\qingjuan-smoke`（测前自动清空复用，测后清理），保证连续多次运行的 `java.exe` 完整路径 100% 一致；
   - 启动待测包时传入 `-LoopbackOnly`，并在报告与断言中输出并校验 `java.exe` 完整路径与 `127.0.0.1` 仅回环监听；
   - 不得清理或修改宿主机已有的 Windows 防火墙规则。

### P3-T2：仓库内全量改名（青卷 / qingjuan）
- 中文启动脚本重命名：`启动家庭刷题.cmd` → `启动青卷.cmd`，`停止家庭刷题.cmd` → `停止青卷.cmd`（纯 ASCII 无 BOM 约束不破坏，注意 `.cmd` 内容纯 ASCII，仅文件名中文）。
- `tools/build-release.ps1`、`tools/build-xzs.ps1`、`tools/smoke-test.ps1`、`tools/build_seed.py`、`xzs-local/*.ps1`、`Start-Local.cmd`、`Stop-All.cmd`、`备份数据.cmd`：
  - 显示名称统一为“青卷”（管理端“青卷 · 管理端”）；
  - 技术标识/包名/产物名/补丁名/构建默认值/路径统一为 `qingjuan`（如 `qingjuan-1.0.3-win-x64.zip`、`VERSION=qingjuan 1.0.3`、`docs/release/xzs-3.9.0-qingjuan-v1.0.3.patch`、`qingjuan-backup-*.sql`、`QINGJUAN_JAVA` 环境变量并兼容回退 `HOMEQUIZ_JAVA`、`D:\05 Project\qingjuan`）。
- 文档同步更新：`AGENTS.md`、`README.md`、`docs/RELEASE-v1.0.3.md`、`docs/release/使用说明.txt`、`docs/release/xzs-SOURCE-OFFER.txt`、`docs/release/初始账号密码.template.txt`、`docs/handoff/PRD.md`，确保不再出现 `chenwy20013/home-quiz` 或 `https://github.com/chenwy20013/home-quiz` 或旧路径 `D:\05 Project\home-quiz`；保留 `mindskip/xzs-mysql` 上游远端不变；历史归档 `docs/RELEASE-v1.0.0~1.0.2.md` 不篡改历史产物名。
- **红线**：严禁修改 `Start-Tunnel.cmd`（保持 `git diff main -- Start-Tunnel.cmd` 为空）；严禁修改运行库与种子库口令；不合入 `main`、不 `git push`。

### P3-T3：项目目录重命名与新路径完整复验
1. 确认无进程占用 `D:\05 Project\home-quiz` 后，将根目录整体重命名为 `D:\05 Project\qingjuan`（完整保留 `.git`、`docs/handoff`、`xzs-mysql`、`build-artifacts`、`release`、`backups`、`源题库PDF` 等所有内容）。
2. 在新路径 `D:\05 Project\qingjuan` 下执行全量复验（Windows PowerShell 5.1）：
   - 执行 `tools/build-release.ps1 -Version 1.0.3`，生成 `D:\05 Project\qingjuan\release\qingjuan-1.0.3-win-x64.zip`（100% PASS）；
   - **连续执行两次** `tools/smoke-test.ps1`，确认两次均 100% PASS、两次解压后的 `java.exe` 路径完全一致（`C:\Users\Public\qingjuan-smoke\unzipped\qingjuan-1.0.3\xzs-local\jre\bin\java.exe`）且 Web 仅监听 `127.0.0.1`；
   - 在新路径下实测本机 `xzs-local\Start-Xzs.cmd -NoPause -NoOpenBrowser -SkipFirewall` 启动就绪并用 `xzs-local\Stop-Xzs.ps1` 优雅停止无残留；
   - 提交全部改动到 `chenwy2013/release-v1.0.3`（不合入 `main`、不 push），≤10 行简明回报架构设计师（含新路径、commit、两次冒烟 java.exe 路径与监听验证结果、遗留引用说明）。

---

## Phase 3 执行状态（2026-12-31 开发自测完成）

- 目标分支：`chenwy2013/release-v1.0.3`；提交：`1536d5539dead962a5256e35002de040ba949e93`（基于 `1f66bc5`，未合入 `main`、未 push）。
- 新根目录：`D:\05 Project\qingjuan`（旧路径 `D:\05 Project\home-quiz` 已不存在）；完整保留 `.git`、`docs/handoff`、`xzs-mysql`、`build-artifacts`、`release`、`backups`、`源题库PDF` 等。
- [x] P3-T1 冒烟防弹窗：`Start-Xzs.ps1 -LoopbackOnly` 经 `--server.address=127.0.0.1` 仅监听回环且跳过防火墙配置，默认仍为 `0.0.0.0`；`smoke-test.ps1` 固定 `C:\Users\Public\qingjuan-smoke`（测前清空复用、测后清理）并传 `-LoopbackOnly`，报告/断言输出 `java.exe` 完整路径与 `127.0.0.1` 监听；未改动宿主机防火墙规则。
- [x] P3-T2 全量改名：`启动青卷.cmd`/`停止青卷.cmd`；包/补丁/备份/`VERSION`/文档统一 `qingjuan`/`青卷`；现役受控文件扫描 `home-quiz|家庭刷题|hq-smoke|HOME-QUIZ` 零命中（`QINGJUAN_JAVA` 保留 `HOMEQUIZ_JAVA` 回退）。
- [x] P3-T3 新路径复验：
  - `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File D:\05 Project\qingjuan\tools\build-release.ps1 -Version 1.0.3` → `BUILD OK`（全部断言 PASS）；产物 `release\qingjuan-1.0.3-win-x64.zip`，258,714,671 字节，SHA256 `4fe8c7004035ef1a01e1534d51570630bd5d0b655115e718c0537e783158bfc7`，639 文件。
  - 连续两次 `tools\smoke-test.ps1 -ZipPath ...\release\qingjuan-1.0.3-win-x64.zip -CredentialsPath ...\build-artifacts\seed\seed-credentials.json -UseExpandArchive` → 两次均 `passed=124 failed=0 exit=0`；两次 `Web java.exe observed` 完全一致：`C:\Users\Public\qingjuan-smoke\unzipped\qingjuan-1.0.3\xzs-local\jre\bin\java.exe`；两次 Web 仅监听 `127.0.0.1:19000`；报告 `release\smoke-report-run1.md` 与 `release\smoke-report.md`（不纳入 Git）。
  - 本机启停：`xzs-local\Start-Xzs.cmd -NoPause -NoOpenBrowser -SkipFirewall`（本机 `xzs-local` 无内置 JRE，经 `QINGJUAN_JAVA` 指向 `release\staging\qingjuan-1.0.3\xzs-local\jre`）→ exit 0，学生端/管理端均 HTTP 200，Web 监听 `127.0.0.1:8000`；`xzs-local\Stop-Xzs.ps1 -NoPause` → exit 0，3308/8000 释放、`java.exe`/`mysqld.exe` 残留 0。
- 红线核对：`git diff main -- Start-Tunnel.cmd` 为空；`xzs-mysql` 分支/工作区与 mindskip/xzs-mysql 远端未动；`build-artifacts/seed/xzs-seed.sql` 与 `xzs-local/mysql-root.ini` SHA256 与改动前一致（口令未改）；未合入 `main`、未 push。
- 改动清单（commit `1536d55`，19 文件）：`AGENTS.md`、`README.md`、`Start-Local.cmd`、`Stop-All.cmd`、`备份数据.cmd`、`启动青卷.cmd`（原 `启动家庭刷题.cmd`）、`停止青卷.cmd`（原 `停止家庭刷题.cmd`）、`docs/RELEASE-v1.0.3.md`、`docs/handoff/PRD.md`、`docs/release/xzs-SOURCE-OFFER.txt`、`docs/release/使用说明.txt`、`docs/release/xzs-3.9.0-qingjuan-v1.0.3.patch`（仅重命名）、`tools/build-release.ps1`、`tools/build_seed.py`、`tools/smoke-test.ps1`、`xzs-local/Start-Xzs.ps1`、`xzs-local/Stop-Xzs.ps1`、`xzs-local/Backup-Xzs.ps1`、`xzs-local/Ensure-Network.ps1`。
- 遗留引用说明（按约定保留）：`Start-Tunnel.cmd` 红线未改；历史归档 `docs/RELEASE-v1.0.0~1.0.2.md` 不篡改历史产物名；`xzs-mysql` 独立仓库（二开分支 `home-quiz/v1.0.3`、jar 与补丁内容）未改，补丁 diff 内原有前端错误文案仍含旧服务名；`release\` 下历史 zip/staging 与旧 `staging\home-quiz-*` 保留原名；未跟踪的 `docs/handoff/SPEC.md`、`prototype.html`、`TEST_REPORT.md`、`test-evidence-v1.0.2/` 未纳入本次提交；`Start-Xzs.ps1` 保留旧环境变量名回退（`HOMEQUIZ_JAVA` 等）以兼容。


---

## Phase 3.5：修复黑盒复验 4 项阻断缺陷（D-01 ~ D-04）与错题固化

> 来源：`D:\05 Project\qingjuan\docs\handoff\TEST_REPORT.md`（282/291 通过，4 项独立阻断缺陷）。仅做最小精准修复，不扩大范围。

1. **D-01（P-AC-11 断网面板补「返回首页」）**：检查 `xzs-student` 的 `StatePanel` 及所有核心页面（首页、试卷中心、答题页、批改页、解析页、考试记录、错题本）的断网/加载失败面板，统一确保同时展示「重新加载」与「返回首页」（≥44px，点击跳 `/index`）两个按钮。
2. **D-02（P-AC-11 / T-AC-03 清除前端残留「家庭刷题」）**：全量清理 `xzs-student/src` 与 `xzs-admin/src` 中的 `启动家庭刷题` / `家庭刷题` / `home-quiz`（含 `request.js`、`dashboard/index.vue`、`do.vue`、`question-error/index.vue`、`record/index.vue`、`paper/index.vue` 等），统一改为 `启动青卷` / `青卷`。
3. **D-03（P-AC-01 彻底阻断 `mindskip.net` 外链头像请求）**：在 `xzs-student/src/layout/index.vue`、`xzs-student/src/views/user-info/index.vue`、`xzs-admin/src/views/profile/components/UserCard.vue` 中过滤外部 HTTP(S) 头像 URL（`/^https?:\/\//i` 且非当前 origin），直接回退使用本地静态头像，确保页面全流程对 `mindskip.net` 与外部域名 0 请求。
4. **D-04（P-AC-07 修复新标签页直开返回落到 `about:blank`）**：在 `do.vue`、`edit.vue`、`read.vue` 中通过 `beforeRouteEnter (to, from, next)` 记录 `hasInAppPrev = Boolean(from && from.matched && from.matched.length > 0)`；点击返回/取消时仅当 `hasInAppPrev` 为真才调用 `$router.back()`，否则直跳 `/paper/index`（`do.vue`）或 `/record/index`（`edit.vue` / `read.vue`），绝不落到 `about:blank`。
5. **错题固化 + 重建 + 两次冒烟**：
   - 在 `tools/smoke-test.ps1` 增加断言：扫描发布包 `student` 与 `admin` 静态产物，确认零命中 `家庭刷题` 与 `hm.baidu.com`；
   - 执行 `tools/build-xzs.ps1` 重建 jar → 在 `xzs-mysql` 的 `home-quiz/v1.0.3` 提交并重新导出补丁 `docs/release/xzs-3.9.0-qingjuan-v1.0.3.patch` → 更新 `tools/build-release.ps1` 的 `$Expected.Jar` 与 `docs/RELEASE-v1.0.3.md` → 执行 `tools/build-release.ps1 -Version 1.0.3` → 连续跑两次 `tools/smoke-test.ps1`（PS5.1）全量 PASS 且两次 `java.exe` 路径一致、仅监听 `127.0.0.1`；
   - 保持 `Start-Tunnel.cmd` diff=0、口令未改、不合 `main`、不 push，提交到 `chenwy2013/release-v1.0.3` 并 ≤10 行简明回报。

---

## Phase 3.5 执行状态（2026-12-31 开发自测完成）

- 目标分支与提交：
  - 主仓 `chenwy2013/release-v1.0.3`：`79051f08b9ec4ebb8f4bf278513b2933f1eb3f61`（父提交 `1536d55`，未合入 `main`、未 push）。
  - 上游二开 `xzs-mysql` `home-quiz/v1.0.3`：`30411f5`（Phase 3.5 修复，未 push）。
- [x] D-01：学生端首页、试卷中心、答题页（do）、批改页（edit）、解析页（read）、考试记录（record）、错题本（question-error）所有断网/加载失败 `StatePanel` 统一补充「返回首页」按钮（`@secondary` 跳 `/index`，`.btn` 热区 ≥44px），主按钮保留「重新加载/重试」；无效参数面板同步补充「返回首页」。
- [x] D-02：学生端 `utils/request.js`、`views/dashboard/index.vue`、`views/exam/paper/do.vue`、`views/record/index.vue`、`views/question-error/index.vue` 与管理端 `utils/request.js` 中「启动家庭刷题」全部改为「启动青卷」；源码与构建静态产物扫描零命中「家庭刷题」/`hm.baidu.com`。
- [x] D-03：`xzs-student` `layout/index.vue`、`views/user-info/index.vue` 与 `xzs-admin` `views/profile/components/UserCard.vue` 过滤外部 HTTP(S)（非当前 origin，含 `mindskip.net`）头像 URL，直接回退本地静态头像；构建产物零命中 `mindskip.net`。
- [x] D-04：`do.vue` / `edit.vue` / `read.vue` 新增 `beforeRouteEnter` 记录 `hasInAppPrev = Boolean(from && from.matched && from.matched.length > 0)`；仅站内来源才 `$router.back()`，新标签页直开分别回退 `/paper/index` 或 `/record/index`。
- [x] 回归固化：`tools/smoke-test.ps1` 扫描发布包内 student/admin 静态产物，新增 `package_static_student_admin_no_legacy_family_text` 与 `package_static_student_admin_no_baidu` 断言（零「家庭刷题」、零 `hm.baidu.com`）。
- 改动文件清单：
  - `xzs-mysql`：`source/vue/xzs-student/src/{layout/index.vue,utils/request.js,views/dashboard/index.vue,views/exam/paper/{do,edit,read}.vue,views/paper/index.vue,views/question-error/index.vue,views/record/index.vue,views/user-info/index.vue}`、`source/vue/xzs-admin/src/{utils/request.js,views/profile/components/UserCard.vue}`、构建同步的 `source/xzs/src/main/resources/static/**`、`docker/release/xzs-3.9.0.jar`。
  - 主仓：`docs/release/xzs-3.9.0-qingjuan-v1.0.3.patch`（346,406 字节，反向 `apply --check` 通过）、`tools/build-release.ps1`（`$Expected.Jar` 更新）、`tools/smoke-test.ps1`（新增静态扫描断言）、`docs/RELEASE-v1.0.3.md`。
- 构建结果：
  - `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-xzs.ps1` → `BUILD-XZS OK`；jar 40,039,639 字节，SHA256 `7c8cccaf76e7026bb88a1b904042e7a5bb1597366c4e546c520714e0a66419a7`。
  - `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-release.ps1 -Version 1.0.3` → `BUILD OK`（全部断言 PASS）；发布包 `release\qingjuan-1.0.3-win-x64.zip`，258,732,510 字节，639 文件，SHA256 `839fedafd6ebf009718207edc84c152e9fd46b65a43e5b1d5ed493353e179d06`。
- 连续两次冒烟（Windows PowerShell 5.1，`-ZipPath ...\release\qingjuan-1.0.3-win-x64.zip -CredentialsPath ...\build-artifacts\seed\seed-credentials.json -UseExpandArchive`）：
  - 第 1 次（报告 `release\smoke-report-run1.md`）：`passed=126 failed=0 exit=0`，`web_process_is_packaged_jre` 路径 `C:\Users\Public\qingjuan-smoke\unzipped\qingjuan-1.0.3\xzs-local\jre\bin\java.exe`，`web_listener_loopback_only` 仅 `127.0.0.1:19000`。
  - 第 2 次（报告 `release\smoke-report.md`）：`passed=126 failed=0 exit=0`，`java.exe` 路径与第 1 次完全一致，仅监听 `127.0.0.1:19000`；两次新增静态断言均 PASS（studentFiles=17/adminFiles=95，legacy/baidu 命中均 0）。
- 红线核对：`git diff main -- Start-Tunnel.cmd` 为空（blob 均为 `692d9eecbf8a3a5891e4b1b14831f94f9ebd2133`）；`build-artifacts/seed/xzs-seed.sql` SHA256 仍为 `0c1d0fd81626ac39…`（口令未改）；主仓工作区干净（仅保留开工前既有未跟踪 `docs/handoff/{SPEC,TASKS,TEST_REPORT,prototype}.md/html` 与 `test-evidence-v1.0.2/`）；未合入 `main`、未 push。无 `scripts/verify.ps1` / `docs/FEATURE_MAP.md`。临时日志均存 `D:\05 Project\90 临时文件\`（`qingjuan-p35-*.log`）。
