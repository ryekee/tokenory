# cli/tokenory/src/
> L2 | Parent: ../../../AGENTS.md

conversations.rs / conversations/live.rs / conversations/codex_live.rs / conversations/antigravity_live.rs / conversations/sessions.rs / conversations/tests.rs: conversationReport 按日期及工具筛选本机对话，再按工具与会话 ID 汇总跨日有效账本，过滤已知子代理和非会话汇总。仅历史页返回全会话 days，按请求归档日汇总，翻页保持全天总量。Codex 用 turnId 和 turnDate 展开当天请求，单传 turnId 兼容整回合。平均速度只用已完成样本，按回合归档日累计生成量和耗时。菜单栏、速度 HUD 和对话页共用 14 种工具的主回合活动。activeOnly 配合 speedOnly 时跳过标题、历史回合及费用汇总，按根会话返回当前速度、已确认的 Fast 标记和活跃子代理列表。子代理尚无用量回报时保留空值和到期时间，避免重复加总。activeOnly 按本轮开始时间升序，同一时刻按工具和会话 ID 排列，对话页仍按最近活动排序。状态只在 worker 内存中维护，账本写入成功后更新，连续 10 分钟无活动时隐藏。保留近期终止状态，防止旧副本使已中止的任务再次出现。用量及费用按会话累计，实时总吞吐量按各代理本轮已回报的生成量和对应时间分别测速，再按根对话求和。Codex 和 Antigravity 沿已确认的父链查询，Claude Code 按会话和代理 ID 去重，缺少代理 ID 的行与账本共用文件名解析规则。Codex 主对话按唯一别名与回合 ID 展开，已确认的自动续跑在执行时按自己的回合 ID 展开请求。其他工具分别分页读取用量记录和已完成的回合样本，不按相邻时间分摊费用。
rollout_cache.rs: 活跃文件使用临时 SQLite 缓存。macOS worker 对修改满 120 秒的历史日志，在 core/cache/analytics-v1 分别缓存诊断、回合、活动和 OpenClaw 结果，按批次提交。用路径摘要查找，校验文件系统、文件编号、大小、修改及状态变更时间。解析语义改变时升级缓存版本。首次全量扫描在诊断库中保存已核对的 Codex 文件身份与消息缓存指纹摘要，最多 8192 个，每个 32 字节。新进程同时检查校验和、文件状态和缓存指纹。首次扫描只在尚无标记或数量变化至少 64 个时保存，实时追加不写此表。缓存不可用时重新解析源文件。解析完成后若文件轮转或无法复查时间，保留解析结果并跳过本次缓存写入。
worker_memory.rs: macOS 的 Rust 和 SQLite 共用系统分配器。IPC 在批次和集中读取结束后收缩账本连接的页缓存，再通知系统回收空闲堆页。
clients.rs: 声明客户端来源和扫描路径，包括 Copilot SDK 日志与独立的 TRAE CLI。
codex_watch.rs: 按采集器默认目录和额外路径监听 14 种工具的会话日志与数据库，含 Codex headless 和压缩归档。已跟踪的 Codex JSONL 保留到文件移除、路径退出采集范围或 worker 退出，其他来源闲置 10 分钟后停止轮询。忽略 SQLite 读锁和读连接创建或移除的空 WAL。通知、活跃文件轮询和全量扫描只跟踪含数据的 WAL，已跟踪的非空 WAL 被截断仍触发更新。
collector.rs: 批量转换记录时保留稳定排序，逐步释放已消费的消息数组容量。实时 Codex 采集与后台复扫在验证文件前缀后复用磁盘分片，尾部达到 512 KiB 或距已存源文件修改时间达到 180 秒时更新分片，单独 CLI 解析仍会补存。只读采集源日志并更新账本及独立回合分析。按变更工具刷新，Codex、Claude 和 Antigravity 可定向读取日志或数据库。Codex 驱动的 OpenClaw 和已覆盖的 Devin Desktop 记录按对应关联来源核对。Antigravity App 以 responseId 跨 RPC / SQLite 会话迁移并保留原价，增量扫描合并同名数据库副本。生成表读取不完整或 Copilot SDK 轮转日志缺失时保留已采历史。只有来自请求的时间参与小时分布。分析失败只影响诊断。Devin CLI 和 Pi 在确认是同一请求后替换旧键，沿用原价格快照。仅撤销被本轮有效 CLI 用量覆盖的本机 Devin Desktop 事件。跨会话迁移旧 Antigravity 记录时按工具限定历史键范围。
collector/scan_cache.rs: Codex 与 OpenClaw 共用相同的文件清单。仅当会话前缀匹配、无镜像冲突且新增事件提交成功时推进定向扫描清单。仅对能核对完整输入的来源复用已入账的全量采集结果。检查主文件、SQLite WAL、Claude 父日志与元数据、Kiro 消息和 Copilot 轮转日志。Codex 与 OpenClaw、Devin CLI 与 Desktop 各自共同解析，跳过的文件和数据库不送入解析器。Antigravity 启动证据独立刷新。
collector/hermes.rs: 替换 Hermes 本机会话快照时，按原用量组保留历史费用和归档时区。后续同组增加的用量沿用原费率依据。
turn_analytics.rs / turn_analytics/: OpenClaw 对 rollout 日志的判定单独使用 RolloutCache，包含空结果。首轮扫描让不同解析器相邻读取同一份日志。数据库沿用文件与 WAL 联合校验。解析来源能力、别名、活动及完成回合。Claude 主线程请求、Cline 重试、Devin 压缩后的新调用、Kimi 定向交接与 Qwen 重试均可恢复活动。按消息 ID 排除 MiMo 的 Claude 导入记录，跳过后台整理，区分 Kilo 主模式与子会话。OpenCode、Pi、OpenClaw 在新请求写入而用量尚未返回时也可恢复活动。`transcript_activity.rs` 复用回复去重结果，`live_inputs.rs` 按请求累计有效输出并单独跟踪工具活动，`transcript_activity_tests.rs` 检查主会话、终止和重放。`antigravity.rs` 按主会话中的用户输入及带生成序号的系统续跑事件识别活动，跟随执行器切换回合 ID，并按 `executor_metadata` 的结束位置收尾。已完成回合仍按用户输入计数，合并工具等待。证据不足不估 token；有效来源重开回合返回精确撤销 ID。Claude 回合只在各回复报告的推理速度一致时返回速度。速度页按选中的会话去重查标题。OpenCode 从 SQLite 或旧会话元数据读取，Devin CLI 按回合的 sessions.id 匹配数据库标题，Claude 只取父日志的自定义标题并按文件变更刷新。HUD 的时间戳请求跳过标题读取。
agent_work_time.rs: 以本机已完成回合计算 Agent 工时。按半开时间窗裁切，同一工具与会话内合并重叠区间，跨会话累加。`agentWorkHistory` 按报告时区生成各工具的每日工时，供洞察在切换日期时复用。现有 `agentWorkTime` 保留工具和会话排行。供应商筛选只采纳能由有效本机账本中的同会话、同模型定时请求唯一归属的回合。
codex_turns.rs: 从文本日志和压缩归档校验已完成的主回合，并识别 OpenClaw 驱动的本机 Codex 回合状态，缓存未变化日志，保存无正文的统计并按日期和模型查询。按回合开头的同线程、同模型设置保存所选推理速度。
codex_subagents.rs / codex_subagents/logs.rs: 从文本日志和压缩归档识别明确派生的 Codex 子代理和用户发起的主代理回合，与 OpenClaw 的 Codex 引擎共用用户输入识别和续跑归属，应用更新、守护进程恢复、中断续跑、目标推进和跨对话消息需有明确触发及本对话的先前用户输入。只将用户发起的回合计入主回合数。持久化线程、父关系及回合开始证据。用有效账本汇总可归属的 Tokens、已有费用估算和未计价 Tokens，独立计算启动数。
claude_subagents.rs: 按有效账本中的 Claude 子代理身份汇总对话、模型及计价，按首笔可见请求归档计数，并从可用的父会话日志读取本机和共享日期总览使用的标题。
antigravity_subagents.rs: 识别 invoke_subagent 和 Swarm 的成员加入记录，将 App 与 CLI 的启动证据与账本修订一同保存，按有效账本生成本机日期和多 Mac 共享日期的子代理对话明细。先提取会话、模型、Tokens 和金额，再排序汇总，避免日期预载反复写入完整 JSON。
config.rs: 读取系统时区用于新记录归档并保存采集配置；读取扫描器实际默认路径，拒绝新添重复目录并保留历史配置。
db.rs: 维护 SQLite schema、记录和备份。普通补价只读取待计价记录的部分索引。恢复后修订号大于恢复前账本与备份的修订号。迁移/恢复包含独立回合表，自动备份保留 3 份，预览保留 24 小时内最近 3 份。
annual_recap.rs: IPC 通过独立只读事务计算年份和报告，最多缓存同一账本修订和系统时区的五项结果。按设备快照相同的北京时间计算可选年份、用量、小时分布、工时和子代理。按日导入及近似时间沿用归档日期，codexDailyCounts 供跨设备合并后求峰值。
subscription_usage.rs: subscriptionUsage 与年度查询共用有界异步队列，在一个独立只读事务内按时间索引汇总 1 至 16 个不重叠的半开窗口。有效账本中只取本机 event 和 sourceRecord，按工具和供应商 ID 精确筛选。可选 modelGroup 在同一范围内限定 gemini、claudeGpt、opus、sonnet、fable、spark 或 codexMain，未传时保留全部模型。返回账本修订、Tokens、已知 API 估算、缺价 Tokens、记录数与按来源时间计入的记录数。此结果不证明订阅账号归属。
usage_changes.rs: 在汇总事务内安装临时触发器。记录用量和覆盖选择变动前后的日期，总览和设备同步分别消耗。其他连接写入、恢复备份、时区变化、历史节省金额发布时重建。子代理归属变化使设备快照失效。

