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
