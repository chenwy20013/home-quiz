# 青卷（qingjuan）v1.0.3 发布说明（Phase 2 UI 重设计 + Phase 1 后端安全修复）

- 发布分支：`chenwy2013/release-v1.0.3`（基于 `main @ 722ed47` / tag `v1.0.2`，未合入 `main`、未 push）
- 上游二开：`xzs-mysql` 的 v1.0.3 二开分支（最新提交 `30411f5`，基于上游 `3b95aa8`）
- 应用正式名称：**青卷**（学生端无副标，页面 `<title>` 为 `青卷`）；管理端：**青卷 · 管理端**（页面 `<title>` 为 `青卷 · 管理端`）；仓库/目录名统一为 `qingjuan`
- 发布日期：2026-12-31
- 发布包：`release\qingjuan-1.0.3-win-x64.zip`（本机构建产物，不纳入 Git）
- 验收状态：开发自测（可复现构建 + Windows PowerShell 5.1 全量冒烟 126/126 PASS + Phase 3.5 黑盒阻断缺陷 D-01~D-04 修复）完成；正式复验/真机验收待测试工程师与架构设计师执行。

## 1. 需求与范围

- 需求依据：已锁定 `docs/handoff/PRD.md`（v2.1 `LOCKED`）与高保真原型 `docs/handoff/prototype.html`；技术契约 `docs/handoff/SPEC.md`。
- 技术栈：保持 Vue 2.7 + ElementUI 2.15.14 既有前端栈；**零新增后端接口、不改数据库表结构**；保留 Phase 1 全部后端修复与纯行为修复。
- 明确未做：不迁移 Vue 3/React/Tailwind；不重制源题库扫描图；不改 `Start-Tunnel.cmd`；不改运行库（`xzs-local/mysql-data`）与种子库（`build-artifacts/seed/*`）任何账号口令；不引入错题间隔重复算法/知识点视频等新业务。

## 2. 后端二开（`xzs-mysql`，保留 Phase 1）

对应补丁 `docs/release/xzs-3.9.0-qingjuan-v1.0.3.patch`（346,406 字节，仅源码可读改动，排除 `static/` 构建产物与二进制 jar）：

- **B-01 学生拿卷去答案**：`POST /api/student/exam/paper/select/{id}` 走 `ExamPaperService.studentExamPaperToVM(id)`，返回前将全部题目 `correct`、`correctArray`、`analyze` 置为 `null`；试卷不存在返回 `RestResponse.fail(2, "试卷不存在")`，不再 NPE 500；管理端 `examPaperToVM` 与交卷后 `/read/{id}` 保持完整答案与解析返回。
- **B-02 答卷 read/edit 越权与不存在友好错误**：`read/{id}` 与 `edit` 校验答卷存在且 `createUser == 当前用户`，越权或不存在统一返回 `code=403`（“无权访问该答卷”/“无权操作该答卷”），不返回 500、不泄露存在性。
- **B-03 综合简答题批改 SQL 修复（D-01）**：`ExamPaperQuestionCustomerAnswerMapper.xml` 由多条 `update` 语句（`updateScore`）改为单条 `updateScoreById`（按 `id` 且限定 `exam_paper_answer_id` 更新 `customer_score`、`do_right`）；`judge` 事务内逐条更新并校验条目归属当前答卷与仅待批改题目，更新行数不一致回滚；未开启 `allowMultiQueries=true`。
- **F-04 配套字段**：`ExamPaperAnswerPageResponseVM` 增加 `examPaperId`（不改库结构），供学生端试卷中心与首页标记已做/未做。

## 3. Phase 2 前端 UI 重设计

### 3.1 设计系统与公共组件