device_snapshot.rs: 从单一 SQLite 读事务导出有效历史，按归档日保留北京小时分组和本地子代理证据，跨日合并后只返回统计量。包含按工具、来源、供应商、模型汇总的用量和可筛选的 Codex、Antigravity 和 Claude 子代理计数。新快照标记请求数的完整性。支持读取旧版设备快照，原始对话与日志路径留在本机。云端与本机展开明细共用日期规则，精确事件按北京时间归日，按日导入和近似时间保留原日期。
设备快照先按归档日投影必要列并分组，再合并同一北京时间、工具、模型、来源和代理归属的汇总。临时表与导出共用事务，失败时一起回滚。
设备快照的 `agentWorkDays` 按北京时间拆分已完成回合，先合并同一工具与会话的重叠区间，再按日、工具累加工时。空数组表示已知无工时。快照汇总同时携带缓存净节省和已计价的缓存 token 数，完整计价的分组另附净额。
import.rs: 识别历史文件格式，预览、提交和撤销历史导入。
ipc.rs: 普通请求把已有 JSON 结果直接移入响应。总览、明细、对话和工时等页面查询结束并进入空闲后，统一释放未使用的缓存页。异步年度查询在回复后也安排空闲回收。turnSpeed 仅返回当天按时长加权的速度。并行刷新标准价、分档、工具别名和上游目录。更新设置时保留仍在采集范围内的文件跟踪。`recordPricing` 接收一条明细并复用最近解析的快照，`priceSnapshot` 返回完整目录。每次开始扫描时读取系统时区。增量采集改变账本或主对话活动时，发送 `conversationChanged` 通知。增量采集中收到手动扫描请求时返回排队状态，在增量批次后启动一次全量扫描。向原生应用提供 worker JSON 协议、默认采集路径、有效账本的已用模型、对话目录、按会话查标题、总览子代理卡及 codexTurns / turnAnalytics / agentWorkTime 查询。列表用的 turnAnalytics 可附按工具和会话分组的本地标题，供速度页搜索。时间戳窗口查询省略标题。`dailySourceUsage` 接受空对象，一次返回全部日期的有效用量，每行仅有 date、client、source、tokens。 `deviceUsageSnapshot` 接受 `stream: true`，按同一请求 ID 返回有序 UTF-8 分块及完成帧。旧单帧请求超过 64 MiB 时返回可恢复错误。
lib.rs: 导出账本引擎与价格别名模块。
main.rs: 提供 CLI 命令和单写者锁。validate-pricing-aliases 离线验证别名文件，不打开账本。worker 和 restore 遇到写入锁争用时返回 75，compact 回收空闲页。
remote_pricing.rs: 并行拉取兼容、分档与别名文件，独立保留有效版本。只收到别名修订时沿用已有费率。
pricing_aliases.rs: 校验别名全量表、内置版本和独立缓存，按工具、供应商和原模型 ID 精确匹配，拒绝重复、跨厂和链式映射。
price_coverage.rs: 普通补价按待计价记录的供应商、模型、工具及用量、当前快照 ID 和本地上游价格文件状态复用未命中结果。增量入账、历史导入或价格来源变化后重新检查。读取失败、文件变化或事务失败时重试，不保留上游价格索引。扩展模型和别名的归档费率，含 Muse 原厂归属与分档规则。首次扫描由 IPC 先合并官方表和缓存，再补齐待计价记录。用 OpenClaw 原生事件键核验请求时间，保留文件时间回退与按日聚合的边界。
cache_savings.rs: 按记录的归档价目分批计算历史缓存净节省金额，保存进度。历史结果全部就绪时递增一次账本修订，日期筛选读取同一版汇总。 重新扫描仅修正会话或子代理归属时保留原缓存节省金额。升级前保存的导入和重估预览按原价格快照补齐净额。
pricing.rs: 保存价格快照，计算估算并重估历史。普通扩价排除工具专属别名，再按供应商和模型合并剩余用量。完整刷新仍包含所有已用模型。重估预览按明细顺序一次读取筛选范围内的全部有效记录，保留原始 JSON 供确认时核对。按归档快照复算分项费用，合计与账本一致时才返回有效单价。快照归档当时的别名表，优先使用同名官方费率，其次取同厂目标费率及其分档。兼容旧版 Antigravity 合成价格。升级时用当前快照补价，保留日志模型 ID 和已计价金额。Codex 自动审批用固定参考价。小米 Token Plan 使用对应 MiMo API 美元参考价，MiMo v2 Pro 的计价依据标明是否应用长上下文费率。OpenRouter 已验证的 Step 3.5 Flash 免费路由为零。GPT-6.2 支持长上下文、Fast 和按快照日期确定的 Ultrafast 优惠。
queries.rs: 明细分页与历史重估共用筛选条件和排序。liveUsage 供 HUD 与菜单栏读取同一事务内的合计和工具分组。保留时间戳和归档日期索引，在排序前投影必要的标量，避免写出完整记录。 当日用量支持时间戳半开区间，按设备本地午夜查询。按有效来源、筛选和对话查询用量与 Fast tokens、已知估算费用。总览按工具与模型交叉聚合。总览、全年活动和洞察共用 SQLite 临时汇总，普通追加只重算受影响的归档日，按日期排序必要字段。跨夏令时的单日图、对话和精确时间范围仍读取原始记录。对话目录按工具与会话 ID 汇总，实时读取 Codex 本地标题索引以及 Antigravity App、Insiders 和 CLI 的 `conversation_summaries.db`。insightContext 返回同一账本修订下截至选区末日的日汇总和选区内 24 小时分布。仅在全部记录具备请求数时提供请求合计。当请求或价格覆盖无法从合计还原时，另外提供请求数大于零的记录对应的 Tokens、请求数和完整费用（含零 Token 请求缺价），供单次请求体量使用。activity 聚合归档日期、工具、模型及按系统时区分配的小时用量。daily_source_usage 按账本日期、工具与选中来源汇总 Tokens。
usage.rs: 定义用量记录和 token 分类。


设置页的 prices 请求只传输非空费率和展示字段。普通 prices 请求保留完整快照与历史。明细 detailPage 在同一数据库快照中读取页记录与账本版本。

price_catalog.rs: 合并全量离线目录、价格缓存和当前规则。分档模型展示标准价，设置 IPC 另传切档起点和长上下文费率供分组。

[PROTOCOL]: Update this header on change, then check AGENTS.md
