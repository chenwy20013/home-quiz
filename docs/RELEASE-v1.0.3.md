# home-quiz v1.0.3 发布说明（审计问题修复与学生端体验升级）

- 发布分支：`chenwy2013/release-v1.0.3`（基于 `main @ 722ed47`，tag `v1.0.2`，未合入 `main`、未 push）
- 上游二开分支：`home-quiz/v1.0.3`（位于 `xzs-mysql`，基于上游 `3b95aa8`）
- 发布日期：2026-12-31
- 发布包：`D:\05 Project\home-quiz\release\home-quiz-1.0.3-win-x64.zip`（本机构建产物，不纳入 Git）
- 验收状态：开发自测（可复现构建 + Windows PowerShell 5.1 全量冒烟）完成；正式黑盒验收待测试工程师与架构设计师执行。

## 1. 变更范围

### 1.1 后端二开（`xzs-mysql`，AGPLv3 二开补丁 `docs/release/xzs-3.9.0-home-quiz-v1.0.3.patch`）

- **B-01 学生拿卷去答案**：`POST /api/student/exam/paper/select/{id}` 走新增 `ExamPaperService.studentExamPaperToVM(id)`，返回前将全部 `titleItems[*].questionItems[*]` 的 `correct`、`correctArray`、`analyze` 置为 `null`；`selectByPrimaryKey(id) == null` 时返回 `RestResponse.fail(2, "试卷不存在")`，不再 NPE 500。管理端 `examPaperToVM(id)` 与交卷后 `/read/{id}` 保持完整答案与解析返回。
- **B-02 答卷 read/edit 横向越权与不存在友好错误**：
  - `read/{id}`：答卷不存在或 `createUser != 当前用户` 统一返回 `RestResponse.fail(403, "无权访问该答卷")`，不泄露答卷是否存在；
  - `edit`：方法入口即校验答卷存在性与 `createUser`，否则统一返回 `RestResponse.fail(403, "无权操作该答卷")`。
- **B-03 综合简答题批改 SQL 修复（D-01）**：`ExamPaperQuestionCustomerAnswerMapper.xml` 移除多语句 `updateScore`（`<foreach>` 拼接多条 `update ... ;`），新增单条 `updateScoreById`（按 `id` 且限定 `exam_paper_answer_id` 更新 `customer_score`、`do_right`）；`ExamPaperQuestionCustomerAnswerServiceImpl.updateScore(examPaperAnswerId, updates)` 在 `judge` 的 `@Transactional` 事务内逐条更新，列表为空安全跳过；`judge` 校验提交条目必须属于当前答卷且仅允许修改待批改题目，更新行数不一致抛异常回滚。未开启 `allowMultiQueries=true`。
- **F-04 配套字段**：`ExamPaperAnswerPageResponseVM` 新增 `examPaperId` 字段（不改库结构），供学生端试卷中心标记已做/未做。

### 1.2 学生端前端体验修复（`source/vue/xzs-student`）