- 学生端 `xzs-student/src/styles/tokens.scss` + `element-override.scss`、管理端 `xzs-admin/src/styles/tokens.scss` + `element-override.scss`：集中定义暖纸白 `--bg-canvas: #F7F5F0`、卡片白 `#FFFFFF`、次级底 `#EFECE5`、细边框 `#E4DFD5`、墨色文字 `#1C242B / #52606D / #7B8794`、静谧墨青主色 `#1E5F5C`、生物 `#1F7A5A` / 化学 `#2B5B9E` 双色、语义色 `#1F7A5A / #C23B2B / #B86B11`、管理端深石板青 `--admin-shell: #1E2A32`。
- 护眼与字号切换：默认暖纸白 / `[data-theme="sage"]` 柔绿纸；标准 17px / `[data-fontsize="large"]` 大字 19px；纯 CSS 属性 + `localStorage`（`hq_theme` / `hq_fontsize`），学生端顶栏提供 ≥44px 切换按钮。
- 字体与数字：本地离线字体栈（PingFang SC / MiSans / HarmonyOS Sans SC / Microsoft YaHei），倒计时、分数、题号、KPI 启用 `font-variant-numeric: tabular-nums`；无 Google Fonts 等外链字体。
- 触控与图标：全局按钮/输入/题号/筛选芯片/管理端操作按钮 ≥44px，选项最小高度 52px；纯图标按钮带 `aria-label`；全站不使用 Emoji 图标。
- 公共组件：`components/ImageLightbox.vue`（配图放大灯箱，支持 1.0×/1.5×/2.0× 缩放、滚动/拖动与 ≥44px 关闭按钮，答题/批改/解析/错题本复用）；`components/StatePanel.vue`（统一中文错误/空态块，提示文案 + 重试/返回按钮）。
- Sticky 与溢出约束：所有 sticky 元素到滚动根之间无 `overflow: hidden/auto/scroll` 祖先；`html/body/#app/.admin-shell` 等统一使用 `overflow-x: clip` 防横向溢出。实测学生顶栏、答题顶栏、横屏答题卡侧栏（top=84）、竖屏底部操作条（bottom=1280）、管理端侧栏（top=0）吸顶/吸底正常。

### 3.2 学生端 7 页（`xzs-student`）

1. **全局壳体与登录**：`public/index.html` `<title>青卷</title>`，无百度统计；64px sticky 顶栏（品牌“青卷”无副标、首页/试卷中心/考试记录/错题本 4 主入口、护眼/字号切换、本地头像失败回退、退出）；单行合规页脚 `青卷 · 基于 xzs 开源考试系统本地定制 © 2019-2026`。登录页暖纸居中 440px 卡片，副说明“高三生物 · 化学真题练习（局域网离线版）”，账号/密码 48px、16px，密码显隐 ≥44px，登录按钮 48px，隐藏注册入口，忘记密码弹中文弹窗，失败保留账号并展示 `role="alert"` 错误。
2. **首页**：移除 330px 轮播；无数据隐藏“任务中心”“时段试卷”；问候与快捷入口；扫描 `sessionStorage` 中 `hq_exam_draft_*` 条件渲染“继续上次未交卷练习”条（卷名/学科/已答进度/剩余时间/继续答题）；生物/化学双学科进度卡（复用 `dashboardApi.index`、`examPaperApi.pageList`、`examPaperAnswerApi.pageList`、`questionAnswerApi.pageList` 聚合，零新增接口）；推荐试卷响应式 3/2/1 列（无 `show1.png` 同图占位）；最近练习记录直达去批改/看解析。
3. **试卷中心**：生物/化学分段切换 + 全部/未做/已做筛选 + 卷名关键词实时搜索（不失焦、一键清空 ≥44px）；单科 `pageSize:200` + 答卷 `pageSize:500` 前端聚合已做/待批改状态；卡片行列表（题数/总分/状态标签）与客户端 20 条/页分页；无匹配中文空态 +「重置筛选」；错误重试。
4. **答题页**：64px sticky 顶栏（返回触发离开确认并兼容 `history.length <= 1` 回退 `/paper/index`、学科徽标、试卷标题、等宽倒计时 ≤5 分钟琥珀预警、横屏进度胶囊、≥44px 交卷）；草稿恢复提示条（清空重做/知道了）；题干 17px（竖屏 ≥16px，行高 1.75）；单选/多选/判断固定单列竖排 ≥52px 整行可点带字母徽标；多选全取消/填空与简答清空时 `completed` 即时回退绿标；读图题白底画框与“放大读图”灯箱；简答 textarea min-height 120px/16px + 自动保存提示；横屏 296px sticky 答题卡（≥44×44 题号、锚点平滑跳转扣减顶栏、只看未答题）；竖屏 sticky 底部操作条（答题卡弹窗 + 交卷）；交卷二次确认含已答/未答数与未答题号、防重提交、成功后清草稿并解除离开拦截；无效/缺 id 与断网中文错误面板+重试/返回。
5. **结果/批改/解析页**：顶部成绩概览卡（大号等宽得分/总分、客观题答对、耗时、批改状态）；筛选全部/只看错题/待批改主观题；`QuestionAnswerShow` 客观题强制只读禁用并按绿对/红误选高亮；主观题 ≥44px 给分芯片 +「提交批改」调用 `/edit`，成功后总分更新且状态变“已完成”；每题暖灰解析块（正确答案/题目解析/批改说明）与配图灯箱；缺少/无效 id 与断网中文兜底。
6. **考试记录**：卡片列表（卷名、学科徽标、提交时间、耗时、得分/总分、待批改/已完成标签、≥44px 去批改/查看解析按钮）；中文空态、断网重试、分页保留。
7. **错题本**：全部/生物/化学筛选（计数）；横屏左 340px 列表右详情双栏，竖屏上下流且点击错题后平滑滚动到详情卡；详情保留原图放大灯箱、我的作答/误选高亮、正确答案与解析；错误重试与空态。

