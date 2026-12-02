# Tokenory - 本地 AI 用量和等价费用账本
Swift 6 + SwiftUI + Rust + SQLite + Sparkle 2.10.1

## 模块地图
- `macos/Tokenory/`：原生菜单栏和统计窗口。通过 IPC 调用 Rust worker。超时记录在 macOS 统一日志的 `ee.ryek.tokenory / EngineIPC`。后台读取保留可用读数和内部诊断，需要重试或确认的错误卡片使用警告底色和文字按钮。全年活动日历和回合统计在后台整理，记录按账本版本分页并显示归档时区的时分，详情按需加载价格快照。设置按分区取数。统计窗口侧栏常驻，分栏材质延伸至顶边，页面筛选悬浮在左上角，总览可按名称查看单台 Mac 或所有设备的合计，明细另设对话筛选，日期和扫描位于右上角。主窗口关闭后隐藏，HUD 的三击动作选为忽略时，第二击直接唤回窗口。总览包含洞察、原位日期检查、固定图表读数及工具下的模型聚合。历史导入由 worker 识别格式，保存与重估在原有卡片内反馈。
- `macos/TokenoryTests/`：原生状态、展示和协议测试。
- `cli/tokenory/`：本地账本、采集、导入、计价和 IPC。SQLite 实时监听跳过共享内存通知，手动扫描可在增量采集结束后执行。子代理查询在 `src/codex_subagents`、`src/antigravity_subagents.rs` 和 `src/claude_subagents.rs`；data 保存离线全量目录。
- 手机洞察同步：设备快照按北京时间和工具传输已完成回合的 Agent 工时，按每笔记录的历史费率计算缓存净节省，并附已计价的缓存 token 数。旧版快照可省略这些字段。
- 多 Mac 同步：`cli/tokenory/src/device_snapshot.rs` 导出有效账本的用量及子代理汇总。原生代码位于 `macos/Tokenory/`，其中 `Models/DeviceUsageSnapshot.swift` 按设备计算总览与活动图，`Services/DeviceCloudSync.swift` 管理私有库的设备授权、快照替换和撤回，`Stores/DeviceSyncStore.swift` 对接本机 worker、云端和界面。
- `cli/tokens-core/`：上游日志解析及价格数据适配。Codex 补计上下文压缩用量，采集 `.jsonl.zst` 历史归档并与文本副本去重。Pi 按日志条目及时间区分独立请求。Devin CLI 按会话内请求去重，Antigravity App、Insiders 与 CLI 直读本地 SQLite 并与旧缓存去重。Copilot 合并 SDK 日志与既有来源，Hermes 按助手消息时间分配累计用量，TRAE CLI 直接读取独立的本机日志。
- `assets/brand/`：产品图标和原生品牌资源的生成源；providers 为生成的全量供应商品牌源。
- `script/`：构建、资源生成、签名和发布入口。
- `DESIGN.md`：UI/UX 设计规范与验收清单。
- `site/`：双语官网、交互式 HUD 演示和正式发布记录。
- `local-data/design-assets/`：本地设计原型、草图和审阅记录。
- `local-data/dev-assets/`：本地开发笔记、决策、验收记录和工具配置副本。编译结果存放在忽略的 `.build/` 和 Cargo `target/`。
- `codex/upstream-sync`：本地分支，跟踪 `upstream/main`。审阅 `cli/tokens-core/` 的增量，测试通过后合入。
- 原生 HUD：`Views/MechanicalHUDView.swift`、`Services/HUDController.swift`；处理双击、三击、闲置自动隐藏、用量唤醒和屏幕跟随或固定。界面和交互约定见 `DESIGN.md`。

## 入口和约束
- `macos/project.yml`：XcodeGen 项目源。不要手改生成的 Xcode 项目。
- `cli/Cargo.toml`：Rust workspace。
- `script/build_and_run.sh`：构建并启动原生应用。
- `script/generate_brand_icons.py`：由 `assets/brand/` 下的字形和供应商品牌素材生成原生资源。
- `cargo test --manifest-path cli/Cargo.toml -p tokenory`：账本测试。
- `xcodebuild test -project macos/Tokenory.xcodeproj -scheme Tokenory -derivedDataPath .build/xcode -destination 'platform=macOS'`：原生测试。
- 新记录按系统时区归档，已有归档日期及导入日期保留。多 Mac 汇总沿用共同交换时区。
- 价格更新自动回填待计价记录并备份；已有金额重估先预览并备份。
- 源成本、标准费率估算和订阅扣费保持独立。
- 修改模块时更新文件契约、模块地图和对应使用说明。

## 桌面交互性能防回退

改动总览卡片、图表、列表、设置、窗口生命周期或它们共用的 Store、IPC 时，先确定哪个用户操作会多做工作。改动前留一份该操作的基线，交付时复测同一路径。新增洞察或工时卡时，把全量计算放在对应页面的数据请求中，避免每次 HUD 刷新、滚动或鼠标移动都重新计算。

