<p align="center">
  <img src="assets/brand/app-icon.png" width="128" height="128" alt="Tokenory 应用图标">
</p>

<h1 align="center">Tokenory</h1>

<p align="center"><strong>在 Mac 上，看清你的 AI 编程用量。</strong></p>

<p align="center">
  原生 macOS 菜单栏应用，汇总多个 AI 编程工具的 Token 用量、费用估算与历史趋势。<br>
  账本保存在本机，无需注册 Tokenory 账号或部署服务。
</p>

<p align="center">
  macOS 15+ · Apple Silicon · 简体中文 / English · MIT License
</p>

<p align="center">
  <a href="https://tokenory.ryek.ee">正式官网</a> ·
  <a href="https://github.com/ryekee/tokenory/releases/latest"><strong>下载最新版本</strong></a> ·
  <a href="#功能">功能介绍</a> ·
  <a href="#支持的客户端">支持的客户端</a> ·
  <a href="#使用指南">使用指南</a>
</p>

## 功能

### 今日用量，随手查看

点击菜单栏图标，即可查看今天的 Token 用量、费用估算和各工具用量。扫描或检查更新时，对应按钮变为蓝底，白色箭头顺时针旋转。部分采集时，悬停在刷新按钮上可查看详情。如果刷新失败，点感叹号在底部查看原因和解决办法，按 Esc 收起。底部的更新按钮会直接显示检查进度。绿色对勾表示已是最新版，发现新版后再点一次即可打开更新窗口。

当天各工具的图标和用量排在同一行。每项宽度按 Tokens 占比分配，并为数字留出最小宽度。悬停查看占比，点击原位展开工具名和完整用量，再点一次收起，也可以直接点另一项。开启系统「减少动态效果」后直接切换。工具较多时可横向滚动。

在「设置 → 在手机上查看」可直接下载移动端，并前往「数据与同步」设置 iCloud。即使隐藏了统计窗口的侧栏入口，这一页也会保留。

