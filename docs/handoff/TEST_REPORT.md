# 青卷 v1.0.3 回归复验报告（D-01 ~ D-04 修复闭环）

- **测试日期**：2026-12-31
- **被测项目**：`D:\05 Project\qingjuan`
- **被测分支 / 提交**：`chenwy2013/release-v1.0.3` @ `79051f08b9ec4ebb8f4bf278513b2933f1eb3f61`（已跟踪文件工作区干净；未合入 `main`，无 upstream）；上游二开 `xzs-mysql` `home-quiz/v1.0.3` @ `30411f5b60c97e61de76b5af555650ce670fbe40`
- **被测发布包**：`D:\05 Project\qingjuan\release\qingjuan-1.0.3-win-x64.zip`（258,732,510 字节，639 文件，SHA256 `839fedafd6ebf009718207edc84c152e9fd46b65a43e5b1d5ed493353e179d06`）；内置 `xzs-3.9.0.jar` 40,039,639 字节，SHA256 `7c8cccaf76e7026bb88a1b904042e7a5bb1597366c4e546c520714e0a66419a7`
- **验收依据**：仅依据 `docs\handoff\SPEC.md` 与 `docs\handoff\PRD.md`（v2.1 `LOCKED`）执行黑盒验证；未阅读业务源码、未查看业务 `git diff`、未修改任何业务源码
- **测试方式**：发布包隔离解压至 `retest\app\qingjuan-1.0.3`（经 `subst Q:` 启动，127.0.0.1:19300 / 19380 仅回环），Windows PowerShell 5.1 运行冒烟；桌面/平板双视口用 Chrome headless；AVD `MiPad8_API35` 以 `-no-window` 无头冷启动，通过模拟器内 Chrome 124 + CDP 实测
- **证据根目录**：`D:\05 Project\90 临时文件\qingjuan-v1.0.3-retest\`
- **上一轮基线**：`1536d55` 轮次 282/291（9 失败归并为 D-01 ~ D-04，见本报告末节），本轮针对 `79051f0` 修复包全量回归。

## 1. 总体结论

**验收结论：通过**。本轮主复验套件共 **323 项检查：323 通过 / 0 失败**；另连续两次 Windows PowerShell 5.1 冒烟均 **126/126 PASS、0 失败**（独立于主检查计数）。上一轮 4 个阻断缺陷 **D-01 ~ D-04 全部关闭**；`P-AC-01 ~ P-AC-12`、`T-AC-01 ~ T-AC-03` 所测项目全部通过（`T-AC-02` 仍未重跑构建脚本，仅核验发布包/补丁/许可文件身份与两次冒烟，见未覆盖项）。

| 验收项 | 结果 | 说明 |
|---|---|---|
| P-AC-01 视觉与品牌 | **通过** | 品牌/暖纸/无轮播/无同图占位通过；学生端全流程 132 请求、管理端 134 请求仅访问 `127.0.0.1:19300`，`mindskip.net`=0、`hm.baidu.com`=0、外站=0（D-03 关闭） |
| P-AC-02 触控热区 | **通过** | 双视口 + AVD：选项≥48px、题号≥44×44、登录/答题/管理端操作/分页按钮≥44px |
| P-AC-03 字号与读图 | **通过** | 题干 17/≥16px、选项 16px；含图题不裁切；灯箱 1.0×/1.5×/2.0× 及关闭均 44px 可用 |
| P-AC-04 响应式与 Sticky | **通过** | 双视口遍历学生 7 页 + 管理 4 页 `scrollWidth<=clientWidth`；顶栏/答题卡侧栏/竖屏底栏/管理侧栏 sticky 实测通过 |
| P-AC-05 首页家庭化 | **通过** | 无轮播与同图占位、空任务/时段节隐藏；有草稿时显示继续练习入口并可恢复；双学科卡/推荐卷直达 |
| P-AC-06 试卷中心搜索筛选 | **通过** | 学科切换、实时搜索不失焦、清空按钮≥44、全部/未做/已做、无匹配中文空态与重置、20 条客户端分页 |
| P-AC-07 登录安全与死链 | **通过** | 隐藏注册、忘记密码指引、密码显隐、登录失败 `role=alert`、应用内离开确认通过；新标签页直开 `#/do`、`#/edit`、`#/read` 返回落回 `/paper/index`、`/record/index`，不再 `about:blank`（D-04 关闭） |
| P-AC-08 复位与草稿恢复 | **通过** | 多选全取消/简答清空答题卡绿标即时回退；刷新恢复作答与剩余计时并显示恢复条；交卷后草稿清除；清空重做可用 |
| P-AC-09 交卷与离开确认 | **通过** | 顶/底交卷均弹含已答/未答数与未答题号的确认；确认后仅 1 次 `answerSubmit`，成功弹窗可返回考试记录，交卷后不再拦截离开 |
| P-AC-10 综合简答批改闭环 | **通过** | 客观题只读禁用且红/绿高亮；主观题 0~10 分档给分（44px），提交后总分 10→29、状态待批改→已完成；服务端日志无 SQL 异常；解析页仍只读 |
| P-AC-11 断网与无效参数 | **通过** | 断网面板含「重新加载」96×44 与「返回首页」98×44 且可点击跳 `#/index`（D-01 关闭）；文案为「启动青卷」、零「家庭刷题」（D-02 关闭）；无英文 `Network Error`；无效 `#/do` 中文兜底 |
| P-AC-12 管理端与红线 | **通过** | 管理端 4 页暖纸+深石板青、安全提示、搜索不失焦、中文空态与重置、表格内横向滚动；`Start-Tunnel.cmd` 哈希一致；种子口令未改 |
| T-AC-01 后端安全不回归 | **通过** | 拿卷 121 套 / 2,396 题全部无答案与解析；不存在试卷 `code=2`；本人 `read`/`edit` 正常；不存在与跨学生 `read`/`edit` 全返 `code=403` 非 500，越权后数据未变 |
| T-AC-02 构建冒烟与合规 | **通过（构建未重跑）** | 发布包 zip 639 文件/大小/SHA256、内置 jar 大小/SHA256、分支/SHA/未合入 main、`licenses` 内 `xzs-SOURCE-OFFER.txt` 与 v1.0.3 补丁存在且与仓库一致、两次冒烟 126/126 均通过；未独立重跑 `build-xzs.ps1`/`build-release.ps1` |
| T-AC-03 改名与冒烟防弹窗 | **通过** | 根目录 `qingjuan`、分支/SHA、两次冒烟 126/126 且 `java.exe` 路径完全一致、仅监听 `127.0.0.1`、界面与静态产物零「家庭刷题」残留通过 |