### 3.3 管理端 4 页（`xzs-admin`）

- `public/index.html` `<title>青卷 · 管理端</title>`，无百度统计；`main.js` 统一标题；`request.js` 网络/超时/HTTP 异常中文化。
- **壳体**：暖纸画布 + 深石板青 `#1E2A32` sticky 侧栏，顶部/侧栏品牌“青卷 · 管理端”；平板竖屏（≤1023px，含 800×1280）侧栏转顶部横向滑动导航，页面零横向溢出；完整保留概览/学生/试卷/题目/任务/学科/成绩/消息/日志入口与原有权限路由。
- **登录页**：暖纸居中卡片、标题“青卷 · 管理端”、密码显隐 ≥44px、错误 `role="alert"`、黄色安全提示条（管理员密码切勿与学生账号相同、开启公网隧道前先改强密码）。
- **概览首页**：4 张暖纸 KPI 卡（试卷总数、题目总数、答卷总数、答题总数，等宽数字）+ 两张趋势图表（自适应容器宽度、零溢出）；加载失败中文错误与重试。
- **学生账号列表**：一次加载全部学生后前端按用户名/真实姓名实时过滤（输入不失焦）+ 清空按钮，无匹配中文空态与「重置搜索」；保留新增/编辑/日志/启停用/删除与分页；操作按钮与分页 ≥44px；表格横向滚动容器，页面零溢出。
- **试卷列表**：保留试卷 ID/年级/学科查询与重置、添加/编辑/删除与分页；新增按名称/学科关键词实时筛选（不失焦）+ 清空与无匹配中文空态「重置搜索」；表格横向滚动容器，页面零溢出。

## 4. 构建、合规与实测结果

- 二开 jar：`xzs-mysql\docker\release\xzs-3.9.0.jar`，大小 **40,039,639 字节**，SHA256 **`7c8cccaf76e7026bb88a1b904042e7a5bb1597366c4e546c520714e0a66419a7`**。
- 发布包：`release\qingjuan-1.0.3-win-x64.zip`，大小 **258,732,510 字节（246.75 MB）**，SHA256 **`839fedafd6ebf009718207edc84c152e9fd46b65a43e5b1d5ed493353e179d06`**，**639 个文件**；staging 639 文件（751,596,840 字节）；既有 `1.0.0`/`1.0.1`/`1.0.2` 历史 zip 未覆盖。
- 构建脚本：`tools/build-xzs.ps1`（Vue 生产构建并同步静态资源 → `mvnw.cmd clean package` → 复制 jar 并打印 SHA256）；`tools/build-release.ps1` 更新 `$Expected.Jar` 为最新 jar SHA256，版本 `1.0.3`，强制项全部 PASS（禁止路径 0 命中、个人路径泄漏 0 命中、launcher 编码契约 0 问题、必需文件 30 项齐全、zip 全量解压往返 639 文件 0 不一致）。
- 发布包文档：`docs/release/使用说明.txt`（“青卷 v1.0.3”说明与 Phase 1/2 变更、弱口令/强密码/公网隧道/清晰度风险说明）、`docs/release/xzs-SOURCE-OFFER.txt`（1.0.3 二开事实、Phase 1 后端修复 + Phase 2 UI 重设计摘要、补丁/源码获取）、`docs/release/初始账号密码.template.txt`（标题改“青卷”，保留弱口令/同密/隧道风险提示）；`docs/handoff/PRD.md`（LOCKED）纳入主仓库本分支提交；`TEST_REPORT.md` 与临时证据不提交。
- 冒烟（Windows PowerShell 5.1，`tools/smoke-test.ps1 -ZipPath ... -UseExpandArchive`）：**126 通过 / 0 失败 / 126 项断言**，退出号 0，连续两次均 PASS，报告 `release\smoke-report-run1.md` 与 `release\smoke-report.md`。在原有断言上新增 `package_static_student_admin_no_legacy_family_text` 与 `package_static_student_admin_no_baidu`，扫描发布包内 student/admin 静态产物确认零命中原生旧品牌「家庭刷题」与 `hm.baidu.com`；T-AC-01 后端拿卷去答案/越权 403/主观题批改闭环与 DB 更新/无 SQL 报错全部回归 PASS。
- 开发自测 UI（Edge headless CDP，隔离 `release\staging\qingjuan-1.0.3` 种子空库，线程/端口 19100/19010，日志与脚本存 `D:\05 Project\90 临时文件\qingjuan-ui-*`，不纳入仓库）：**80 项检查全部 PASS**。覆盖：登录品牌/触控/显隐/忘记密码/错误保留账号；首页无轮播、双学科卡、推荐卷、主题与字号切换、advisory sticky；试卷中心搜索不失焦/清空/空态重置/学科计数/分页；答题页 sticky 顶栏与横屏侧栏/竖屏底栏、单列 ≥52px 选项与 16px 文字、灯箱 1.0×→2.0×、多选取消复位、草稿恢复提示与首页继续练习、清空重做、交卷确认未答数、记录→批改→完成→解析闭环；错题本分栏/筛选/详情切换/竖屏单列滚动；管理端登录安全提示、4 KPI+双图表、侧栏 sticky/竖屏横向、学生/试卷列表筛选不失焦/空态重置/表格内滚动/按钮 ≥44px；所有遍历页面 1280×800 与 800×1280 均 `scrollWidth <= clientWidth` 且无未捕获运行时错误。
- 红线核对：`git diff main -- Start-Tunnel.cmd` 为空；`xzs-local/mysql-data` 与 `build-artifacts/seed/*` 未修改；无新增后端接口/库表迁移；未合入 `main`、未 push。