也可以在统计窗口侧栏底部点「在手机上查看」。点「隔空投送」后，在原弹窗上方选择附近的 iPhone 或 iPad，也可点二维码图标扫码下载 [Tokenory](https://apps.apple.com/app/id6838636706)，或点复制图标拷贝链接。复制成功后双页图标会变成对勾，两秒后恢复。扫码页点左上角箭头或按 Esc 返回。将指针移到入口上，点右侧出现的 × 可隐藏入口，直到桌面端版本号变化。

在「设置 → 通用 → 菜单栏图标风格」选择「色彩」「单色」或「不显示」。单色图标跟随系统菜单栏明暗。隐藏图标后，重新打开 Tokenory，点侧栏底部的齿轮即可恢复。

### 按对话查看用量、费用和速度

菜单栏和「对话」页顶部的「进行中」同步显示这台 Mac 上的主对话。支持 Codex、Claude Code、Antigravity、Antigravity CLI、Cline、Devin CLI、Gemini CLI、Kilo CLI、Kimi CLI、MiMo Code、OpenCode、OpenClaw、Pi 和 Qwen CLI。工具需要在本地日志中写入可识别的会话和回合状态。仅在结束时写入完整记录的对话会直接进入历史。

菜单栏顶部的「速度」按今天可测速回合的总生成量除以总耗时计算。「进行中」按对话显示总吞吐量。Codex、Claude Code、Antigravity App 和 CLI 会把主代理与能确认归属的并行子代理各自的速度相加。例如，主代理 50 tok/s，两个子代理分别为 80 和 100 tok/s，对话就显示 230 tok/s。Antigravity Swarm 成员由系统唤醒后，收到可测速的用量回报就会计入主对话，执行结束后退出合计。子代理不会单独列出。

菜单栏每行显示整段对话的 Tokens、估算费用和当前总吞吐量。当前回合先开始的对话排在上面，速度和用量更新时保持原位。点击即可打开对应工具的对话。会话增减时弹窗自动调整高度，超出屏幕时可以滚动。

工具在更新、中断、重试或上下文压缩后继续执行时，只要日志能确认任务已恢复，原对话就会重新出现在「进行中」。例如，Codex 更新后自动恢复任务，或 Antigravity 自动切换回合 ID。自动恢复不会增加 Codex 的用户回合数。Claude Code 的任务通知要等主对话实际发起请求后才显示。MiMo Code 导入的旧消息和后台整理不会触发「进行中」。

Codex 对话闲置后继续使用时，Tokenory 会继续检查已跟踪的日志，无需手动扫描。工具每次回报用量时，Tokenory 会更新读数。每个代理的速度按本轮已生成的 Tokens 除以回合开始至最近一笔有效回报的时间计算，包含期间的工具执行和等待。等待下一笔回报时，速度保留上次读数。缺少用量或可靠时间时，对应读数显示「—」。例如，Cline 扩展会把用量写回请求开始时的记录，因而可能只有用量和费用。已结束或连续 10 分钟无活动的代理退出合计。主回合结束后，若子代理仍有有效读数，对话继续显示。连续 10 分钟没有活动的对话会隐藏，收到新的活动记录后可重新出现。

在侧栏点「对话」，可按标题或会话 ID 搜索本机记录。日期、工具、模型和提供方决定列出哪些对话。列表中，模型、时间和请求数按列对齐。标题显示不全时，悬停可看全文。点开对话可查看跨天累计值，点击标题旁的复制按钮可复制会话 ID。工具不同的同名会话分别统计。已识别的 Codex、Claude Code 和 Antigravity 子代理单独统计。

Claude Code、Antigravity、Devin CLI、Gemini CLI、OpenCode 等工具有会话标识时，可在对话中查看用量记录并点开计价详情。有已完成的测速回合时，点「平均速度」查看各回合的耗时、生成量和速度。平均速度按这些回合的总生成量除以总耗时计算。缺少测速依据时显示「—」。仅提供账号或每日汇总的来源仍可在「明细」核对。

Codex 还支持按回合展开对话。标题下方依次显示模型、耗时和请求数，当前回合的绿色计时与历史耗时对齐。点击回合可查看每笔请求及计价依据。

### 趋势与明细，集中掌握

点击功能图标可看到短动画。开启系统的「减少动态效果」后直接显示结果。

从统计窗口左侧切换总览、对话、明细和速度。点内容区左上角的「筛选」选择工具和模型，总览、对话和明细还可选择提供方。「明细」保留独立的对话筛选和逐笔记录，右上角的「回到今天」保留当前天数和筛选条件，例如查看过去某周时可直接回到最近 7 天。点左下角的采集状态手动刷新，刷新时圆形箭头旋转。点击趋势图固定所选时段的读数，再点一次收起。活动日历可原位查看某天的用量；展开工具行可查看它用过的模型。

总览的洞察小卡随设备、日期和用量筛选更新。「当前连续」从所选截止日向前统计活跃天数，连续期间显示「火力全开！」。悬停小方格可查近期活跃记录。「活跃日平均用量」显示选区内最近 30 天的每日读数。选择所有设备时，任一所选 Mac 有用量，当天就计为活跃日。

「月度费用估算」用选区日均费用乘以 30。选区包含今天时，按今天已发生的费用计算。实柱显示选区内最近 30 天的每日费用。选区不足 30 天且已完整计价时，右侧虚线柱分配剩余金额。分配时参考同一设备和筛选条件下最近 12 周的工作日、周末和各星期的费用占比。历史越少，越接近均分。历史用量不改变月度总额。

「下月预测」排在「月度费用估算」之后，预测所选截止日的下一个自然月。首行显示预估费用，次行显示预估 Tokens。下方的百分比比较预测费用和截至所选日期最近一个已结束自然月的整月费用。比如选到 12 月 12 日时，次年 1 月的预估费用与 11 月的费用比较。悬停可查看基准月金额。基准月费用为零时只列出金额，历史覆盖或计价不完整时省略对比。

选到今天时，最近一天取昨天。先将同一设备和筛选条件下最近 7 天和最近 28 天的日均请求数取平均，乘以目标月份天数，再按最近 7 天每次请求的平均 Tokens 和等价费用估算整月用量与费用。切换日期范围时，只要截止日相同，预测总额相同。悬停卡片可查看数据截止日和计算方法。蓝色虚线面积图显示每日预计 Tokens，按最近最多 12 周的用量规律分配，悬停逐日查看等价费用和用量。

预测至少需要 7 天历史，且最近 7 天有用量。历史不足 28 天时按已有天数计算。遇到标记为不完整的日期时，只用它之后的日期。请求计数不完整时，直接对两个时间段的日均用量和日均费用分别取平均。计算费用所需的费率有缺失时，只显示可估算的用量。

「周节律」取所选截止日及前 6 天，比较 5 个工作日与 2 个周末日的日均用量。

「缓存效率」按归档费率估算缓存读取和写入合计省下的费用，写入溢价超过读取节省时显示额外费用。「单次请求体量」用有明确请求数的记录计算平均 Tokens，部分记录缺少请求数时会标出已计数的请求数。选一天时，柱图按小时显示均值。只有日汇总时显示当天均值。选多天时按天显示。悬停在卡片上可查看计算方式，悬停在柱上可查看对应时段和均值。

「工时」小卡显示所选日期内本机 AI 的累计工时，并用微图展示各工具的时长。只统计已完成回合与所选日期重合的部分，包含回合内的工具调用和等待。同一会话的重叠时段只计一次，并行会话分别累计。

### 多个工具，自动汇总

支持 43 个 AI 编程客户端的来源发现与用量采集，包括 Claude Code、Codex CLI、Cursor、Gemini CLI 和 OpenCode。自动读取可用的本地日志、数据库或已有缓存，也可为支持额外目录的客户端添加路径。

默认每轮采集结束 60 秒后再次扫描，可在设置中调整。重复扫描不会重复累加；会话累计用量按最新快照更新。

### 费用口径，清楚区分

Tokenory 按 API 参考费率估算美元费用，单独保留来源报告的成本。缺少适用费率的记录标为待计价。实际订阅费用以服务商账单为准。 OpenClaw 有原生请求时间的记录支持按北京时间计算 DeepSeek 峰谷参考价。小米 Token Plan 用量按对应 MiMo API 参考价折算，OpenRouter 的 Step 3.5 Flash 免费路由按零美元计。

Antigravity 中的 Claude Opus 5.5 和 Sonnet 5.5 保留原始推理档位，各档位按对应模型的 API 费率和实际 token 用量估算。

选中一条明细，可查看这笔估算所用的每百万 Token 单价。输出单价包含推理 Token。同一类 Token 跨费率档时显示加权平均单价。历史记录无法按快照核对金额时，保留原估算并隐藏单价。点「复制原始 JSON」可获取完整价格快照。

Tokenory 每 6 小时核对 OpenAI、Anthropic、Gemini、Grok 和 Muse 的官方文本 API 价格。通过交叉校验的新费率会[独立发布](https://github.com/ryekee/tokenory/tree/updates)。这一步只读取公开价格，不上传用量。0.2.10 已支持 GPT-6.3 Astra 的标准、长上下文、缓存读取和 Fast 费率。不同模型各自的长上下文起算点由新版计价引擎支持。

App 在启动扫描后和持续运行期间每 24 小时检查费率。更新后会先备份，再补齐待计价记录。离线时沿用上次有效费率。要立即更新，可在「设置 → 价格」点击「刷新费率」。卡片会预览已有估算按新费率计算后的金额。确认重估后，Tokenory 会备份并写入结果。

### 历史记录，留在本机

已采集的历史在源会话删除后仍会保留。支持导入 CC Switch / tokens.ci 历史 JSON，先预览并处理重叠来源，再保存；也支持撤销导入、数据库备份与恢复。

用量账本和设置保存在 `~/Library/Application Support/Tokenory`。Tokenory 不向 tokens.ci 或其他排行榜上传用量，也不把提示词正文写入账本。参考价格刷新和应用更新检查需要联网。

### 融入 macOS 的日常使用

原生 AppKit 界面，支持简体中文和 English，可设置登录时启动。关闭窗口后继续采集，退出应用后停止采集。

内置更新检查、下载与安装，安装前由你确认。自动检查默认每天一次，可调整频率或关闭。

## 安装

1. 从 [GitHub Releases](https://github.com/ryekee/tokenory/releases/latest) 下载最新 ZIP。
2. 解压后，将 `Tokenory.app` 拖入「应用程序」。
3. 打开 Tokenory，从菜单栏查看用量或进入统计窗口。

下载版适用于 **macOS 15 或更高版本的 Apple Silicon Mac**，使用 Shenzhen Hiko Technology Co., Ltd. 的 Developer ID 签名，并附有 Apple 公证票据。

后续可通过「Tokenory → 检查更新…」或「设置 → 通用 → 关于」更新。v0.1.2 及更早版本需先手动升级一次。

### 更新后看不到用量

应用内更新会替换当前打开的 Tokenory。手动安装时，将新版拖到「应用程序」并选择「替换」。无需卸载旧版或删除用量数据。

如果看到「另一个 Tokenory 正在运行」，点「退出旧版并重试」。也可以点「在 Finder 中显示」找到旧版。

如果看到「用量数据正被占用」，请切换到其他 Tokenory，按 ⌘Q 退出。只关闭窗口会让应用继续运行。如果你在「终端」中运行了 Tokenory 命令，请等命令完成。数据可用后，统计会自动显示。

### 遇到其他问题

- 如果提示缺少应用文件，点「前往下载页」，下载最新版并替换「应用程序」中的 Tokenory。
- 如果只缺少部分用量，在「设置 → 采集与来源」展开对应工具，检查采集位置。保存时会自动合并同一工具下的重复位置，包括已列出的默认位置。需要排查具体文件时，展开「技术详情」。
- 导出失败时，可重新选择保存位置。导入预览过期时，Tokenory 会重新读取文件。请核对新预览后再次确认。
- 如果无法确定上次云端删除是否完成，请在「设置 → 数据与同步 → 云端数据」核实结果。

Tokenory 从本机用量记录读取数据，正常使用无需授予屏幕录制或麦克风权限。

## 支持的客户端

覆盖下列 43 个工具。发现可读的用量记录后自动采集，具体接入方式见表后说明。

| | | | |
| --- | --- | --- | --- |
| Amp | Antigravity | Antigravity CLI | Claude Code |
| Cline | CodeBuddy | Codebuff | Codex CLI |
| Command Code | Copilot | Crush | Cursor |
| Devin CLI | Devin Desktop | Droid | Fx |
| Gemini CLI | Goose | Grok Build | Hermes Agent |
| Jcode | Junie | Kilo | Kilo CLI |
| Kimi | Kiro | MiMo Code | Mux |
| OpenClaw | OpenCode | OpenCodeReview | Orca |
| Pi | Qwen | Reasonix | Roo Code |
| Paseo | Trae | TRAE CLI | Warp |
| WorkBuddy | ZCode | Zed Agent | |

- **本地日志 / SQLite**：直接复用上游解析器。「设置 → 采集与来源」显示发现的文件、记录和读取问题。设置中可为支持额外目录的客户端添加路径。
- **Codex CLI** 自动采集 `.jsonl` 和 `.jsonl.zst` 历史会话。同一会话的文本和压缩副本只计一次。
- **Pi** 优先按日志条目标识和时间识别请求。不同请求共用响应 ID 时分别计入，派生会话中的记录副本只计一次。
- **Devin** 同一会话同时出现在 CLI 和 Desktop 时，优先采用 CLI 的有效用量。重新扫描时会移除能核实的本机重复记录，保留导入记录。
- **Kiro** 会在扫描时检查会话的配套消息文件。
- **Copilot** 直接读取 SDK 的用量日志，包括 VS Code Agent 模式。补回缺失的轮转日志后，下一次扫描会更新历史用量。同一会话已有桌面库或 OTEL 用量时沿用已有来源。额外采集路径可选 Copilot 主目录或其中的 `session-state` 目录。
- **Antigravity** 正式版、Insiders 和 CLI 均可直接读取本机 SQLite。旧版 IDE 会话也支持读取已有缓存。
- **Cursor、Trae 和 Warp** 需要先用上游 `tokens` CLI 同步本机缓存。**TRAE CLI** 单独读取 `~/.trae/cli` 下的本机日志，使用自定义目录时可在采集设置添加路径。
- **Paseo**：发现其配置指定的 Claude / Codex 日志，归入底层工具。**Orca**：发现其 MiMo Code 沙箱数据库，归入 MiMo Code。两者不作为第二份用量累加。
- **统计粒度** 保留来源提供的用量口径。Hermes 按助手消息的时间将会话总量近似分配到各日。新增适配器的源记录暂不参与小时分配。

<details>
<summary>如何生成本机缓存</summary>

安装上游 [`tokens` CLI](https://github.com/missuo/tokens)，按需运行对应命令。

| 工具 | 同步命令 |
| --- | --- |
| Cursor | `tokens cursor login`，再运行 `tokens cursor sync --json` |
| Trae | `tokens trae login`，再运行 `tokens trae sync` |
| Warp | `tokens warp login`，再运行 `tokens warp sync` |
| Antigravity 旧版 IDE | 客户端运行时执行 `tokens antigravity sync` |

</details>

## 使用指南

- **查看统计**：从菜单栏选「查看统计」，按日期、工具或模型筛选。新记录按 Mac 的系统时区归档。已有记录和导入数据保留原日期。
- **使用 HUD** 在「设置 → HUD」分别开启里程表和时速表。菜单栏的 HUD 按钮能关闭整组仪表，再次点击恢复上次的组合。在「主题」里选择机械表盘、拉姆斯、辉光或液态玻璃，两块表会一起切换。液态玻璃在组合时共用一个面板，时速表闲置后收回，里程表留在原位。紧凑模式只降低玻璃面板的高度。拉姆斯和辉光的两表始终等宽。拉姆斯时速表左下角的五个挡片按对话数从左到右依次变为暖白、赭黄、砖红，每五个对话换一档。两表同时开启时，可垂直组合、横向组合或独立停靠。拖动表盘可沿四条屏幕边缘停靠。
- **查看时速表** 有本机对话在工作时自动出现。速度按各对话的实时总吞吐量求和，包含可归属的活跃子代理，最后四舍五入到整数。等待首次用量回报时显示 0，第一盏灯提示预热。闪电或独立指示灯只表示已确认的 Fast 模式。辉光主题下，用左侧拨杆切换 Tokens 和费用，右侧胶木按钮控制音效。辉光的宽松和紧凑模式均预留九根管，切换模式只改变里程表高度。切换读数时管位保持不变，左侧多余的管位会熄灭。时速表的五盏小灯按主对话数依次点亮，超过五个时末灯轻闪。单击时速表查看实时明细，可展开子代理，点击对话查看详情。双击时速表打开「对话」。任务结束后仪表归零，3 秒后收回，悬停或打开明细会暂停收回。
- **里程表自动隐藏** 默认关闭。开启后，无新用量满 30 秒时隐藏，有新用量时再出现。三击读数或外壳默认关闭 HUD，也可以忽略三击，或暂时隐藏 30 秒、1 分钟或 5 分钟。开启音效或调节音量时，机械表盘试听滚轮声，拉姆斯试听翻页声，辉光试听继电器声，液态玻璃试听轻触声。
- **查找回合** 在「速度」悬停于柱体上方或下方的离群点可查看实际发生时间，点击可选中对应回合。点「搜索与排序」可按项目名、已保存的回合名或回合 ID 搜索。标题后的黄色闪电表示该回合使用了 Fast 模式。列表、详情和图表提示可显示 Codex、Antigravity、OpenCode、Devin CLI 已保存的会话名和 Claude 的自定义会话名；缺少名称时可通过时间区分。回合列表每页最多显示 6 条。
- **导入历史**：在「设置 → 数据与同步 → 选择文件」选取历史 JSON，Tokenory 会识别 CC Switch 或 tokens.ci 格式。在预览中核对日期和重叠来源后保存。展开「已导入」可查看或撤销导入批次。
- **备份与恢复**：在「设置 → 数据与同步 → 备份管理」中选择「创建备份」或「从备份中恢复」。恢复前会先备份当前账本。
- **卸载**：关闭登录时启动，退出后删除 App。账本和设置默认留在本机。

在「设置 → 通用 → 外观」选择跟随系统、浅色或深色，在「设置 → 采集与来源」选择 30、60 或 120 秒的扫描间隔。

### 在多台 Mac 上汇总用量

在使用同一 Apple 账号的每台 Mac 上打开「设置 → 数据与同步 → iCloud 同步」。首次开启时，Tokenory 会将这台 Mac 的全部有效历史汇总上传至该账号的 CloudKit 私有库。云端保存设备名称、按日期和小时划分的工具、提供方、模型、来源及其用量与费用。原始日志、会话明细和本机路径留在各自的 Mac。

同步到手机的 Agent 工时按北京时间拆分到每天和各工具。旧版 Mac 更新并重新同步后，手机即可显示它的工时。同步的缓存净节省包含一小时写入附加费，部分记录缺价时显示已计价部分。

「总览」会将本机用量与其他 Mac 最近一次上传的用量相加。在「筛选 → 设备来源」选择「全部」可查看合计，选择列表中的 Mac 名称可单独查看该设备的总览。「设置 → 采集与来源」可查看其他设备的更新时间及各工具用量。菜单栏、HUD、记录和速度仍取自本机账本。合并总览按北京时间显示有可靠时间戳的本机事件和小时分布。Mac 的系统时区可以不同。只提供日期的历史导入与仅有近似时间的记录保留原日期。

子代理卡片汇总各台 Mac 的 Claude Code、Codex 和 Antigravity 用量、估算费用及计数，对话明细在原设备查看。Claude Code 按每个子代理的首笔可见用量计数，续跑继续累加用量。已有子代理日志会在重扫时补齐归因。Antigravity 启动后即使没有用量，也会在采集后同步启动数。多 Mac 总览中的 Claude Code 与 Antigravity 本机会话按合并日期展开。工具排行分别计算 Antigravity App 与 CLI 的子代理占比。

每台 Mac 重传时会替换自己的汇总。**两台 Mac 导入同一份历史，重叠用量会计入两次。** 同一份历史只需在一台 Mac 导入。模型数和活跃天数分别按不同的模型名和账本日期统计。

| 设置中的操作 | 结果 |
| --- | --- |
| 关闭 iCloud 同步 | 本机停止发起上传。已提交的上传处理完毕后，开关显示为关闭。其他设备仍可看到最后一次成功上传的汇总。 |
| 删除本机云端数据 | 本机停止上传，并从云端合计中移除这台 Mac 的全部用量。其他 Mac 继续同步。 |
| 删除全部云端数据 | 清空此 Apple 账号下所有 Mac 的云端用量，各台 Mac 的上传授权一并失效。 |

三个操作都保留各台 Mac 的本地账本。删除需联网完成。此后在哪台 Mac 手动重新开启同步，就会重新上传那台 Mac 的全部历史，包括停传期间新采集的用量。 删除结果未获确认时，可先核实上次删除，或重新确认一次新删除。

## 开发

<details>
<summary>从源码构建与运行</summary>

需要 macOS 15+、Xcode、[XcodeGen](https://github.com/yonaskolb/XcodeGen) 和 `rust-toolchain.toml` 指定的 Rust。当前验证平台是 Apple Silicon。项目内 `.tools/cargo` / `.tools/rustup` 也受支持。

```sh
git clone https://github.com/ryekee/tokenory.git
cd tokenory
TOKENORY_CONFIGURATION=Debug ./script/build_and_run.sh
```

日常本地开发可使用上述 Debug 构建。团队成员直接运行 `./script/build_and_run.sh` 会得到带 CloudKit Production 权限的 Release 构建。脚本从钥匙串匹配 Hiko 的 Developer ID，并核对 Xcode 描述文件或本项目已有签名包中的描述文件，也可用 `TOKENORY_DEVELOPER_ID_PROFILE` 指定路径。

构建及签名验证成功后，脚本退出旧版和本项目的 QA 实例，打开新构建的总览。确认新窗口可见后再将临时 QA 应用移到废纸篓。Production 签名包位于 `.build/trials/latest/Tokenory.app`。

只构建：

```sh
./script/build.sh
# Release 构建
TOKENORY_CONFIGURATION=Release ./script/build.sh
```

Debug 产物为 `.build/xcode/Build/Products/Debug/Tokenory.app`，Release 产物在同级 `Release` 目录。这两种本机构建使用 ad-hoc 签名。App 已包含 Rust helper，登录启动可在设置中开启。

与 iPhone 的 TestFlight 或正式版联调时，使用带 Production CloudKit 权限的 Developer ID 签名测试包，见[实机同步测试](AGENTS.md#实机同步测试)。在 CloudKit Development 环境测试时，使用具备 Hiko 团队开发签名和容器权限的 Xcode 账号运行 `TOKENORY_CONFIGURATION=CloudDebug ./script/build.sh`，产物位于同级 `CloudDebug` 目录。

### 验证与维护

```sh
cargo test --manifest-path cli/Cargo.toml
cargo clippy --manifest-path cli/Cargo.toml --all-targets -- -D warnings
./script/build.sh
xcodebuild -project macos/Tokenory.xcodeproj -scheme Tokenory \
  -derivedDataPath .build/xcode -destination 'platform=macOS' test
```

测试使用独立数据目录，不写个人用量。`macos/project.yml` 是工程源文件，`.xcodeproj` 由 XcodeGen 生成。

- [官网构建与预览](site/README.md)

</details>

## 开源与致谢

Tokenory 基于 [missuo/tokens](https://github.com/missuo/tokens) 的日志发现与解析能力，提供独立的原生 macOS 应用和本地用量账本。感谢上游项目及其贡献者。

<details>
<summary>架构与上游关系</summary>

| | missuo/tokens | Tokenory |
| --- | --- | --- |
| 主要入口 | CLI + Web 排行榜 | 原生 macOS App |
| 用量存储 | 上游提交与服务端流程 | 本机 SQLite 账本 |
| 展示 | Web 页面与排行榜 | 菜单栏、趋势、筛选与明细 |
| 账号与部署 | 依上游服务流程 | 无 Tokenory 账号，无需自建服务 |
| 公共排名 | 上游功能 | App 不提交用量 |
| 共享能力 | 客户端发现、解析、去重、参考价格 | 复用并按需修复 |

基于上游版本 `c2f3857c328478e2599a3ba871151ec255e00831`。`macos/` 是 AppKit App，`cli/tokenory/` 提供本地采集、账本和进程协议，`cli/tokens-core/` 保留并按需更新上游解析核心，`site/` 提供双语官网。上游 CLI、Web 和自托管部署入口见 [missuo/tokens](https://github.com/missuo/tokens)。

保留上游版权，遵循 [MIT License](LICENSE)。图标归属见[品牌资源说明](assets/brand/NOTICE.md)、[双色功能图标说明](assets/duotone/NOTICE.md)和[单色功能图标说明](assets/line/NOTICE.md)。

</details>
