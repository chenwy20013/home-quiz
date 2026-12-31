# 青卷（home-quiz v1.0.3）重设计落地技术方案与验收契约（SPEC）

> **历史过程快照说明（2026-12-31 归档加注）**：本文档头部所列旧提交 `1536d55`、`9ceaae3` 为 Phase 3 阶段历史过程快照，原文过程记录予以保留；现项目根目录为 `D:\05 Project\qingjuan`，最终交付提交见 `git log`（业务代码终版 `79051f0` / 上游二开 `xzs-mysql` `home-quiz/v1.0.3` @ `30411f5`）。文首「不合入 `main`、不推送远端」为当时开发阶段约束，主人已于 2026-12-31 拍板合并 `main` 并推送。

- **目标项目**：`D:\05 Project\qingjuan`（已从 `D:\05 Project\home-quiz` 重命名）
- **需求依据**：已锁定 `docs/handoff/PRD.md`（v2.1 `LOCKED`）与高保真原型 `docs/handoff/prototype.html`
- **应用正式名称**：**青卷**（无副标，严禁使用“青卷答题系统”或“家庭刷题系统”作为应用品牌名；管理端使用 **青卷 · 管理端**；仓库/目录名 `qingjuan`）
- **版本与分支（基于 Phase 1~3）**：
  - 主仓库分支：`chenwy2013/release-v1.0.3`（当前 `1536d55`，不合入 `main`、不推送远端）
  - 上游二开分支：`xzs-mysql` 的 `home-quiz/v1.0.3`（当前 `9ceaae3`）
- **目标产物**：
  - 二开 `xzs-mysql\docker\release\xzs-3.9.0.jar`（含 Phase 1 后端安全修复 + Phase 2 青卷学生端 7 页与管理端 4 页重设计静态资源）
  - 可复现构建脚本 `tools/build-xzs.ps1`、更新后的补丁 `docs/release/xzs-3.9.0-qingjuan-v1.0.3.patch`
  - 离线发布包 `release\qingjuan-1.0.3-win-x64.zip`（不覆盖历史 `home-quiz-1.0.0/1.0.1/1.0.2`）

---

## 1. 范围边界与工程红线

### 1.1 保留与继承（Phase 1 已验证，严禁回滚）
- **后端三项最小二开（零新增后端接口、不改数据库表结构）**：
  - **B-01**：`/api/student/exam/paper/select/{id}` 不返回 `correct`、`correctArray`、`analyze`；试卷不存在返回友好错误；交卷后 `/read/{id}` 正常返回答案与解析。
  - **B-02**：`/api/student/exampaper/answer/read/{id}` 与 `/edit` 校验 `createUser == currentUser.getId()`，越权或不存在统一返回 `code=403`（非 1、非 500）。
  - **B-03**：`ExamPaperQuestionCustomerAnswerMapper` 单条循环更新，彻底修复综合简答题批改提交 SQL 语法错误（D-01）。
- **前端纯行为修复**：`sessionStorage` 答题草稿与计时恢复、答题卡取消勾选/清空复位、死链与中文网络异常提示、客户端搜索/已做未做筛选逻辑、移除 `hm.baidu.com` 百度统计外链。
- **运维与安全红线**：
  - 严禁修改 `Start-Tunnel.cmd`；
  - 严禁修改运行库（`xzs-local/mysql-data`）与种子库（`build-artifacts/seed/*`）任何账号口令；
  - 保留 README/使用说明/RELEASE 中的弱口令、同密码与公网隧道风险说明；
  - 临时产物一律放 `D:\05 Project\90 临时文件\`，严禁污染 `D:\` 根目录或仓库。

### 1.2 Phase 2 实施原则（`ponytail` full）
- 保持 Vue 2 + ElementUI 现有技术栈，**不引入新前端框架或重型依赖**。
- 严格对照 `docs/handoff/PRD.md` v2.1 与 `docs/handoff/prototype.html` 落地，集中通过 `tokens.scss` + `element-override.scss` 实现视觉体系，避免重复样板代码。
- **Sticky / Overflow 硬约束**：所有 `position: sticky` 元素（学生顶栏、答题顶栏、横屏答题卡侧栏、竖屏底部操作条、管理端侧栏）与滚动根之间，**禁止**出现 `overflow: hidden / auto / scroll` 祖先容器（包括 `#app`、`el-container`、`el-main`）；横向防溢出统一用 `overflow-x: clip`。
- **禁用 Emoji 图标**：UI 图标统一使用简洁线性 SVG 或 ElementUI 既有图标；纯图标按钮必须带 `aria-label`。
- **离线零外联**：禁止加载外部字体（Google Fonts）、百度统计或 `mindskip.net` 外链头像。