- **F-01 触控热区与单列选项**：`.q-content` 单选/多选选项固定单列竖排，`min-height: 48px`；顶部答题卡题号 44×44px 且自动换行；全局按钮、输入框、表格行内按钮、弹窗按钮高度/宽度 ≥44px。
- **F-02 字号升级**：题干 17px、选项与解析正文 16px、行高 1.7–1.75；题号/按钮/列表/表格 ≥14–15px；登录卡片宽 420px（小屏 100% 自适应），输入字号 16px。
- **F-03 首页瘦身与家庭场景化**：移除 330px 轮播图；无数据时隐藏“任务中心”“时段试卷”整个区块；新增“试卷中心 / 错题本”快捷引导；固定试卷去掉 5 张同图 `show1.png` 占位图，改为按卷名识别生物/化学的学科色带与徽标卡片 + 响应式网格（桌面/平板横屏 4 列、中等 3 列、平板竖屏 2 列、窄屏 1 列）；节标题左色条统一为品牌主色 `#0081C6`。
- **F-04 试卷中心搜索与筛选**：学科标签页内新增名称关键词搜索（即时过滤、可清空）与“全部 / 未做 / 已做”筛选及表格状态列；拉取当前用户 `pageList({pageIndex:1,pageSize:500})` 提取 `examPaperId` 作为已做集合，拉取单科单类型试卷 `pageSize:200` 在前端做名称模糊筛选、状态筛选与客户端分页；工具栏自动换行无横向溢出。
- **F-05 死链、反馈与异常兜底**：
  - 登录页标题改为“家庭刷题系统”，移除注册入口；忘记密码改为中文弹窗引导联系家长在管理端重置；密码框增加眼睛图标显隐切换；
  - 答题页/批改页“取消”按 `history.length > 1` 返回否则跳回 `/paper/index` / `/record/index`；顶部固定栏右侧新增“交卷”/“提交批改”按钮；答题页提交前弹中文二次确认（显示已答/未答题数）并加防重复提交锁；批改页 `QuestionAnswerShow` 对客观题只读展示，仅主观题（判断为待批改）可打分；
  - `utils/request.js` 将网络错误/超时/HTTP 异常统一转为中文提示；首页、试卷中心、答题页、批改页、查看页、考试记录、错题本均补 `.catch()` 中文错误态与“重试”按钮，缺少有效 `id` 或无效 `id` 时显示中文提示与返回入口，不白屏。
- **F-06 草稿、复位与离开提醒**：`do.vue` 使用 `sessionStorage` 键 `hq_exam_draft_<userName>_<paperId>` 保存 `answerItems/doTime/remainTime/updatedAt`，作答变更与每秒计时均更新；刷新时校验题目列表一致后恢复作答、已答标记与剩余时间；交卷成功立即清除；`QuestionEdit.vue` 单选/判断/简答按 `content` 非空、多选按 `contentArray.length > 0`、填空按任一空非空重算 `completed`（清空即回退答题卡绿标，填空改 `$set` 保证响应式）；`beforeunload` 与 `beforeRouteLeave` 在存在未交卷进度时提醒，交卷成功解除监听。
- **F-07 品牌文案、页脚、外链清理与图片**：学生端与管理端 `public/index.html` 及 `main.js` 移除 `hm.baidu.com` 与 `_hmt.push` 调用；学生端 `layout` 页脚移除思多多/维多多/小程序码/推广外链，精简为简洁版权页脚（`Copyright ©2019-2026 武汉思维跳跃科技有限公司 版权所有 · 家庭刷题系统`）；头像加载失败回退本地头像；含图题图片保持 `max-width:100%; height:auto`。

### 1.3 构建、合规与文档

