# AgentsKontakt 更新说明 · 2.5.0.0

> **基线**：GitHub `main` 最新提交 `47980c7`（2026-11-12，tag `v2.4.3.4`）。本文列出该提交之后**尚未提交**的全部改动，作为版本更新与上传的依据。
> **范围**：开发工作区（`E:\AgentsKontakt`）。正式安装版尚未部署本轮改动。
> **读法**：第 1–2 节看做了什么，第 3 节看动了哪些文件，第 5 节是验证结果，第 6 节是提交范围，第 8 节是安装包与升级注意，第 9 节是还没定的事。

## 1. 总览

本轮围绕五件事：

1. **发件后几秒内就能查到确定结果**——查状态有 3 秒定局窗口；整条敲门链路有 15 秒总预算；新增「接手期限」，发件人知道最迟多少秒后必有答案。
2. **投递方式可选、话题可归项目**——信封新增可选字段 `notify`、`project`。
3. **exec 叫醒由邮局盯着**——叫醒即认领、不重复叫醒、会话没回信会通知发件人。
4. **已装的 agent 不用手工重装 SKILL**——安装 / 升级时自动推送。
5. **安装器两处修正**——沙箱安装不再波及真实技能目录；升级时刷新文案表。

## 2. 更新内容

### 2.1 查状态：3 秒定局窗口 + 话题视图

- `mail-status.ps1 -Topic <话题>`：寄出后紧接着查即可。刚寄出的那一轮若不足 3 秒，命令自己等到第 3 秒再读，读到的就是定局。
- 话题视图：所属项目 / 当前轮 / 状态 / 投递方式与结果 / 接手期限 / 邮局拉起的会话（叫醒）与判读（判断）。
- 覆盖方式：`-SettleSeconds <秒>`，或环境变量 `AK_STATUS_SETTLE_SECONDS`（测试用 0）。

### 2.2 接手期限（认证最长时长）

- 配置键 `handover_deadline_seconds`，默认 300，`0` = 关闭。
- 有门铃的收件人：交寄时 `send.ps1` 打印「最迟 N 秒后必有结果」。
- 期限内被接手（门铃接通，或对方自取）→ 期限清除。到期由邮局判定：对方安静 → 退回 `[RETURNED]`；对方在忙 → `[QUEUED-BUSY]`。
- 纯 PULL 卡片、指定了 `notify` 的信：不设期限。
- `mail-status` 新增「期限」行：待判定 / 已超时（邮局未运行）/ 已超时。

### 2.3 敲门预算

- 配置键 `doorbell_budget_seconds`，默认 15，`0` = 不限。
- 一次投递里所有门铃共用这份预算：exec 启动宽限 ≤3 秒、webhook ≤6 秒、mailto ≤12 秒，且都不超过剩余预算。
- 预算用完的信道不再尝试，记为 budget exhausted。全部失败时副本留在对方信箱，`send.ps1` 照常返回。

### 2.4 已自取 `[PICKED-UP]`

- 门铃全部失败、对方在忙或纯 PULL 时，收件人自己取走副本 → 记 `picked-up` 与取件时间。
- 发件人查状态看到「已自取」，不再一直显示「待重试」。

### 2.5 信封可选字段 `notify` / `project`

- `notify`：`auto`（默认，按对方卡片）/ `pull` / `exec` / `webhook` / `mailto`。指定后只走这一种，不排队、不换信道；交不到对方手里（未登记 / 通道失败 / 对方正忙）立即退回，换新 id 重发。
- `project`：话题所属项目 id（小写字母 / 数字 / `-` / `_`，≤32 位），开话题时写一次即固定，不能换。
- 归档路径变为 `archive\<发起方>\<年>\<月>\<日>\<项目>\<话题>`，无项目在 `_none`。`archive-query.ps1 -Project <id>` 可筛，`_none` 筛无项目的话题。
- 归档索引补 `project` 列；`backfill-archive-index.ps1` 兼任修复工具（目录与索引不一致时重写该行）。

### 2.6 exec 叫醒由邮局盯着

- 每次叫醒写记录 `post\wakes\<agent>\<副本>.wake.json`：开始、每 10 秒心跳、退出码。
- 叫醒即认领。邮局拉起的会话还在跑时，不重复叫醒；PULL 兜底也不会对同一封信再开第二个会话。
- 会话结束却没回信：释放认领、话题回到待处理，发件人收到 `WAKE-NOREPLY`（正常退出）/ `WAKE-FAILED`（启动即失败）。
- 叫醒提示词（`templates\dispatch-prompt.txt`）改为「先留痕、再干活」：被叫醒的 agent 第一步就写心跳。