---

## 2. 设计系统与公共基础设施

### 2.1 Token 与样式层
- `xzs-student/src/styles/tokens.scss` & `xzs-student/src/styles/element-override.scss`
- `xzs-admin/src/styles/tokens.scss` & `xzs-admin/src/styles/element-override.scss`
- 完整落地 PRD §3 CSS 变量：
  - 暖纸白 `--bg-canvas: #F7F5F0`、卡片白 `--bg-surface: #FFFFFF`、次级底 `--bg-subtle: #EFECE5`、细边框 `--border-default: #E4DFD5`；
  - 墨色文字 `--ink-primary: #1C242B`、`--ink-secondary: #52606D`、`--ink-muted: #7B8794`；
  - 主色静谧墨青 `--brand-primary: #1E5F5C`、`--brand-hover: #164947`、`--brand-soft: #E8F3F2`；
  - 学科双色：生物 `--bio-fg: #1F7A5A / --bio-bg: #E7F6EF`，化学 `--chem-fg: #2B5B9E / --chem-bg: #EBF2FC`；
  - 语义色：正确/已答 `#1F7A5A`、错误 `#C23B2B`、待批改/预警 `#B86B11`；
  - 管理端深石板青侧栏 `--admin-shell: #1E2A32`；
  - 本地离线高可读字体栈（`PingFang SC / MiSans / HarmonyOS Sans SC / Microsoft YaHei`），数字区（倒计时、分数、题号、KPI）启用 `font-variant-numeric: tabular-nums`；
  - 全局触控最小高度 `--touch-min: 44px`、选项最小高度 `--touch-opt: 52px`；正文题干 `17px`（竖屏 ≥16px）、选项 `16px`、按钮/题号/列表 `>=14px`。
- 轻量护眼与字号切换（纯 CSS 属性 + `localStorage`，零后端改动）：支持暖纸白（默认）/ 柔绿纸（`[data-theme="sage"]`）与标准 17px / 大字 19px 切换。

### 2.2 公共组件（最小复用，不过度抽象）
- **读图放大灯箱**：封装轻量 `ImageLightbox.vue`（或基于 `el-dialog`），点击含图题“放大读图”或图片本身弹出，支持 `1.0× / 1.5× / 2.0×` 缩放与滚动/拖动查看，关闭按钮 ≥44×44px，供答题页、批改/解析页、错题本复用。
- **统一异常/空态块**：复用轻量中文错误面板（提示文案 +「重新加载」+「返回首页」按钮，均 ≥44px）与空态提示（文案 + 引导按钮）。

---

## 3. 学生端 7 页技术规格（`xzs-mysql\source\vue\xzs-student`）

1. **全局壳体与导航（`public/index.html`、`src/layout/index.vue`）**：
   - `<title>` 改为 `青卷`，无 `hm.baidu.com`。
   - 顶栏固定 64px（`position: sticky; top: 0`）：左侧 **「青卷」** 品牌标识（无副标）+ 4 主入口（首页 / 试卷中心 / 考试记录 / 错题本，每项高 ≥44px）+ 护眼/字号轻量切换 + 本地头像（外链头像失败回退本地）与退出按钮。
   - 页脚精简为单行合规版权：`青卷 · 基于 xzs 开源考试系统本地定制 © 2019-2026`，移除思多多/维多多/小程序码/外部推广链接。
2. **登录页（`views/login/index.vue`）**：
   - 暖纸居中卡片（宽 440px，小屏 100%），主标题 **「青卷」**（无副标），副说明“高三生物 · 化学真题练习（局域网离线版）”。
   - 账号/密码输入框高 48px、字号 16px；密码显隐切换按钮 ≥44×44px；登录按钮全宽 48px。
   - 隐藏注册入口；“忘记密码？”点击弹出中文提示找家长在电脑管理端重置；登录失败保留账号并展示 `role="alert"` 中文错误提示。
3. **首页（`views/dashboard/index.vue`）**：
   - 彻底移除 330px 轮播图；无数据时隐藏“任务中心”“时段试卷”，不渲染空标题。
   - 4 模块：顶部问候与快捷入口（「进入试卷中心」「复习错题本」，≥44px）→ 条件渲染“继续上次未交卷练习”条（扫描 `sessionStorage` 中 `hq_exam_draft_*`）→ 生物/化学双学科进度卡（复用现有 API 聚合已做卷数，零新增后端接口）→ 推荐试卷（响应式 3 列/2 列/1 列，学科徽标+状态+≥44px「开始做题」，无 `show1.png` 同图占位）+ 最近练习记录（直达去批改/看解析）。
