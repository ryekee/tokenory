# macos/Tokenory/Models/
> L2 | Parent: ../../../AGENTS.md

PriceCatalog.swift: 在后台解码展示目录、已用模型及缺失费率，按完整费率和时段分组，读取供应商品牌。
上传手机的设备快照兼容可选的逐日工具工时，保留旧设备的未知状态。
DeviceUsageSnapshot.swift: 保留各分组缓存净节省、计价覆盖以及旧版快照。 定义总览设备选择及版本化的设备汇总交换格式，以 ID 标识所选远端设备。兼容汇总使用北京时间，按设备替换，生成日期、维度、工具下的模型及全年活动报告。汇总 Claude Code、Codex 和按工具分组的 Antigravity 子代理启动次数、用量及费用，并兼容较早的设备快照。
EngineMessages.swift: 定义 IPC 报告、请求错误、对话、Fast 用量和子代理统计。Claude Code 和 Antigravity 报告区分本机日期和共享日期的对话明细。工具排行按工具键取汇总，设备快照按请求 ID 分块。
HUDReading.swift: LocalUsageDay 按设备当前时区计算本地日与夏令时午夜边界；将当日汇总映射为精确整数和美分；定义小步进的进位缓动、大跨度限转、长渐停曲线及连续位置和速度的目标追加。
UsageTrend.swift: 按本机或设备汇总时区构造趋势，按实际日长展示小时和夏令时重复小时。
UsageActivity.swift: 补齐日历日期，计算连续活跃、洞察和使用规律，保持未知费用的模型移动平均。用同一份日历索引对齐各模型数据。提供带顶部留白的堆叠峰值供走势右轴选档。

TurnAnalytics.swift: 解码回合、按工具分组的本地会话标题和能力目录。计算全范围指标及小时、日或周速度分布，提供四分位、离群点的绘图位置、代表回合、最近点及回合搜索。按报告身份、筛选和排序条件复用当前结果。

[PROTOCOL]: Update this header on change, then check AGENTS.md