### 4.1 Phase 3 收尾：全量更名（青卷 / qingjuan）、目录重命名与冒烟防火墙弹窗修复

- **目录与命名**：项目根目录由旧名重命名为 `D:\05 Project\qingjuan`（完整保留 `.git`、`docs/handoff`、`xzs-mysql`、`build-artifacts`、`release`、`backups`、`源题库PDF` 等）；根目录中文启动脚本更名为 `启动青卷.cmd` / `停止青卷.cmd`；包名、补丁名（`xzs-3.9.0-qingjuan-v1.0.3.patch`）、备份前缀（`qingjuan-backup-*.sql`）、`VERSION=qingjuan 1.0.3` 与现役文档统一为 `青卷` / `qingjuan`；历史归档 `docs\RELEASE-v1.0.0~1.0.2.md` 未篡改历史产物名，`Start-Tunnel.cmd` 未修改。
- **冒烟防弹窗修复**：`xzs-local\Start-Xzs.ps1` 新增 `-LoopbackOnly` 开关，开启时附加 `--server.address=127.0.0.1` 仅监听回环并跳过防火墙配置，未开启时保持 `server.address=0.0.0.0`；`tools\smoke-test.ps1` 默认固定工作目录 `C:\Users\Public\qingjuan-smoke`（测前清空复用、测后清理）并传入 `-LoopbackOnly`，报告与断言输出 `java.exe` 完整路径及 `127.0.0.1` 仅回环监听；未清理或修改宿主机已有防火墙规则。
- **新路径实测（Windows PowerShell 5.1）**：`tools\build-release.ps1 -Version 1.0.3` 全部断言 PASS，生成 `release\qingjuan-1.0.3-win-x64.zip`（258,732,510 字节，SHA256 见上，639 文件）；连续两次执行 `tools\smoke-test.ps1` 均 **126/126 PASS**，解压后的 `java.exe` 路径两次一致：`C:\Users\Public\qingjuan-smoke\unzipped\qingjuan-1.0.3\xzs-local\jre\bin\java.exe`，Web 监听仅为 `127.0.0.1:19000`；本机 `xzs-local\Start-Xzs.cmd -NoPause -NoOpenBrowser -SkipFirewall` 启动就绪（学生端/管理端 HTTP 200）后经 `xzs-local\Stop-Xzs.ps1` 优雅停止，端口 `3308`/`8000` 释放且无残留 `java.exe`/`mysqld.exe` 进程（本机 `xzs-local` 无内置 JRE，实测通过 `QINGJUAN_JAVA` 指定运行环境；旧名 `HOMEQUIZ_JAVA` 保留回退兼容）。

### 4.2 Phase 3.5：修复黑盒复验阻断缺陷 D-01 ~ D-04 与回归固化

