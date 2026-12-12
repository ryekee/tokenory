# macos/Tokenory/Models/
> L2 | Parent: ../../../AGENTS.md

PriceCatalog.swift: 在后台解码展示目录、已用模型及缺失费率，按完整费率和时段分组，读取供应商品牌。
上传手机的设备快照兼容可选的逐日工具工时，保留旧设备的未知状态。
DeviceUsageSnapshot.swift: 定义总览设备选择及版本化的设备汇总交换格式，以 ID 标识所选远端设备。兼容汇总使用北京时间，按设备替换，生成日期、维度、工具下的模型及全年活动报告。汇总 Claude Code、Codex 和按工具分组的 Antigravity 子代理启动次数、用量及费用，并兼容较早的设备快照。设备合并保留各分组的缓存净节省、计价覆盖及正请求样本的费用覆盖，零 Token 请求未计价时费用均值留空。
EngineMessages.swift: UsageDetail 可回传给 worker，RecordPricing 携带快照摘要和按用量折算的有效单价。LiveUsage 仅携带账本修订、用量合计与工具分组。定义 IPC 报告、请求错误、对话、Fast 用量和子代理统计。Claude Code 和 Antigravity 报告区分本机日期和共享日期的对话明细。工具排行按工具键取汇总，设备快照按请求 ID 分块。
HUDReading.swift: LocalUsageDay 按设备当前时区计算本地日与夏令时午夜边界；将当日汇总映射为精确整数和美分；定义小步进的进位缓动、大跨度限转、长渐停曲线及连续位置和速度的目标追加。
UsageTrend.swift: 按本机或设备汇总时区构造趋势，按实际日长展示小时和夏令时重复小时。
UsageActivity.swift: 补齐日历日期，计算连续活跃和使用规律，保持未知费用的模型移动平均。用同一份日历索引对齐各模型数据。提供带顶部留白的堆叠峰值供走势右轴选档。
DesktopUsageInsights.swift: 按选中范围和全历史日汇总计算洞察指标、近期活跃方格、日费用和用量走势、费用完整性、按已知请求数匹配 Tokens 与费用的每日单次请求均值、模型集中度、峰值三小时与工作日/周末分布；消费已聚合的小时数组，不读取逐条账本记录。

AgentWorkTime.swift: 读取按报告时区和工具归档的每日工时并建立累计值，通过日期索引相减即时展示所选范围工时；旧回合查询使用含起点、不含终点的毫秒区间，按所选语言显示时长。

TurnAnalytics.swift: 解码回合、按工具分组的本地会话标题和能力目录。计算全范围指标及小时、日或周速度分布，提供四分位、对齐箱体的时间标签和回合绘图位置、代表回合、最近点及回合搜索。按报告身份、筛选和排序条件复用当前结果。

[PROTOCOL]: Update this header on change, then check AGENTS.md
