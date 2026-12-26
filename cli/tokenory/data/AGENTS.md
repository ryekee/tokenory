# cli/tokenory/data/
> L2 | Parent: ../../../AGENTS.md

pricing-aliases.json: 工具及供应商限定的单跳别名全量表。既是内置初始版本，也是定时同步到 updates 的人工审核源。增删映射都须递增独立修订号。
remote-pricing.json: 兼容表的本地样本及人工补发输入。最新版本以 updates/pricing.json 为准。定时任务直接读取 updates 中的兼容表和 pricing-tiers.json。
price-catalog.json: 由 update_provider_catalog.py 生成的 models.dev 离线费率。

[PROTOCOL]: Update this header on change, then check AGENTS.md
