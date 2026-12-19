# Tokenory - 本地 AI 用量和等价费用账本
Swift 6 + AppKit + Rust + SQLite + Sparkle 2.10.1

## 模块地图
- 启动交接：`macos/Tokenory/App/LaunchCoordinator.swift` 按签名、账本与构建号选择保留的应用，旧版只请求正常退出。Rust 的 `writer.lock` 负责最终互斥，worker 和 restore 占用冲突返回 75，`UsageStore` 等待账本释放后重新连接。
- `macos/Tokenory/`：原生菜单栏和统计窗口。通过 IPC 调用 Rust worker。超时记录在 macOS 统一日志的 `ee.ryek.tokenory / EngineIPC`。后台读取保留可用读数和内部诊断，整页不可用时居中显示恢复操作，局部错误用小型警告图标、简短指引和对应操作，保留已有读数。UserFacingError 和 CloudFailure 将技术诊断转换为中英文提示。全年活动日历和回合统计在后台整理，记录按账本版本分页并显示归档时区的时分，明细默认展示本条记录的有效单价，复制 JSON 时才读取完整价格快照。设置按通用、HUD、采集与来源、价格、数据与同步、在手机上查看六个分区取数，内容区直接展示设置卡片。「在手机上查看」常驻设置，内嵌下载面板和同步设置入口，不受侧栏入口隐藏状态影响。统计窗口侧栏常驻，边界可拖动调宽，主窗口与设置使用原生统一工具栏和延伸至顶边的分栏材质，页面筛选悬浮在左上角，总览可按名称查看单台 Mac 或所有设备的合计，明细另设圆形气泡对话筛选，右上角「回到今天」保留跨度和筛选，左下角采集状态负责手动扫描，扫描时旋转圆形箭头。侧栏底部点「在手机上查看」打开 MobileDownload.swift 的双栏预览，用 Kubai Line 按钮隔空投送、扫码和复制下载链接，投送时保留弹窗。悬停时显示关闭按钮，关闭入口后按桌面版本号隐藏。主窗口关闭后隐藏，双击里程表立即唤回窗口。总览按所选设备和日期显示十项用量洞察，另在同一网格的「工时」小卡中展示本机累计工时和各工具时长。月度费用按选区日均折算 30 天，最近 12 周的费用分布只影响虚线柱的高度，「下月预测」用虚线面积图显示每日预计 Tokens，紧随其后，用最近 7 至 28 个已结束的日期估算下个自然月的等价费用和 Tokens，金额为主读数，Tokens 下方对比最近一个完整自然月的费用。周节律取截止日及前 6 天，单日请求体量优先按小时展示。各小卡等高，切换日期时保留洞察在视口中的位置。首次慢加载沿用总览指标和图表布局。明细翻页的左右箭头及筛选右侧的对话按钮保持原位，速度空图与成图等高。搜索与排序按钮按界面语言定宽，Fast 回合的闪电紧跟标题。菜单栏顶部只标「速度」，进行中每行保留 tok/s。弹窗随会话增减调节高度，超出屏幕时滚动读数区域。工具用量按占比横向排列，普通数值刷新时底部操作位置固定，扫描和检查更新时用实心蓝底白色图标，内联检查发现新版后再点一次进入 Sparkle 更新流程。菜单栏和侧栏优先提示部分采集。菜单栏有读数时点击警告，在底部操作区查看指引。无读数时直接显示恢复操作。保存时按工具去重采集位置。导入与重估检测到预览已变时自动重读，写入前再次确认。已有报告的刷新错误和设置错误在侧栏打开。工时按工具、模型、供应商和报告时区预载每日累计量，日期切换复用本地日汇总。支持原位日期检查、固定图表读数及工具下的模型聚合。历史导入由 worker 识别格式，保存与重估在原有卡片内反馈。
- 菜单栏和侧栏「对话」共用本机 14 种工具的「进行中」。菜单栏按当前回合开始时间从早到晚排列，读数更新时保持行序。`cli/tokenory/src/conversations.rs` 按工具和会话 ID 汇总本机有效账本并展开 Codex 回合。`conversations/live.rs` 结合各工具的主回合状态、用量和回报时间计算实时读数，Codex、Claude Code 和 Antigravity App / CLI 将活跃子代理的速度合入根对话，包含按系统消息唤醒的 Antigravity Swarm 成员，重试或自动续跑按来源信号恢复到原会话。`conversations/sessions.rs` 提供其他工具的用量记录与已完成回合的测速样本。侧栏「明细」保留逐笔记录、独立分页和对话筛选。
- `macos/TokenoryTests/`：原生状态、展示和协议测试。
- `cli/tokenory/`：本地账本、采集、导入、计价和 IPC。全量扫描在写入成功后复用未变化的来源，关联来源共同去重。已跟踪的 Codex JSONL 在会话闲置后继续检查文件变化。SQLite 实时监听跳过共享内存通知，手动扫描可在增量采集结束后执行。子代理查询在 `src/codex_subagents`、`src/antigravity_subagents.rs` 和 `src/claude_subagents.rs`；data 保存离线全量目录。
- 手机洞察同步：设备快照按北京时间和工具传输已完成回合的 Agent 工时，也传输按历史费率计算的缓存净节省及已计价的缓存 token 数。旧版快照可省略这些字段。
- 多 Mac 同步：`cli/tokenory/src/device_snapshot.rs` 导出有效账本的用量及子代理汇总。原生代码位于 `macos/Tokenory/`，其中 `Models/DeviceUsageSnapshot.swift` 按设备计算总览与活动图，`Services/DeviceCloudSync.swift` 管理私有库的设备授权、快照替换和撤回，`Stores/DeviceSyncStore.swift` 对接本机 worker、云端和界面。
- `cli/tokens-core/`：上游日志解析及价格数据适配。Codex 补计上下文压缩用量，采集 `.jsonl.zst` 历史归档并与文本副本去重。Pi 按日志条目及时间区分独立请求。Devin CLI 按会话内请求去重并标出已覆盖的 Desktop 事件，Antigravity App、Insiders 与 CLI 直读本地 SQLite 并与旧缓存去重。Copilot 合并 SDK 日志与既有来源，Hermes 按助手消息时间分配累计用量，TRAE CLI 直接读取独立的本机日志。
- `macos/Tokenory/Views/IconMotion.swift`：按下功能图标播放 Kubai 单色或双色动效，隐藏后停止。CopyAction.swift 负责复制链接与会话 ID 的双页和对勾互变。
- `assets/line/`：移动端下载入口、菜单栏弹窗和 Liquid Glass 工具栏使用 Kubai 单色轮廓图标，模板跟随控件前景色。
- `assets/duotone/`：与移动端共用图形的 Kubai 双色功能图标，由 `script/generate_duotone_icons.mjs` 生成桌面主题的明暗素材。
- `assets/brand/`：产品图标和原生品牌资源的生成源；providers 为生成的全量供应商品牌源。
- `script/`：构建、资源生成、签名和发布入口。`sync_pricing.py` 由 `.github/workflows/pricing.yml` 定时执行，独立维护两份在线费率表。
- `macos/Tokenory/Services/UpdateOutcome.swift` 记录 Sparkle 安装交接并识别跨启动结果。`Views/UpdateNotice.swift` 显示图文更新通告、停滞在旧版本时的恢复入口及设置内回看。内容来自 `Resources/UpdateNotice.json`。
- `DESIGN.md`：UI/UX 设计规范与验收清单。
- `site/`：双语官网、交互式 HUD 演示和正式发布记录。
- `local-data/design-assets/`：本地设计原型、草图和审阅记录。
- `local-data/dev-assets/`：本地开发笔记、决策、验收记录和工具配置副本。编译结果存放在忽略的 `.build/` 和 Cargo `target/`。
- `codex/upstream-sync`：本地分支，跟踪 `upstream/main`。审阅 `cli/tokens-core/` 的增量，测试通过后合入。
- 原生 HUD：机械表盘、拉姆斯、辉光与液态玻璃共用主题偏好、手势和停靠。GlassHUDView 复用菜单栏材质，组合双表时共用一个窗口。拉姆斯使用 RamsFlapView、RamsDialView 和 RamsHardware，翻片落下时播放独立音效。HUDUsageSound 按九档新增 Tokens 和连续变化的速度生成拉姆斯棘轮声与辉光电脉冲，复用现有采集，无额外轮询。辉光双表共用 NixieTubeView 与 NixieHardware，NixieReadoutView 和 NixieSpeedView 分别展示当日读数与实时速度。`Views/MechanicalHUDView.swift` 提供标准和紧凑里程表，`Views/MechanicalSpeedView.swift` 显示整数总吞吐量和 18 段灯带，时速表按根对话最后活动计算黄灯和红灯，HUDSound 独立播放四款主题停滞提示音。`Views/SpeedHUDDetails.swift` 单击展开对话与子代理，`Services/SpeedHUDState.swift` 计算速度、冷却及相对位置。菜单栏与时速表复用 ConversationStore，单独显示时速表使用 speedOnly 轻量读取。`Services/HUDController.swift` 负责成组或独立停靠；处理闲置自动隐藏、用量唤醒和屏幕跟随或固定。`Views/HUDContextMenu.swift` 提供双表共用的原生右键菜单，展开期间暂停里程表自动隐藏与时速表冷却。滚轮或试听音效播放失败时，后续播放可重试。界面和交互约定见 `DESIGN.md`。