## 2. 缺陷关闭验证（D-01 ~ D-04）

| 缺陷 | 上一轮现象 | 本轮复验结果 | 关键证据 |
|---|---|---|---|
| D-01 | 断网错误面板缺「返回首页」按钮 | **关闭**：考试记录/试卷中心/错题本 × 双视口断网面板均同时存在「重新加载」96×44 与「返回首页」98×44（`disabled=false`）；「返回首页」点击跳 `#/index` 且首页可加载；「重新加载」恢复后试卷列表 `rows=20` | `06-defects-results.json`（D-01 12 项全 PASS）、`retest-offline-*.png`、`06-defects.log` |
| D-02 | 断网提示残留旧品牌「启动家庭刷题」 | **关闭**：断网面板与 toast 文案均为「网络连接失败，请确认电脑端「启动青卷」服务已运行且在同一 Wi-Fi 下」，零「家庭刷题」、零 `Network Error`；双视口已加载静态资源扫描 79/79 文件零命中「家庭刷题」与 `hm.baidu.com`；冒烟包内静态产物扫描 student 17 / admin 95 文件零命中 | `06-defects-results.json`（D-02 11 项全 PASS）、`smoke-run1.md` / `smoke-run2.md` 第 31~32 项 |
| D-03 | 学生端请求 `mindskip.net` 外链头像 | **关闭**：学生端全流程 132 请求、管理端 134 请求（双视口各一轮）`mindskip=0`、`hm=0`、`external=0`，Host 仅 `127.0.0.1:19300`；AVD 全流程 Host 仅 `10.0.2.2:19300`，`hm=0`、`mindskip=0`、`external=0` | `06-defects-results.json`（D-03 4 项全 PASS）、`01-student-core-results.json`、`04-avd-results.json` |
| D-04 | 新标签页直开答题/批改/解析页，顶栏「返回」落到 `about:blank` | **关闭**：新标签页直开 `#/do?id=118` 点返回落 `#/paper/index`；直开 `#/edit?id=1`、`#/read?id=1` 点返回均落 `#/record/index`；站内从试卷中心进答题页 / 从考试记录进解析页点返回仍回原入口（无回归破坏） | `06-defects-results.json`（D-04 5 项全 PASS）、`06-defects.log` |