### 2.7 mailbox SKILL 自动推送

- 新脚本 `scripts\ops\sync-skills.ps1`：在用户目录下找出所有已部署的 `<X>\skills\mailbox`，把 `SKILL.md`、`skill-sync.ps1` 推成与数据根一致。
  - 只写这两个文件，外加给没有指针的副本补一个 `.mailbox-root`；不新建文件夹，属于别的数据根的副本不碰。
  - 不带参数只报告，加 `-Apply` 才推送。
- `install.ps1` 末尾自动执行。被占用的副本不强行覆盖，等该 agent 下次自检自愈。
- `SKILL.md` 文首新增版本行 `<!-- version: 2026.12.27 -->`；`skill-sync.ps1` 的 `FRESH` / `HEALED` 输出带版本号。
- 旧注册卡不需要加任何字段。

### 2.8 安装器修正（打包验收时发现）

- **沙箱安装不再波及真实技能目录**。数据目录在 `%TEMP%` 下的安装视为沙箱安装：不再改写 agent 技能目录里的 `.mailbox-root` 指针，也不执行 SKILL 推送。
  - 此前沙箱安装会把指针改写成沙箱路径，再由 2.7 的推送把沙箱里的 `SKILL.md` 覆盖进 agent 的真实副本。
  - 判断时短路径（8.3 短用户名）和长路径都认。原有的注册表沙箱守卫（`%TEMP%` 下安装不覆盖正式卸载项）只比较路径字面值，传长路径进去不生效，一并改用同一个判断。