## 入口和约束
- 每次桌面发版按 [RELEASE.md](RELEASE.md) 准备应用内双语图文通告、逐项 Kubai 悬停动效及对外短说明。运行 `script/check_update_notice.py`，核对升级、重试、取消和新安装行为。用户要亲自验证升级时，保留本机旧版及其偏好，不代为检查或升级。
- `macos/project.yml`：XcodeGen 项目源。不要手改生成的 Xcode 项目。
- `cli/Cargo.toml`：Rust workspace。
- 用户说「把最新的 build 开起来」时，运行 `./script/build_and_run.sh`。默认构建 Release，在临时目录完成 Developer ID 签名、严格验签及 CloudKit Production 权限核对。验证通过后退出旧版和本项目的 QA 实例，打开 `.build/trials/latest/Tokenory.app`。确认新窗口可见后，再将本项目的临时 QA 应用移到废纸篓。
- 新建可丢弃的 QA 应用副本放在 `.build/qa-instances/`，使用 `ee.ryek.tokenory.qa.<name>` 标识。签名试用包放在 `.build/trials/`，账本和测试报告单独存放。
- `script/generate_icons.py`：从同一份计数器 SVG 生成色彩和单色菜单栏图标。通用设置可切换或隐藏图标。
- `script/generate_brand_icons.py`：由 `assets/brand/` 下的字形和供应商品牌素材生成原生资源。
- `cargo test --manifest-path cli/Cargo.toml -p tokenory`：账本测试。
- `xcodebuild test -project macos/Tokenory.xcodeproj -scheme Tokenory -derivedDataPath .build/xcode -destination 'platform=macOS'`：原生测试。改过 worker 或 IPC 时，先用 `cargo build --manifest-path cli/Cargo.toml -p tokenory` 重建 Debug helper。做 Release 对照时加 `--release`。Xcode 会把相应配置下已有的二进制复制进应用包。
- 新记录按系统时区归档，已有归档日期及导入日期保留。多 Mac 汇总沿用共同交换时区。
- 价格更新自动回填待计价记录并备份；已有金额重估先预览并备份。
- 源成本、标准费率估算和订阅扣费保持独立。
- 修改模块时更新文件契约、模块地图和对应使用说明。