## 3. 自动化结果汇总

| 套件 | 结果 | 说明 |
|---|---:|---|
| `01-student-core` | 142 / 142 | 学生端双视口 1280×800 / 800×1280：品牌视觉、登录、首页、试卷中心、记录/错题空态、断网（含回首页/重试）、无效参数、答题交互、草稿恢复、提交成功弹窗、外站请求检查 |
| `02-postsubmit` | 100 / 100 | 交卷后待批改页、批改提交闭环、解析页双视口、错题本双视口、管理端双视口 4 页、搜索/筛选/空态、创建第二学生账号并登录 |
| `06-defects` | 32 / 32 | D-01（12）、D-02（11）、D-03（4）、D-04（5）专项复验全通过 |
| `03-security` | 19 / 19 | T-AC-01 拿卷去答案 121 套 / 2,396 题、不存在/越权 `read`/`edit` 403；分支/SHA、`Start-Tunnel.cmd`、发布包/内置 jar 哈希、`licenses` 文件一致性、种子口令、两次冒烟、127.0.0.1 监听 |
| `04-avd` | 30 / 30 | AVD `MiPad8_API35` 无头冷启动：横竖屏学生 7 页 + 管理端 4 页主流程、触控/字号/吸顶吸底/弹窗答题卡/灯箱/搜索/无溢出；零 `hm.baidu.com`、零 `mindskip.net`、零外站请求 |
| **合计** | **323 / 323（0 FAIL）** | 两次独立冒烟共 252/252 PASS 未计入本表 |

### 3.1 关键实测证据