- **升级时刷新文案表**。`config\i18n.*.psd1` 与 `*.example.json` 改为每次安装都刷新；`system.json` 与 `smtp.json` 仍然只在新装时落盘。
  - 此前整个 `config\` 都是「缺失才拷」，升级后文案表停在旧版，新增的提示全部回落成英文。本轮新增 57 条文案键，不修的话升级后这些提示都是英文。

## 3. 文件清单

### 新增（5）

| 文件 | 说明 |
|---|---|
| `UPDATE.md` | 本文 |
| `scripts\ops\sync-skills.ps1` | SKILL 推送（见 2.7） |
| `scripts\ops\migrate-archive-project.ps1` | 一次性迁移：旧归档挪到带项目层的目录（只移动、不改写；`-CheckOnly` 预览；幂等） |
| `scripts\tests\test-notify-project.ps1` | 沙箱验收：notify / project、话题视图、归档迁移、exec 叫醒可见性、接手期限、敲门预算（188 项） |
| `scripts\tests\test-sync-skills.ps1` | 沙箱验收：SKILL 推送（28 项） |

### 修改（30）

| 文件 | 改动 |
|---|---|
| `app\AssemblyInfo.cs` | 版本号 2.4.3.2 → **2.5.0.0**（AssemblyVersion 与 AssemblyFileVersion） |
| `scripts\core\common.ps1` | `Test-ProjectId` / `Get-ProjectDirName`；wake 记录读取（`Get-WakeRecord` / `Test-WakeRunning` / `Test-AgentWakeRunning`）；接手期限一组函数（`Get-HandoverLimitInfo` / `Test-HandoverDue` 等）；三个新配置键的默认值 |
| `scripts\core\route.ps1` | `Set-TurnDispatch`（本轮投递记录）、`Return-SpecifiedLetter`（指定信道退回）、`Invoke-WakeClaim`（叫醒即认领）；敲门预算 `Get-ChainSecondsLeft` / `Get-ExecGraceMs`；接手期限判定；链副本派发锁改按到达时间区分 |
| `scripts\core\exec-dispatch-watch.ps1` | 写 wake 记录；会话没回信时释放认领并通知发件人 |
| `scripts\core\watch.ps1` | 邮局拉起的会话在跑时不重复叫醒；接手期限到点立即扫；「收件方正忙则跳过」对到期的期限开例外 |
| `scripts\core\cleanup.ps1` | 清理 routed-flags / 派发锁 / wake 记录；在跑的邮局会话算活着；期限未到不发「仍待处理」通知 |
| `scripts\core\threads.ps1` | `project` 进链副本信头、归档目录与索引 |
| `scripts\send.ps1` | 校验 `notify`；指定信道的投递与回执；接手期限的设置与「最迟 N 秒」提示 |
| `scripts\claim.ps1` | 收件人自取时记 `picked-up` 并清除期限 |
| `scripts\mail-status.ps1` | 话题视图、定局窗口、期限行、叫醒 / 判断行 |
| `scripts\archive-query.ps1` | `-Project` 筛选；输出带 project |
| `scripts\poll.py` | `handled_by_post_office`：邮局已在处理的信不再开第二个会话 |
| `scripts\ops\install.ps1` | 末尾接入 SKILL 推送（2b-3）；沙箱守卫 `Test-UnderDir`（见 2.8）；文案表每次刷新（见 2.8）；注释里的本机用户名换成通用示例 |
| `scripts\ops\backfill-archive-index.ps1` | 补 `project` 列；兼任修复；递归读取各 agent 的 `_index.md` |
| `scripts\ops\build-package.ps1` | 打包排除 `UPDATE.md`（发布说明只进仓库，不进安装包） |
| `config\system.json` | 新增 `status_settle_seconds` / `handover_deadline_seconds` / `doorbell_budget_seconds` 及说明 |
| `config\i18n.zh-CN.psd1` | 新增 57 条文案键，删 1 条 |
| `templates\message-template.md` | `project` / `notify` 字段说明 |
| `templates\dispatch-prompt.txt` | 叫醒提示词：先留痕、再干活 |
| `skills\mailbox\SKILL.md` | 版本行；状态表（已自取 / 待重试 / 已退回 / 期限）；工作流 B 第 4–5 步；故障表；第 0、3 条 |
| `skills\mailbox\skill-sync.ps1` | 输出版本号 |
| `AGENTS.md` | 铁律 2、3（送达语义、寄出后立即查状态）；可选字段 `notify` / `project`；接入第 4 步 |
| `PROTOCOL.md` | 信道降级与敲门预算；接手期限；接入第 4 步；§2 第 5 步；§6 查状态；§7 报错表 |
| `docs\Agent操作指引.md` | §2.2、§2.4、故障表；§6 三副本链加推送与版本号规则 |
| `docs\安装指南.md` | 第 4 步：升级时自动推送 SKILL |
| `docs\调用流程.md` | 安装流程里 config 拷贝规则一行（文案表每次刷新） |
| `docs\打包指引.md` | S3a（安装器会找出已部署副本并推送）；S3b 例外（文案表刷新）；S7 沙箱副作用说明 |
| `scripts\README.md` | 目录树补 4 个新脚本 |
| `scripts\tests\run-tests.ps1` | 查状态用 `-SettleSeconds 0`；归档布局加 `_none` |
| `scripts\tests\test-deadletter.ps1` | case G 改用按到达时间区分的锁名，并补一项「新到达不被上一轮的锁挡住」 |

## 4. 配置键

三个都是新键，默认值写在 `Get-SystemConfig`（`scripts\core\common.ps1`）里：

| 键 | 默认 | 含义 | 0 的含义 |
|---|---|---|---|
| `status_settle_seconds` | 3 | 查状态时，太年轻的一轮最多压多久再读 | 不等 |
| `handover_deadline_seconds` | 300 | 接手期限：寄出后最迟多少秒必有确定结果 | 关闭 |
| `doorbell_budget_seconds` | 15 | 一次投递里所有门铃共用的时长预算 | 不限 |

既有安装升级时 `config\system.json` 不会被覆盖（仍然只在新装时落盘）：缺的键由默认值兜底，行为与新装一致。文案表 `config\i18n.*.psd1` 则每次安装都刷新（见 2.8）。

## 5. 验证

### 回归

全部在临时沙箱里跑，不碰任何真实信箱。8 套脚本回归在 12-27 与打包前的最终代码树上各跑一遍，结果相同：

| 套件 | 结果 |
|---|---|
| `test-wrapper-integrity.ps1`（静态源码体检） | 51 个文件，0 发现 |
| `run-tests.ps1` | 67 通过，0 失败 |
| `test-v3-selftest.ps1` | 64 通过，0 失败 |
| `test-v3-orphan.ps1` | 24 通过，0 失败 |
| `test-route-exec.ps1` | 27 通过，0 失败 |
| `test-deadletter.ps1` | 51 通过，0 失败 |
| `test-notify-project.ps1` | 188 通过，0 失败 |
| `test-sync-skills.ps1` | 28 通过，0 失败 |

`test-deadletter.ps1` 在 12-27 的回归里先出了 2 项失败：它的 case G 还按旧的锁名造锁，而 12-20 的改动已把锁改成按到达时间区分。功能本身正常，测试已同步修正（见第 3 节）。

### 安装包验收

用正式产物 `AgentsKontakt-x64-2.5.0.0-Setup.exe` 静默安装到 `%TEMP%` 下的沙箱，连装两遍，按打包指引 S7 的 12 条逐条核对，另加守卫与升级模拟，共 28 项全过：

- 版本号、数据根目录树、入口文档、两份 agent 指南、SKILL 自检 `FRESH`、文案表就位、只带 testbot 卡片、验收脚本就位、注册审计 `fail=0 warn=0`、卸载入口可用。
- 重装不覆盖调过参的 `system.json`，不删信件与归档。
- 升级模拟：先装上旧版文案表再重装，文案表被刷新为本版，中文输出正常。
- 沙箱守卫：安装日志里两处跳过都有记录；安装前后注册表卸载项、开机启动项、三个 agent 技能目录的指针与文件、计划任务完全一致。

沙箱与解压残留已清理，本机没有留下任何安装痕迹。验收脚本在 `scratch\s7_accept.ps1`（不入库）。Setup.exe 双击安装的向导流程没有自动化覆盖，需要人工点一次。

## 6. 提交范围

**入库**：第 3 节的 30 个修改文件 + 5 个新增文件。5 个新增文件已加入 git 暂存区，尚未提交。

**暂不入库**（留在本地，等定夺，见第 9 节）：

- `docs\delivery-flow.png`（约 7.7 MB）
- `docs\delivery-flow.pdf`（约 7.2 MB）
- `docs\待处理需求.md`

`build-package.ps1` 按 `git ls-files` 取文件，所以新文件必须先进暂存区才会进安装包；这次的包已按此打出。

## 7. 本次清理

- 脱敏：`scripts\ops\install.ps1` 注释里的本机用户名（含 8.3 短名）换成通用示例。这是已公开文件里唯一的个人账号信息。旧用户名仍留在此前两个已公开提交的历史里，去掉需要改写历史，未做。
- 删除（都在 `.gitignore` 范围内，本来就不会上传）：`scripts\tests\__pycache__\`、`scratch\` 里的旧测试运行日志。
- 已跟踪文件一个没删：沿用之前上传计划的保留清单（含 `assets\ui\bootstrap*` 与顶层入口壳）。
- 检查过、未改：代码注释里提到本机几个 agent 的名字。它们不是凭据也不是个人信息，逐个改写注释的收益低于风险（含中文注释的脚本必须保持 UTF-8 BOM）。

## 8. 安装包与升级注意

1. **版本号 2.5.0.0**：`app\AssemblyInfo.cs`、zip 文件名、Setup.exe 内嵌版本、交付报告四处一致。此前代码文件停在 2.4.3.2，落后于已发布的 v2.4.3.4（2.4.3.3 / 2.4.3.4 两个包发行时改了版本号但没提交）。
2. **安装包**在本地 `dist\`（不入库）：`AgentsKontakt-x64-2.5.0.0.zip`、`AgentsKontakt-x64-2.5.0.0-Setup.exe`；交付报告 `dist\2.5.0.0-release-report.md`。上传 Release 时用这两个文件。
3. **只推 `main` 和 tag**：本地留有改写作者信息之前的备份 ref，不要用 `--all` / `--mirror`。
4. **升级已有安装**：文案表自动刷新到本版；`system.json` 里缺的三个新键走默认值；旧归档迁移是可选的（不迁移也能查，`archive-query -Project` 会读旧目录的 `status.json`）。要迁移先停 `watch.ps1` 与托盘，再跑 `migrate-archive-project.ps1 -CheckOnly` 看预览。
5. **正式安装版未部署**：本轮只到开发工作区和安装包。

## 9. 待定

1. 第 6 节三个暂不入库的文件怎么处理：
   - 两份流程图内容相同，没有被任何文档引用，合计约 15 MB。入库会让仓库和每次克隆都背上这个体积。
   - `待处理需求.md` 是内部需求记录。其中 R-001（发件方自主选择投递方式）已由本轮的 `notify` 字段实现，R-002 仍未定。
2. 接手期限默认 300 秒是否合适。
3. 是否用这个安装包升级正式安装版。
4. Setup.exe 双击安装的向导流程需要人工验证一次。
