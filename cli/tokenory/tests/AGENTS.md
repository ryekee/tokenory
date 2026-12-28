# cli/tokenory/tests/
> L2 | Parent: ../../../AGENTS.md

agent_work_time.rs: 真实 worker 验证跨界裁切、单会话区间合并、并行会话累加、按工具汇总、工具与模型筛选、供应商请求证据和空范围。
activity.rs: 验证有效来源、维度与对话筛选、对话搜索、分页独立、未知费用和工具/模型分组下的 Fast tokens 与已知估算费用。
antigravity.rs: 验证 Antigravity App、Insiders 和 CLI SQLite 直读、旧缓存去重、模型枚举不计入 input、小时分布、会话标题、完成回合与工具等待、子代理排除以及 WAL 实时监听推送。回归覆盖空闲 WAL 数据库不重复扫描、旧缓存通知、跨会话账本迁移、历史计价继承、回退时间不分配小时，以及多库与部分读取保护。
storage_retention.rs: 验证自动备份轮替、手工备份保留、预览过期及 ID 不重用、压缩后账本与撤销历史不变、连续升级只备份一次。
backup_restore.rs: 验证备份恢复和修订递增、v6 升级前的自动备份，以及 v7 子代理证据保留和缺表校验。
cli.rs: 验证 CLI 账本接口、worker 和 restore 写入锁争用的专用退出码、锁释放后重启和其他失败的区分。
clients.rs: 验证客户端目录、额外扫描路径、快照更新，以及 TRAE CLI 与 Trae 账户缓存的独立归类和归档副本去重。
copilot.rs: 验证 SDK 累计检查点的跨日增量、同会话来源去重、轮转日志缺失和重扫行为。
hermes.rs: 验证历史本机快照跨日分摊，保留费用、费率和归档时区，已导入批次保留原记录，源读取失败时保留本机历史。
turn_analytics.rs: 验证多客户端完成边界、分支排除、分列推理量、筛选目录和 Codex 兼容；续跑撤销、最终恢复、损坏源历史保留及分析失败不阻断账本；Claude 推理速度须由全部回复一致报告。stdio 用例验证 OpenCode、Devin CLI 的标题与 Claude 自定义命名，检查改名、范围与 HUD 跳过标题读取。
codex_turns.rs: 验证回合去重、用量对账、未知值、工具阻塞区间、扫描缓存、查询及迁移恢复；所选推理速度归属于回合开头的线程和模型。
codex_archive.rs: 验证文本和压缩副本去重、归档中的新增用量、回合和子代理统计，以及损坏归档对已有记录和其他来源的隔离。
codex_subagents.rs: 验证实际采集和入账中的启动去重、嵌套父会话、主代理开始回合、模型筛选、覆盖选择、费用缺失和既有总览口径。
collection.rs: 验证采集和入账，覆盖 Devin CLI 重扫去重及原价格依据。
perf_regressions.rs: 检查追加后复扫、价格切换、镜像、写入失败和扫描中日志变化。用常驻缓存验证 OpenClaw 与 Codex 去重、Devin 双向补采及旧快照纠错、Kiro 消息与 Copilot 归档单独变化、写入失败重试和 Antigravity 启动证据。另检查跨归档日期的实时用量和连续采集间隔。
device_work_days.rs: 验证北京时间跨日、同会话去重、并行累加和只改回合的采集修订。
coverage.rs: 验证 coverage 的账本接口和行为，包括更换和撤销选中来源后的逐日用量。快照的小时、子代理、隐私和 worker 入口回归分别位于 hourly.rs、codex_subagents.rs 与 ipc.rs。
history_import.rs: 验证 history_import 的账本接口和行为。
hourly.rs: 验证系统时区的小时汇总、夏令时重复小时、不同账本时区在北京午夜附近的设备快照、历史导入保留日期及子代理时间。
identity.rs: 验证 identity 的账本接口和行为。
ipc.rs: 在实际 worker 上验证异步年度请求的 ID、错误和输入结束后的回复，以及单条费率和完整快照请求、增量采集中排队手动扫描、带 UTF-8 的快照分块拼接及后续请求。
migration.rs: 验证 migration 的账本接口和行为。
pricing_aliases.rs: 隔离测试按工具匹配、官方目标价、缓存与分档、独立更新、离线升级、撤回、备份和旧快照重放。
pricing.rs: 验证重估预览跨页筛选且不改写已有金额。验证长上下文、加速、分时、缓存写入和历史估算不一致时的明细单价。验证历史快照的缓存净节省、缓存写入溢价、缺价记录和设备快照的计价覆盖。验证账本接口和行为，覆盖 Antigravity Gemini 别名、官方精确价格优先级、Claude 5.5 的推理档位及升级补价、GPT-6.2 费率、长上下文、速度及优惠截止边界、远程费率覆盖、OpenClaw 时间依据、MiMo 订阅和长上下文计价依据、免费路由、旧库的首次补价和离线回退。


context_pricing.rs: 验证按模型切档的临界值、归档快照、别名、独立修订、启动时旧缓存优先级和旧版兼容性。
price_catalog.rs: 验证未使用供应商、峰谷与参考规则、订阅价格边界。

codex_live.rs: 时区切换仅影响新归档、真实 worker 文件监听、打开句柄追加、半行、重复、归档副本与全扫描对账；验证 Codex 压缩用量在变更文件扫描和全量账本中一致。

local_day.rs: 跨账本日期的本地午夜范围、包含起点/排除终点、日汇总回退与历史不变。
pi.rs: 验证重复响应 ID 的独立请求、派生会话去重、旧键迁移时保留的原费用与时区，以及来源损坏或缺失后的历史保留。

claude_subagents.rs: 验证同名 Claude 子代理分开统计、跨日续跑、重扫和设备快照。

activity.rs 覆盖洞察查询的历史日汇总、范围小时分组、按日导入及请求数缺失，核对原始查询、日期缓存、设备快照中的可计量请求样本，包括零 Token 请求未计价时的费用覆盖。

[PROTOCOL]: Update this header on change, then check AGENTS.md