## 桌面交互性能目标

所有桌面功能共用以下目标。设计新功能时，先确定用户做哪个动作、何时看到结果，以及该功能何时可以停止工作。

- **输入及时得到反馈。** 滚动跟手，点击、展开和开窗后尽快显示可交互内容。扫描、聚合、排序和大对象解析放在交互路径之外。动效可打断，并遵循「减少动态效果」。
- **工作量跟随实际需求。** 滚动一屏、移动指针或切换一个选中项，只更新受影响的内容。同一张卡片滚出再滚回，复用当前设备、筛选和账本版本的结果。HUD 和菜单栏的高频读取只取实际显示的字段。
- **空闲时让出资源。** 离页、隐藏或最小化后暂停页面专用查询，继续独立提供菜单栏和 HUD 读数。复用窗口和缓存时，同时核对交互耗时、稳定内存和空闲 CPU。

下表列出当前功能的验收样例。未来功能按同样目标选择有代表性的操作和数据量。

| 交互 | 验收时观察的行为 |
| --- | --- |
| 总览滚动、悬停 | 全年日历按周用 Core Graphics 绘制，365 个日期仍能逐日点击、键盘导航和用读屏访问。图表悬停复用已有数据点和路径，只更新命中区域。停留达到展示延迟才构建提示内容。静止读数用普通文本，数值变化时才启动动效，并遵循「减少动态效果」。 |
| 明细翻页、展开 | 筛选和账本修订相同时，翻页只取 `detailPage`，复用合计与设备汇总。修订变化时重取完整报告。行使用稳定身份和固定列布局，日期、时分按当前页、语言和时区复用。点击一行只更新所选详情。通过 `recordPricing` 读取该记录的有效单价，复用最近一次解析的快照。仅在用户复制时请求 `priceSnapshot` 并在后台排版 JSON。 |
| 速度页与新增统计卡 | 全范围聚合、搜索和排序移出主线程。回到主线程发布前，核对当前设备、筛选和数据版本，丢弃过期结果。选中回合和翻页复用已有排序。离页、隐藏或最小化后暂停该页专用查询。离开期间有更新，回来只补查一次。菜单栏和 HUD 的当日读数独立刷新。 |
| 设置 | 按当前分区取数。打开通用（含关于）或 HUD 时，账本管理请求应为 **0**。进入价格页才请求展示所需的费率字段，后台解析和分组。输入搜索词时复用排好的模型选项。 |
| HUD 唤回主窗口 | 红色关闭按钮和 `⌘W` 隐藏并保留同一窗口、滚动位置和选中详情。双击里程表立即打开主窗口，连续点击时速表只展开和收起明细。分别验证首次开窗、隐藏后恢复和最小化恢复。 |