- 新增 `tools/build-xzs.ps1`（PS 5.1 兼容、ASCII 输出、UTF-8 BOM/CRLF）：构建 Vue 静态资源并同步到 `source/xzs/src/main/resources/static/{student,admin}`；自动解压 `node_modules.zip`、移除 Node 26 不兼容的 `node-sass` 并按需安装 `sass@1.77.8`（设置 `NODE_OPTIONS=--openssl-legacy-provider`）；自动补全 `.mvn/wrapper` 后以 `JAVA_HOME=D:\Android\Jdk17`（或 `-JavaHome`）调用 `mvnw.cmd` 打包并复制到 `xzs-mysql\docker\release\xzs-3.9.0.jar`，打印 jar 大小与 SHA256。
- 学生端/管理端 `package.json` 将 `node-sass` 最小替换为 `sass@^1.77.8`（`package-lock.json` 未改，构建脚本负责安装 sass）。
- 新增二开补丁 `docs/release/xzs-3.9.0-home-quiz-v1.0.3.patch`（相对上游 `3b95aa8` 的源码 diff，不含 `static/` 构建产物与二进制 jar，113,954 字节）。
- `docs/release/xzs-SOURCE-OFFER.txt` 升至 `1.0.3`，明确披露 `xzs-3.9.0.jar` 为基于上游 3.9.0 的二开版本、修改摘要、构建说明、补丁与完整源码获取方式；`docs/release/使用说明.txt`、`docs/release/初始账号密码.template.txt` 同步弱口令/同密码风险、公网隧道暴露面风险与 2x 含图题清晰度限制。
- `tools/build-release.ps1` 默认 `-Version` 升至 `1.0.3`，`$Expected.Jar` 更新为新 jar SHA256，并将补丁打入发布包 `licenses\` 目录及必需文件校验。
- `tools/smoke-test.ps1` 新增 v1.0.3 回归断言：拿卷无答案与不存在友好错误、越权/不存在返回 403、综合简答题交卷→批改→完成闭环与数据库更新、篡改条目 id 拒绝、无 SQL 语法报错日志、答卷分页 `examPaperId`、jar 静态资源无百度统计与学生端/管理端标题、发布包文档与风险披露、补丁存在、`tools/build-xzs.ps1` BOM/CRLF/PS5.1 解析。

## 2. 风险说明

- **弱口令与同密码风险**：初始学生密码为 6 位纯数字弱口令，极易被猜测；若管理端与学生端复用同一密码，学生端密码泄露将导致管理端同时失守。为遵守“不修改运行库与种子库任何账号口令”的红线，本版本未改动任何初始账号密码，请首次使用后立即将管理端与学生端分别改为不同的强密码（建议 ≥12 位，含大小写字母、数字与符号，不含姓名/生日/连续数字）。学生端登录页“忘记密码?”仅提示联系家长在管理端重置。
- **公网隧道暴露面风险**：`Start-Tunnel.cmd` 未作任何修改。开启 Cloudflare 临时公网隧道会把包含管理端的整站暴露到公网，任何拿到链接者可访问学生端、管理端登录页并可触达上游开放注册入口，叠加初始弱口令与开放注册存在现实滥用风险。强烈建议不对公网开放管理端；如确需使用，须先改强密码并短开即关（用完立即 Ctrl+C 关闭），不要转发链接到公开场合，日常仅使用家庭局域网/本机访问。
- **含图题 2x 源图清晰度限制**：含图题图片按 `max-width:100%; height:auto` 展示、不拉伸超过原始尺寸；受原始题库配图分辨率上限限制，2x/3x 高分屏或放大查看时个别配图可能略糊，本版本未重制题库图片，必要时请放大页面或对照纸质原书。
- **其他边界**：HTTP 明文、同 Wi-Fi 可访问管理端、上游开放注册接口未移除（仅隐藏学生端注册入口）、`xzs-3.9.0.jar` 文件名保持不变但内容为二开版本（已披露与提供补丁）、`mysql-root.ini`/`application-local.properties`/`初始账号密码.txt` 含明文凭据、`mysql-data` 与 `seed` 未改动。

## 3. 构建与发布包（实际执行）

- 构建命令（Windows PowerShell 5.1）：
  `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-xzs.ps1 -JavaHome "D:\Android\Jdk17"`（实际默认参数等价可省略 `-JavaHome`）
- 二开 jar：`D:\05 Project\home-quiz\xzs-mysql\docker\release\xzs-3.9.0.jar`
  - 大小：**40,018,400 字节**
  - SHA256：**`14eb9450f5e5f0c99ea09bc30527214246ceef0dfe2e44fc786b14f0d89148cc`**
  - 说明：构建脚本对 Maven 打包使用 `clean package`，避免旧版 static 静态资源残留在 jar 中。
- 发布脚本命令（Windows PowerShell 5.1）：
  `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\build-release.ps1 -Version 1.0.3`
- 构建结果：`BUILD OK`，退出码 0。
- 发布包：`D:\05 Project\home-quiz\release\home-quiz-1.0.3-win-x64.zip`
  - 大小：**258,660,140 字节（246.68 MB）**
  - SHA256：**`a3fb8b77161e27be1324223f7cd55816cf1a6a286e49e83435a5ea0d6e31840c`**
  - 文件数：**639**（含新增 `licenses\xzs-3.9.0-home-quiz-v1.0.3.patch`），条目均以 `/` 分隔位于 `home-quiz-1.0.3/` 下
- Staging：`release\staging\home-quiz-1.0.3\`，**751,340,175 字节（716.53 MB）**，639 个文件，`CHECKSUMS.sha256` 638 条
- 构建断言全部 PASS：输入资产 SHA256 匹配（含新 jar）、MySQL PE 导入 0 未解析并复制 17 个运行库 DLL、禁止项 0 命中、个人路径泄漏扫描 0 命中、编码契约 0 问题、必需文件 30 项齐全、zip 全量解压往返 639 文件 0 不一致。
- 既有发布包未覆盖：`home-quiz-1.0.0-win-x64.zip`、`home-quiz-1.0.1-win-x64.zip`、`home-quiz-1.0.2-win-x64.zip` 保持不变。

## 4. 冒烟测试（`release\smoke-report.md`）

- 运行命令（Windows PowerShell 5.1）：
  `powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\smoke-test.ps1 -ZipPath "D:\05 Project\home-quiz\release\home-quiz-1.0.3-win-x64.zip" -CredentialsPath "D:\05 Project\home-quiz\build-artifacts\seed\seed-credentials.json" -ReportPath "D:\05 Project\home-quiz\release\smoke-report.md" -UseExpandArchive`
- 结果：**PASS（121 通过 / 0 失败 / 121 项断言）**，退出号 0；Windows PowerShell 5.1.26100.10248；`Expand-Archive` 解压至独立 ASCII 临时目录，使用高位端口 `19000/19080`，结束后进程残留 0、临时目录已清理；未触碰主工作区 `xzs-local\mysql-data`、端口 `3308/8000` 或宿主机真实防火墙。
- 全流程实测：首次启动使用 `seed\xzs-seed.sql` 退出码 0；题库 2396（生物 1000 / 化学 1396）、试卷 121（生物 50 / 化学 71）、账号 2；admin/student 登录 API HTTP 200 且 `code=1`；幂等重启配置哈希/mtime/PID 不变；备份文件有效且含 `CREATE TABLE` / `INSERT INTO` / `USE xzs`；停止后端口释放、残留进程 0；停止后重启数据保持；最终停止与重复停止退出码 0。
- 新增 18 项 v1.0.3 回归断言全部 PASS（总断言数由 103 增至 121）：

| 断言 | 覆盖 | 实测摘要 |
|---|---|---|
| `package_jar_static_no_baidu` | AC-05/F-07 | 发布包内 jar 的 `BOOT-INF/classes/static/{student,admin}/index.html` 均含“家庭刷题系统/家庭刷题系统管理端”标题，扫描 jar 内全部 111 个静态 html/js 文件 `hm.baidu.com`/`_hmt.push` 命中 0（旧版 static 残留为 0） |
| `package_jar_is_v103_build` | AC-08 | 包内 jar SHA256 与 v1.0.2 基线不同，为 `14eb9450…48cc` |
| `package_docs_version_and_dll_disclosure_103` | AC-08/EDGE-07 | 包内 `VERSION=home-quiz 1.0.3`，使用说明为 v1.0.3，SOURCE-OFFER 为 1.0.3 且含二开、补丁、`build-xzs.ps1` 与 17 个 DLL 披露 |
| `package_docs_risk_disclosure_103` | EDGE-07 | 包内使用说明包含弱口令、强密码、公网隧道、`Start-Tunnel.cmd`、管理端、清晰度等风险说明 |
| `package_source_patch_present` | AGPLv3 | 包内 `licenses\xzs-3.9.0-home-quiz-v1.0.3.patch` 存在，含 `studentExamPaperToVM`、`updateScoreById`、`ExamPaperAnswerController.java` 与学生端 Vue 改动 |
| `student_paper_select_strips_answers` | AC-01/B-01 | 学生 `POST /api/student/exam/paper/select/3` 返回 HTTP 200、`code=1`、20 题；`correct`/`correctArray`/`analyze` 字段齐全且非空值 0 个 |
| `student_paper_select_missing_friendly` | AC-01/B-01 | `select/999999` 返回 HTTP 200、`code=2`、“试卷不存在”，非 500 |
| `student_answer_read_forbidden_other` / `student_answer_read_forbidden_missing` | AC-02/B-02 | 学生读取 admin 名下答卷 id 与不存在 id 均 HTTP 200、`code=403`、“无权访问该答卷”，消息完全一致不泄露存在性 |
| `student_answer_edit_forbidden_other` / `student_answer_edit_forbidden_missing` | AC-02/B-02 | 学生编辑他人答卷或不存在答卷均 HTTP 200、`code=403`、“无权操作该答卷”，消息完全一致 |
| `subjective_submit_wait_judge` | AC-03/B-03 | 含 19 单选 + 1 简答题（题 60，10 分）的试卷 3 交卷 `code=1`，DB 新答卷 `status=1`（待批改）且 `user_score=system_score` |
| `student_answer_read_owner_has_solution` | AC-01/B-01 | 本人交卷后 `read/{id}` 返回 `code=1`、20 条 answerItems、20 道题均带非空答案/解析（管理端/交卷后返回答案不受影响） |
| `subjective_edit_success_score` | AC-03/B-03 | 按 read 回显提交批改（主观题给满分 10 分），`code=1`，返回总分由 9 分更新为 19 分 |
| `subjective_edit_db_completed` | AC-03/B-03 | DB `t_exam_paper_answer.status=2`、`user_score=190`、`question_correct=4`；`t_exam_paper_question_customer_answer` 题 60 行 `customer_score=100`、`do_right=1` |
| `student_answer_read_after_judge_consistent` | AC-03 | 批改后再次 `read/{id}`：总分 19、主观题 `doRight=true`、`score=questionScore=10` |
| `student_answer_pageList_completed_with_examPaperId` | AC-03/F-04 | 答卷分页返回该记录 `status=2` 且 `examPaperId=3`（支撑试卷中心已做/未做筛选） |
| `judge_submit_no_sql_error_in_logs` | AC-03/D-01 | 批改提交后扫描包内 `xzs-local\logs` 全部 `xzs.*.log` 与 `web-*`，`SQLSyntaxErrorException`/`BadSqlGrammarException` 命中 0 |
| `student_answer_edit_tampered_item_forbidden` | B-03 | 再次提交产生待批改答卷，把其一条题目记录 id 替换为其他答卷的题目记录 id 提交批改：`code=403`，该答卷 `status` 仍为 1（拒绝越权修改其他答卷题目记录） |
| `repo_modified_ps1_bom_crlf_ps51_contract` 扩展 | AC-04 | 新增 `tools\build-xzs.ps1` 纳入 BOM/CRLF/PS5.1 解析契约校验 |

- 冒烟脚本加固：`-UseExpandArchive` 分支显式从 `$PSHOME\Modules\Microsoft.PowerShell.Archive` 导入当前 PowerShell 对应的 Archive 模块，避免在 PowerShell 7 父进程中启动 Windows PowerShell 5.1 时因继承的 `PSModulePath` 误加载 PS7 模块导致 `ExtractToDirectory` 重载不存在；`fatal_error` 详情补充行号与语句便于定位；日志扫描以 `FileShare.ReadWrite` 读取避免占用中的 `web-err.log` 抛异常；v1.0.3 构建脚本使用 `clean package` 避免旧版静态资源残留在 jar。

## 5. 验收边界与待人工项

- 自动化冒烟对真实防火墙/UAC 路径仍使用 `-SkipFirewall`，未修改宿主机真实防火墙；沿用 v1.0.2 的隔离桩测与假 `mysqld.exe` 假包验证。
- 前端触控热区、字号、搜索筛选、草稿刷新恢复、答题卡复位、离开提醒、断网提示与 Pad/AVD 真机体验项需由测试工程师按 SPEC §5/§6 黑盒验收；本机仅完成了 Vue 生产构建与静态检查（构建日志确认 `student`/`admin` 构建成功、无 `_hmt` 残留）。
- 后续产品经理提供新原型后，将基于本 Phase 1 基线（`chenwy2013/release-v1.0.3` + `xzs-mysql` `home-quiz/v1.0.3`）替换视图/样式层实施新 UI。