- **D-01 断网/错误面板补齐「返回首页」**：学生端首页、试卷中心、答题页、批改页、解析页、考试记录、错题本的所有加载失败/错误 `StatePanel` 统一提供「重新加载/重试」与「返回首页」按钮（跳 `/index`，`btn` 热区 ≥44px）；无效参数面板同步补充「返回首页」次要按钮。
- **D-02 清除旧品牌残留**：学生端 `request.js`、`dashboard/index.vue`、`do.vue`、`record/index.vue`、`question-error/index.vue` 与管理端 `request.js` 中的「启动家庭刷题」全部改为「启动青卷」；`xzs-student/src` 与 `xzs-admin/src` 扫描零命中「家庭刷题」/`home-quiz`/`hm.baidu.com`。
- **D-03 离线零外联头像**：`xzs-student` 布局与 `user-info`、`xzs-admin` `UserCard.vue` 对外部 HTTP(S) 头像 URL（`/^https?:\/\//i` 且非当前 origin，含 `mindskip.net`）直接回退本地静态头像，构建后静态产物零命中 `mindskip.net`。
- **D-04 新标签页直开返回兜底**：`do.vue` / `edit.vue` / `read.vue` 通过 `beforeRouteEnter` 记录 `hasInAppPrev = Boolean(from && from.matched && from.matched.length > 0)`；仅站内来源才 `$router.back()`，新标签页直开时分别回退 `/paper/index` 或 `/record/index`，不再落到 `about:blank`。
- **回归固化与实测**：`tools/smoke-test.ps1` 新增发布包 student/admin 静态产物扫描断言（零「家庭刷题」、零 `hm.baidu.com`）；`tools/build-xzs.ps1` 产出 jar（40,039,639 字节，SHA256 见 §4）；`xzs-mysql` 提交 `30411f5`；补丁 `docs/release/xzs-3.9.0-qingjuan-v1.0.3.patch` 重导出（346,406 字节，反向 `apply --check` 通过）；`tools/build-release.ps1 -Version 1.0.3` 全部断言 PASS；连续两次 `tools/smoke-test.ps1` 均 **126 passed / 0 failed / exit 0**，两次 `java.exe` 路径一致且 Web 仅监听 `127.0.0.1:19000`；`Start-Tunnel.cmd` diff=0、种子/运行库口令未改。

## 5. 风险说明

- **弱口令与同密码风险**：初始学生密码为 6 位纯数字弱口令，极易被猜测；若管理端与学生端复用同一密码，学生端密码泄露将导致管理端同时失守。本版本未改动任何初始账号口令，请首次使用后立即分别改为不同的强密码（建议 ≥12 位，含大小写字母、数字与符号，不含姓名/生日/连续数字）。学生端登录页“忘记密码?”仅提示联系家长在管理端重置；管理端登录页已增加黄色安全提示条。
- **公网隧道暴露面风险**：`Start-Tunnel.cmd` 未作任何修改。开启 Cloudflare 临时公网隧道会把包含管理端的整站暴露到公网；叠加弱口令与上游开放注册接口风险，强烈建议不对公网开放管理端，如确需使用须先把两端改成不同强密码并短开即关。
- **含图题清晰度限制**：含图题在白色画框内 `max-width:100%; height:auto` 不裁切不变形；新增 1.0×/1.5×/2.0× 灯箱改善读图，但受源图分辨率上限限制，2x/3x 高分屏放大时个别配图仍可能略糊，本版本未重制题库图片。
- **其他边界**：HTTP 明文、同 Wi-Fi 可访问管理端、上游开放注册接口未移除（仅隐藏学生端入口）、`xzs-3.9.0.jar` 文件名不变但为二开版本、`mysql-root.ini`/`application-local.properties`/`初始账号密码.txt` 含明文凭据。

## 6. 验收边界与待人工项

- 自动化冒烟对真实防火墙/UAC 仍跳过（沿用 `-SkipFirewall` 与隔离桩测），不改宿主机真实防火墙。
- 本机 UI 实测为 Microsoft Edge headless（1280×800/800×1280）+ 隔离种子空库，不等同小米 Pad 8 真机/澎湃 OS 浏览器，不替代测试工程师的 AVD `MiPad8_API35` 与真机正式黑盒验收（P-AC-01 ~ P-AC-12、T-AC-01/02）。
- 未在本次实现中覆盖：错题本按知识点/错误次数排序与间隔复习、源题库高清矢量重绘、家长端学习周报（均属 PRD 明确 Backlog 非本期范围）。