**如何验收改动。** 选择新功能自身及受它影响的既有操作。在同一台 Mac 用 Release 构建、同一份隔离账本、相同窗口尺寸和操作顺序，交替运行改动前后版本。保留各轮数据和中位数。功能测试核对交互语义，真实窗口测量从输入到结果可见的耗时与滚动停顿。页面变长时，先对比相同滚动距离，再滚过整页检查新增内容的成本。

- **滚动和点击**：可沿用 365 天、8 个工具、24 个模型的总览，或单页 200 行明细。检查中文深色宽窗和英文浅色窄窗。原对照按 60 Hz 上下往返两次，记录 240 个显示回调间隔的 P95、最长值和超过 25 ms 的次数，同时记录 CPU 用时和峰值内存。点击从输入计到详情可见，单独记录单价显示和复制快照的耗时。
- **查询和窗口**：用 2 万条记录翻 50 行一页，或用 1.2 万个回合切换选中项。分别记录 IPC 次数、查询耗时和窗口更新时间。里程表从第二次松开鼠标计到窗口可见。右键菜单展开时验证里程表自动隐藏和时速表冷却都暂停，关闭后恢复。内存比较各进程首次开窗前与关闭稳定后的 `phys_footprint` 差值，同时记录空闲 CPU。
- **历史参照**：`e0404c0` 在 M2 Max 上，中文宽窗总览滚动的最长回调间隔从 161 ms 降到 50 ms，明细翻页查询从 593 ms 降到 46 ms，旧版三击设为「忽略」时 HUD 热开从 778 ms 降到 59 ms。这些数值对应上述测试负载。评估新改动时，以同机前后对照为准。若稳定出现更长停顿、额外查询或更高资源占用，定位并修正后再验收。

按改动选择专项用例。分页与离页扫描见 [UsageStoreTests.swift](macos/TokenoryTests/UsageStoreTests.swift)，速度排序见 [TurnAnalyticsTests.swift](macos/TokenoryTests/TurnAnalyticsTests.swift)，窗口复用与手势见 [HUDTests.swift](macos/TokenoryTests/HUDTests.swift)。总览卡片的按需加载和版本切换见 [InsightMarkRenderingTests.swift](macos/TokenoryTests/InsightMarkRenderingTests.swift)，隐藏窗口期间的远端日期切换见 [DeviceCloudSyncTests.swift](macos/TokenoryTests/DeviceCloudSyncTests.swift)。

## 实机同步测试

- 用户说「实机同步测试」「实机同步联调」或要用 iPhone 的 TestFlight／正式版核对 Mac 数据时，按以下步骤构建并验签测试包。默认使用 CloudKit Production。仅在明确指定 Development 环境时使用 `CloudDebug`。
- 运行 `./script/build_and_run.sh` 构建并打开 Production 签名包。需保留特定快照时，在 `.build/trials/` 使用单独目录保存副本。启动与发布共用 `script/sign_cloudkit_app.sh`，从内到外签名，再校验整个包及实际 CloudKit 权限。公证、上传和发布走单独授权的发布流程。
- 启动测试包后核对实际进程路径和 build。让该 Mac 采集一笔新用量，确认接收端同一台 Mac 的快照已更新。分别报告签名权限、Mac 端云端访问和 iPhone 回读证据。

## 计价维护

- **需要修改计价逻辑**：在 App 端修复对应逻辑，包括 Rust worker。模型归属、请求时间、token 类别或计费规则错误属于此类。
- **模型已正确识别，仅缺少费率**：默认分支每 6 小时核对 OpenAI、Anthropic、Google、xAI 和 Meta 的官方价格。模型 ID、价格和分档与 models.dev 对照通过后，自动更新 `updates`。规则不明时保留已发布条目，检查 [同步任务](https://github.com/ryekee/tokenory/actions/workflows/pricing.yml) 的 Review 日志。用 `python3 script/sync_pricing.py <updates 检出目录>` 本地预演，用 `python3 -m unittest discover -s script/tests -p 'test_*pricing*.py'` 验证。
- `updates/pricing.json` 兼容 0.2.10，长上下文从第 272001 个输入 token 起按整次请求计价。`updates/pricing-tiers.json` 单独分发各模型的起算点 `longContextFrom`（含该值）。两份表独立递增修订号，不能把同一个模型放入两份表。验收时用隔离账本检查旧版回填、新版切档两侧、缓存升级及已有金额不变。
- 人工补发兼容表时，先把最新 `updates/pricing.json` 同步到 `cli/tokenory/data/remote-pricing.json`，保留有效条目并递增 `revision`。用已发布的 worker 校验后通过 `script/publish_pricing.py --validator <worker>` 发布。不要从过期的本地副本直接发布。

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