4. **试卷中心（`views/paper/index.vue`）**：
   - 工具栏自动换行无溢出：生物/化学学科分段切换 + 做题状态筛选（全部 / 未做 / 已做）+ 卷名关键词搜索框（实时过滤不失焦 + ≥44px 一键清空）。
   - 卡片行列表：16px 卷名 + 学科徽标 + 题数/总分/建议时长 + 已做/未做/待批改标签 + ≥44px「开始答题 / 重新作答」按钮 + 客户端分页（20 条/页）。
   - 无匹配展示中文空态 +「重置筛选」按钮。
5. **答题页（`views/exam/paper/do.vue` + `QuestionEdit.vue`）**：
   - 顶栏 sticky 64px：左侧「返回」（触发未交卷离开确认，兼容 `history.length <= 1` 回退 `/paper/index`）+ 学科徽标 + 试卷标题；右侧等宽倒计时胶囊（≤5 分钟琥珀预警）+ 横屏进度胶囊（竖屏隐藏防拥挤）+ 醒目「交卷」按钮（≥44px）。
   - 草稿恢复提示条：恢复 `sessionStorage` 草稿时顶部柔和展示，提供「清空重做」「知道了」。
   - 主阅读区：题干 ≥17px（竖屏 ≥16px，行高 1.75）；单选/多选**固定单列竖排**，整行可点、高 ≥52px（至少 ≥48px）、带 A/B/C/D 徽标；多选全取消/简答清空时答题卡绿标立即回退。
   - 读图题：白色画框内 `max-width: 100%; height: auto` + 「放大读图」按钮拉起灯箱（1.0×/1.5×/2.0×）。
   - 综合简答题：护眼大文本区（min-height 120px，16px）。
   - 响应式答题卡：横屏（`>=1024px`）右侧 296px sticky 侧栏，题号格 ≥44×44px，支持锚点平滑跳转（扣减顶栏高度防遮挡）与「只看未答题」；竖屏（`<1024px`）底部 sticky 操作条（打开答题卡弹窗 + 交卷）。底部仍保留「取消返回」与「提交试卷」。
   - 交卷前弹中文二次确认（含已答/未答题数与未答题号），防重复提交，交卷成功清除草稿并解除离开拦截；缺 `id`/无效 `id`/断网均展示中文错误面板与返回/重试按钮。
6. **结果/批改/解析页（`views/exam/paper/edit.vue`、`read.vue`、`QuestionAnswerShow.vue`）**：
   - 顶部成绩概览卡（等宽得分/总分/正确率/耗时/状态）+ 筛选条（全部 / 只看错题 / 待批改主观题）。
   - 客观题强制只读禁用（绿/红高亮正确答案与误选，不可点击修改）。
   - 主观题批改闭环：≥44px 给分按钮组，点击「提交批改」调用后端 `/edit` 更新总分与“已完成”状态。
   - 每题附暖灰解析块（正确答案 + 解析）及配图灯箱。
7. **考试记录（`views/record/index.vue`）与错题本（`views/question-error/index.vue`）**：
   - 考试记录：清晰列表 + 学科徽标 + 状态标签（待批改/已完成）+ ≥44px「去批改 / 查看解析」按钮 + 中文空态/断网重试。
   - 错题本：学科筛选（全部/生物/化学）；横屏左 340px 列表右详情，竖屏上下流且点击错题后平滑滚至详情；详情含原图放大灯箱、误选、正确答案与解析。

---

## 4. 管理端 4 页轻量统一重设计（`xzs-mysql\source\vue\xzs-admin`）

- 样式基础：`public/index.html` `<title>` 改为 `青卷 · 管理端` 且无 `hm.baidu.com`；引入暖纸 `tokens.scss` + `element-override.scss`，侧边栏采用深石板青 `#1E2A32`，顶部/侧栏品牌显示 **「青卷 · 管理端」**；平板竖屏（800×1280）侧栏转为顶部横向导航或抽屉折叠，保证零横向溢出；所有表格操作与表单按钮高 ≥44px。
- **登录页（`views/login/index.vue`）**：暖纸风格居中卡片，主标题 **「青卷 · 管理端」**，保留密码显隐切换，增加醒目黄色安全提示条（提醒管理员密码切勿与学生账号相同、开启公网隧道前须改强密码）。
- **概览首页（`views/dashboard/index.vue`）**：4 张暖纸卡片 KPI（试卷总数、题目总数、答卷总数、答题总数，等宽数字）+ 既有趋势图表容器自适应宽度（零溢出）。
- **学生账号列表（`views/user/student/list.vue`）与试卷列表（`views/exam/paper/list.vue`）**：
  - 保留原有查询/分页功能，同时支持名称/用户名关键词过滤且输入不失焦；无匹配时展示中文空态与「重置搜索」按钮；操作按钮与分页控件高 ≥44px；平板竖屏表格可横向滚动容器或自适应列宽，保证整页 `scrollWidth <= clientWidth`。