- **发布包与身份**：zip SHA256 `839fedaf…79d06`、258,732,510 字节、639 文件；内置 jar SHA256 `7c8cccaf…419a7`、40,039,639 字节；主仓 `chenwy2013/release-v1.0.3` @ `79051f0…`（`inMain=false`、`upstream=none`、已跟踪文件干净），`xzs-mysql` `home-quiz/v1.0.3` @ `30411f5…`。
- **T-AC-01**：`POST /api/student/exam/paper/select/{id}` 遍历 1~121 全部 `code=1`，共 2,396 题，`correct`/`correctArray`/`analyze` 无泄露（`correct=null`、`correctArray` 空、`analyze=null`）；不存在试卷 `999999` → `code=2`「试卷不存在」；本人 `answer/read/1` → `code=1`、`score=29`、`status=2`；`read/edit` 不存在答卷 → `code=403`；第二学生 `student2` 越权 `read/edit` 答卷 1 → `code=403`「无权访问/操作该答卷」且无 SQL 错误；越权后答卷仍 `score=29, status=2`。
- **综合简答批改闭环（P-AC-10）**：卷 118 交卷后记录 `id=1`、`10/76`、待批改；批改页 18 道客观题 `.is-readonly` 且 72 个选项 `disabled=true`，正确 20 / 误选 15 高亮，点击误选类名不变；两题分别给 10 分、9 分，`POST /api/student/exampaper/answer/edit` 1 次、`code=1`、`response="29"`，页面总分 `10→29` 且状态「已完成」；`read` 返回 `score=29`、`pageList` `status=2,userScore=29`；日志扫描无 `SQLSyntaxErrorException`/`BadSqlGrammarException`，`web-err.log` 0 字节。
- **合规与红线**：
  - `Start-Tunnel.cmd`：工作区 / `HEAD` / `HEAD^` / `main` / `v1.0.2` 的 git blob 均为 `692d9eecbf8a3a5891e4b1b14831f94f9ebd2133`（`git diff main` 长度 0）。
  - 发布包 `licenses\xzs-SOURCE-OFFER.txt`（5,616 字节，SHA256 `6015d512…4be4`）与 `licenses\xzs-3.9.0-qingjuan-v1.0.3.patch`（346,406 字节，SHA256 `18edefce…da0f`）在 zip 清单与解压产物中均存在，且与仓库 `docs\release\` 同名文件 SHA256 完全一致；`PRD.md` 为 v2.1 `LOCKED`。
  - 种子 SQL：仓库 `build-artifacts\seed\xzs-seed.sql`、发布包 `seed\xzs-seed.sql` 与原始哈希一致（`0c1d0fd81626ac39fd0149cfe7bd20fb5f733d5394aa0d6b5d3d5bac70701492`）；发布包 `初始账号密码.txt` 与 `seed-credentials.json` 一致；种子学生/管理员凭据未变并登录成功；`student2` 为本轮新增测试账号，未改动既有账号。
  - 只监听回环：测试实例启动后 `netstat` 仅 `TCP 127.0.0.1:19300 LISTENING`（PID 35892）与 `127.0.0.1:19380 LISTENING`（PID 40656）。
- **连续两次 PS5.1 冒烟**（`powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File tools\smoke-test.ps1 -ZipPath ...\release\qingjuan-1.0.3-win-x64.zip -CredentialsPath ...\build-artifacts\seed\seed-credentials.json -UseExpandArchive -ReportPath ...`）：
  - 第 1 次（`smoke-run1.md`）：`passed=126 failed=0 total=126`，`exit=0`；第 2 次（`smoke-run2.md`）：`passed=126 failed=0 total=126`，`exit=0`；shell 均为 Windows PowerShell 5.1.26100.10248。
  - 两次 `web_process_is_packaged_jre` 均为 `C:\Users\Public\qingjuan-smoke\unzipped\qingjuan-1.0.3\xzs-local\jre\bin\java.exe`（与 expected 完全一致，两次路径相同）；两次 `web_listener_loopback_only` 均仅 `127.0.0.1:19000`。
  - 新增静态断言 `package_static_student_admin_no_legacy_family_text` 与 `package_static_student_admin_no_baidu` 均 PASS（studentFiles=17、adminFiles=95，legacy/baidu 命中均为 0）。
- **AVD `MiPad8_API35` 无头实测**（Android 15，`google_apis_tablet` x86_64；`emulator -avd MiPad8_API35 -no-window -no-audio -no-boot-anim -no-snapshot -gpu swiftshader_indirect`，冷启动 boot 完成；模拟器内 Chrome 124 经 CDP `127.0.0.1:9222`）：
  - 视口：横屏 `1280×636`、竖屏 `800×1116`，`dpr=2`，布局宽度 1280/800 均零横向溢出。
  - 学生端横屏：登录（标题「青卷」、输入 48/按钮 44）→ 首页（推荐卷 6、无空节）→ 试卷中心（搜索 47 命中 1 条且不失焦）→ 答题页（顶栏 64 吸顶、侧栏 296、题号≥44、选项高≥52 字号≥16、灯箱放大到 2.0×/1752px）→ 批改页（20 题只读、已完成）→ 解析页（29 分、只读）→ 考试记录（已完成、查看解析 44px）→ 错题本（16 项、筛选 44px）。
  - 学生端竖屏：登录/首页/试卷中心无溢出；答题页底栏吸底（y=1051,h=65）、侧栏隐藏、答题卡弹窗 20 题号最小 44px；批改/解析/记录/错题本无溢出，点击错题自动滚动到详情（`scrollY=1807`）。
  - 管理端：横屏登录（标题「青卷 · 管理端」、同密风险提示）、概览 4 KPI + 深石板青侧栏 236px、学生账号搜索（2 行且不失焦）、试卷列表搜索（2 行）；竖屏 4 页均无溢出、顶部导航 61px。
  - 外联：全过程 `hm=0`、`mindskip=0`、`external=0`，Host 仅 `10.0.2.2:19300`。

## 4. 未覆盖与限制

1. **T-AC-02 构建脚本未重跑**：本轮未重新执行 `tools\build-xzs.ps1`、`tools\build-release.ps1`（避免重打包覆盖已冻结发布产物），仅核验发布包/内置 jar 哈希与大小、639 文件数、`licenses` 内 `xzs-SOURCE-OFFER.txt` 与 v1.0.3 补丁存在并与仓库一致、`Start-Tunnel.cmd` 未改、两次冒烟 126/126；构建流程本身沿用开发侧执行记录，未由测试独立复跑。
2. **“口令未改”证据范围**：已核验仓库与发布包种子 SQL 哈希与原始值一致、发布包初始账号密码文件与种子凭据一致、种子学生/管理员凭据登录成功、既有账号未被修改；未对主仓库未纳入 Git 的运行库 `xzs-local\mysql-data` 做口令哈希比对（测试全程使用隔离 `retest\app` 数据目录，未触碰主运行库）。
3. **AVD 冷启动网络前置条件**：本轮模拟器冷启动后初始无默认网络（Wi-Fi 未自动连接），首次 AVD 脚本因 `net::ERR_INTERNET_DISCONNECTED` 中断；执行 `cmd wifi connect-network AndroidWifi open` 连接后完整重跑通过 30/30。自动化复现时需先确保模拟器 Wi-Fi 已连接。
4. **真机与主观视觉**：AVD 为无头模拟器 + 模拟器内 Chrome 124，非真实小米 Pad 8 / 澎湃 OS；视觉项以计算样式、几何测量与截图留证，本轮仅按需查看极少数关键截图，未逐张审阅全部截图，未做设计师主观评分签收。
5. **并发/弱网与接口穷举**：仅验证正常提交只产生 1 次 `answerSubmit`，未做双击/并发压力或弱网超时重试递进测试；T-AC-01 覆盖 SPEC 指定 `select/read/edit` 与越权/不存在场景，不等同于全接口安全渗透。

## 5. 测试后环境清理

- 隔离测试服务经 `Q:\qingjuan-1.0.3\xzs-local\Stop-Xzs.ps1 -NoPause` 优雅停止：`STOP_EXIT=0`，Web（PID 35892）与 MySQL（19380）已停止并释放监听；`java.exe`/`mysqld.exe` 残留 0（`netstat` 仅剩 `TIME_WAIT`，无 LISTENING）。
- AVD 经 `adb -s emulator-5554 emu kill` 关闭，`adb kill-server` 后 `emulator.exe`/`qemu-system*`/`adb.exe` 残留 0；临时 `subst Q:` 映射已删除。
- 最终检查：`java/mysqld/emulator/qemu/adb` 进程 0；19300/19380/19000/19080/9222/5037 无 LISTENING；`C:\Users\Public\qingjuan-smoke` 已由冒烟脚本清理（`cleaned after run=True`）。
- 未修改任何业务源码，未改动 `Start-Tunnel.cmd`、种子库、主运行库；测试产物、日志与截图保留在 `D:\05 Project\90 临时文件\qingjuan-v1.0.3-retest\`。

## 6. 证据文件索引

根目录：`D:\05 Project\90 临时文件\qingjuan-v1.0.3-retest\`

- **结构化结果**：`01-student-core-results.json`、`02-postsubmit-results.json`、`03-security-results.json`、`04-avd-results.json`、`06-defects-results.json`
- **执行日志**：`01-student-core.log`、`02-postsubmit.log`、`03-security.log`、`04-avd.log`、`06-defects.log`、`06-defects-run2.log`、`06-defects-run3.log`
- **冒烟证据**：`smoke-run1.md` / `smoke-run1.log`、`smoke-run2.md` / `smoke-run2.log`
- **启停与模拟器日志**：`app-start.log`、`app-stop-final.log`、`avd.log`、`avd.err.log`、`state.json`
- **关键截图**：`retest-offline-record-1280x800.png`、`retest-offline-record-800x1280.png`、`retest-offline-paper-1280x800.png`、`retest-offline-paper-800x1280.png`、`retest-offline-question-1280x800.png`、`retest-d04-do-after-back.png`、`retest-d04-do-dialog.png`、`login-1280x800.png`、`dashboard-1280x800.png`、`do-sheet-dialog-800x1280.png`、`lightbox-1280x800.png`、`submit-success-1280x800.png`、`edit-graded-1280x800.png`、`question-book-800x1280.png`、`admin-login-1280x800.png`、`admin-dashboard-1280x800.png`、`admin-dashboard-800x1280.png`、`admin-students-empty-800x1280.png`、`admin-papers-800x1280.png`、`avd-login-land.png`、`avd-index-land.png`、`avd-paper-land.png`、`avd-do-land.png`、`avd-sheet-port.png`、`avd-do-port.png`、`avd-question-port.png`、`avd-admin-dashboard-land.png`、`avd-admin-dashboard-port.png`

---

### 附：上一轮基线（`1536d55` 轮次，已由本轮复验关闭）

上一轮（`D:\05 Project\90 临时文件\qingjuan-v1.0.3-test\`）共 291 项：282 通过 / 9 失败，归并为 4 个阻断缺陷：D-01 断网面板缺「返回首页」；D-02 断网文案残留「家庭刷题」；D-03 学生端 `mindskip.net` 外链头像；D-04 新标签页直开答题/批改/解析页返回 `about:blank`。本轮针对 `79051f0` 修复包复验，4 项缺陷均关闭（见第 2 节）。