| 交互 | 需要保留的行为 |
| --- | --- |
| 总览滚动、悬停 | 全年日历按周用 Canvas 绘制，365 个日期仍能逐日点击、键盘导航和用读屏访问。图表悬停复用已有数据点和路径，只更新命中区域。停留达到展示延迟才构建提示内容。静止读数用普通文本，数值变化时才启动动效，并遵循「减少动态效果」。 |
| 明细翻页、展开 | 筛选和账本修订相同时，翻页只取 `detailPage`，复用合计与设备汇总。修订变化时重取完整报告。行使用稳定身份和固定列布局，日期、时分按当前页、语言和时区复用。点击一行只更新所选详情。用户展开价格快照后才发起 IPC，并在后台排版 JSON。 |
| 速度页与新增统计卡 | 全范围聚合、搜索和排序移出主线程。回到主线程发布前，核对当前设备、筛选和数据版本，丢弃过期结果。选中回合和翻页复用已有排序。离页、隐藏或最小化后暂停该页专用查询。离开期间有更新，回来只补查一次。菜单栏和 HUD 的当日读数独立刷新。 |
| 设置 | 按当前分区取数。打开通用、HUD 或关于时，账本管理请求应为 **0**。进入价格页才请求展示所需的费率字段，后台解析和分组。输入搜索词时复用排好的模型选项。 |
| HUD 唤回主窗口 | 红色关闭按钮和 `⌘W` 隐藏并保留同一窗口、滚动位置和选中详情。三击设为「忽略」时第二击直接显示。三击有动作时，第二击立即给出按压反馈，并等待系统连击判定。分别验证首次开窗、隐藏后恢复和最小化恢复。 |

**怎样判断回退。** 在同一台 Mac 用 Release 构建、同一份隔离账本、相同窗口尺寸和操作顺序，交替运行改动前后版本。只测受影响的场景，保留各轮数据和中位数。功能测试核对交互语义。流畅度用真实窗口测量。

- **滚动和点击**：可沿用 365 天、8 个工具、24 个模型的总览，或单页 200 行明细。检查中文深色宽窗和英文浅色窄窗。原对照按 60 Hz 上下往返两次，记录 240 个显示回调间隔的 P95、最长值和超过 25 ms 的次数，同时记录 CPU 用时和峰值内存。点击从输入计到详情可见，单独记录展开快照的耗时。
- **查询和窗口**：用 2 万条记录翻 50 行一页，或用 1.2 万个回合切换选中项。分别记录 IPC 次数、查询耗时和窗口更新时间。HUD 从第二击计到窗口可见，按三击设置分组。内存比较各进程首次开窗前与关闭稳定后的 `phys_footprint` 差值，同时记录空闲 CPU。
- **历史参照**：`e0404c0` 在 M2 Max 上，中文宽窗总览滚动的最长回调间隔从 161 ms 降到 50 ms，明细翻页查询从 593 ms 降到 46 ms，三击设为「忽略」时 HUD 热开从 778 ms 降到 59 ms。这些数值对应上述测试负载。评估新改动时，以同机前后对照为准。若稳定出现更长停顿、额外查询或更高资源占用，定位并修正后再验收。

现有回归用例见 [UsageStoreTests.swift](macos/TokenoryTests/UsageStoreTests.swift)（分页与离页扫描）、[HUDTests.swift](macos/TokenoryTests/HUDTests.swift)（窗口复用与手势）和 [TurnAnalyticsTests.swift](macos/TokenoryTests/TurnAnalyticsTests.swift)（排序复用与失效）。

## 实机同步测试

- 用户说「实机同步测试」「实机同步联调」或要用 iPhone 的 TestFlight／正式版核对 Mac 数据时，按以下步骤构建并验签测试包。默认使用 CloudKit Production。仅在明确指定 Development 环境时使用 `CloudDebug`。
- 以当前工作区构建可区分的 Release 测试包，签名副本放在 `.build/trials/`。用 `script/cloudkit_release_profile.py prepare` 匹配 Developer ID 签名与 Production 描述文件，按 `script/package_release.sh` 中从内到外的顺序签名。验签使用 `codesign --verify --deep --strict` 与 `script/cloudkit_release_profile.py verify`。公证、上传和发布走单独授权的发布流程。
- 启动测试包后核对实际进程路径和 build。让该 Mac 采集一笔新用量，确认接收端同一台 Mac 的快照已更新。分别报告签名权限、Mac 端云端访问和 iPhone 回读证据。

## 计价维护

- **需要修改计价逻辑**：在 App 端修复对应逻辑，包括 Rust worker。模型归属、请求时间、token 类别或计费规则错误属于此类。
- **模型已正确识别，仅缺少费率**：更新 `cli/tokenory/data/remote-pricing.json`，保留仍有效的条目并递增 `revision`。用 `script/publish_pricing.py` 独立发布到 GitHub `updates` 分支的 `pricing.json`，并验证已发布版本的 App 刷新费率后能回填待计价记录。

## Git 提交

- 提交标题使用 `[标签] 简短摘要`，标签用小写，方括号后留一个空格。例如 `[docs] Clarify backup instructions`。
- 按提交的主要目的选择标签。标签类型参考 [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/) 和基于 Angular 约定的 [commitlint 类型列表](https://commitlint.js.org/reference/rules.html#type-enum)。

| 标签 | 用途 |
| --- | --- |
| `[build]` | 构建配置、依赖或打包流程 |
| `[chore]` | 其他日常维护，如更新版本号 |
| `[ci]` | 持续集成和自动部署工作流 |
| `[docs]` | 文档和说明 |
| `[feat]` | 新增或扩展功能 |
| `[fix]` | 修复缺陷 |
| `[perf]` | 提升性能或降低资源占用 |
| `[refactor]` | 调整内部实现并保持现有行为 |
| `[revert]` | 撤回已有提交 |
| `[style]` | 代码格式、缩进或空白调整 |
| `[test]` | 新增或调整测试 |

## UI/UX
- 以 `DESIGN.md` 为具体设计规范，保留已确认的设计。
- 按可见边缘对齐；共享控件放在共同作用范围；二选一使用单击切换，不用下拉菜单增加步骤。说明放在相关内容附近，并提供实际信息。
- 文案参考成熟产品的中英文表达，删除防御性标签和重复说明；保留影响数据理解的依据。布局紧凑，宽窄窗口合理重排。
- 发现问题时检查并修复全局同类问题。关注加载、切页和交互性能。
- 在真实窗口检查中英文、深浅色及宽窄布局。