---

## 5. 验收清单（合并 PRD `P-AC-01` ~ `P-AC-12` + 后端与运维门禁）

| 验收ID | 类别 | 客观验收标准 |
|---|---|---|
| P-AC-01 | 视觉与品牌 | 全站暖纸静学风格，无 330px 轮播/同图占位/三色杂乱条；名称严格为“青卷”（管理端“青卷 · 管理端”）；学生端与管理端零 `hm.baidu.com` 请求 |
| P-AC-02 | 触控热区 | 1280×800 与 800×1280 实测：选项单列且高 ≥48px（至少 ≥44px）；题号 ≥44×44px；登录/开始答题/交卷/取消/管理端操作按钮高 ≥44px |
| P-AC-03 | 字号与读图 | 题干与选项 ≥16px（横屏 17px/16px）；按钮/题号/列表 ≥14px；含图题无裁切变形且灯箱 1.0×/1.5×/2.0× 可放大查看 |
| P-AC-04 | 响应式与Sticky | 1280×800 与 800×1280 遍历学生 7 页 + 管理 4 页 `scrollWidth <= clientWidth`；滚动后顶栏/横屏答题卡/竖屏底栏保持吸顶/吸底 |
| P-AC-05 | 首页家庭化 | 无轮播；空任务/时段节隐藏；有草稿时显示“继续上次练习”；双学科卡与推荐卷可直接进入 |
| P-AC-06 | 试卷中心搜索筛选 | 生物/化学切换 + 名称搜索 + 全部/未做/已做精准过滤、输入不失焦、无匹配中文空态可重置 |
| P-AC-07 | 登录安全与死链 | 注册入口隐藏；忘记密码弹中文指引；密码显隐切换可用；取消/返回按钮（含新标签页打开）可正常返回 |
| P-AC-08 | 复位与草稿恢复 | 多选全取消/简答清空后答题卡绿标立即回退；刷新后恢复作答与剩余计时并显示恢复提示条；交卷后清草稿 |
| P-AC-09 | 交卷与离开确认 | 顶/底交卷前弹含未答题数的中文确认框且防重提交；未交卷离开有确认提醒 |
| P-AC-10 | 综合简答批改闭环 | 客观题批改/解析页只读禁用；主观题给分提交成功，总分更新、状态变“已完成”、服务端无 SQL 报错（B-03） |
| P-AC-11 | 断网与无效参数 | 断网无英文 `Network Error`/白屏，显示中文错误面板与重试/回首页；`#/do` 无 id 或无效 id 友好兜底 |
| P-AC-12 | 管理端与红线 | 管理端 4 页暖纸+深石板青统一、登录含同密风险提示、搜索不失焦且有中文空态；`Start-Tunnel.cmd` diff=0；运行库与种子口令未改；零新增后端接口 |
| T-AC-01 | 后端安全不回归 | 拿卷 `/select/{id}` 无 `correct/correctArray/analyze`（B-01）；越权与不存在答卷 `read/edit` 返 403 非 500（B-02） |
| T-AC-02 | 构建冒烟与合规 | `build-xzs.ps1`、`build-release.ps1`（v1.0.3 → `qingjuan-1.0.3-win-x64.zip`）、`smoke-test.ps1` 100% PASS；补丁 `xzs-3.9.0-qingjuan-v1.0.3.patch` 与 `xzs-SOURCE-OFFER.txt`、`PRD.md`(LOCKED) 一致且未合入 `main`/未 push |
| T-AC-03 | 改名与冒烟防弹窗 | 根目录为 `D:\05 Project\qingjuan`；现役受控文件无 `home-quiz`/`家庭刷题`/`hq-smoke`/`chenwy20013/home-quiz` 残留（`Start-Tunnel.cmd` 与历史 v1.0.0~1.0.2 归档除外）；连续两次运行 `tools/smoke-test.ps1` 均 100% PASS，两次解压后 `java.exe` 完整路径完全一致（`C:\Users\Public\qingjuan-smoke\unzipped\qingjuan-1.0.3\xzs-local\jre\bin\java.exe`）且 Web 仅监听 `127.0.0.1` |
