# macos/Tokenory/Services/
> L2 | Parent: ../../../AGENTS.md

独立统计进程用 navigate 和 navigationResult 传递本地请求 ID、目标与结果。回调 URL 只由主进程处理。

DashboardConnection.swift 通过标准输入继承双向 Unix 套接字。控制消息和 worker 帧按发送顺序分行传输。DashboardInbox 在窗口启动期间暂存控制消息，主线程按接收顺序处理，解码和创建视图时不持锁。EngineClient 仅将受支持的统计查询和手动扫描交给主进程已有的 worker，按请求 ID 返回原始字节，并向子进程转发事件。HUDController 在独立统计实验中区分短暂经过与有意停留。

DeviceCloudSync.swift 按授权与账本版本批量更新年度资产，去掉子代理名称，复用未变化的历史文件，单机撤回时删除全部关联资产。
UserFacingError.swift: 将本地文件、采集、导入导出和用量读取失败转换为对应操作指引。
EngineClient.swift: 启动 worker 时补齐 MallocSpaceEfficient 并保留显式环境配置。普通回复按请求 ID 分派并直接解码目标类型，完成时取消超时任务。按顺序读取退出诊断，启动超时仅停止未就绪的 worker。保留请求操作名，隔离底层错误。区分账本占用与其他退出原因，按需探测写入锁。Rust worker 生命周期、IPC 请求和事件。使用选中的完整记录请求有效单价。按请求 ID 拼接有序快照分块，校验结束计数，在取消、超时或 worker 结束时释放请求。超时将操作名和请求 ID 写入 macOS 统一日志的 `ee.ryek.tokenory / EngineIPC`，不记录请求数据。
DeviceCloudSync.swift: CloudFailure 区分账号限制、断网、配额与校验错误。私有 CloudKit 设备汇总、发布顺序、远端资产校验缓存。停传阻止新上传，确认前等待已提交的上传结束。明确区分新删除与核实上次删除；持久保留远端撤销状态。
DeviceCloudErrors.xcstrings: 依照应用所选中英文显示同步与账号错误。
LoginItemService.swift: 系统登录启动状态与操作。
UpdateOutcome.swift: 首次迁移时读取 Sparkle 启动历史，后续记录最高构建和待安装目标。更新失败可重试，取消不提示。
UpdateChecker.swift: 预览时跳过真实安装记录的读取与消费。Sparkle 更新检查、计划及按应用语言选择更新清单。菜单栏仅在空闲时发起静默检查，发现新版后进入原生更新流程。跳过版本清除提示，检查结束后可重试。
SpeedHUDState.swift: 按最后活动计算等待阈值和提示去重。汇总未过期的根对话速度，计算可暂停的三秒冷却以及双表的可见外壳间距。
HUDController.swift: 仅调度最近的等待阈值，警示不影响时速表显隐。液态玻璃组合时将时速表嵌入里程表面板，支持展开、收回和拆分。双表按 Tokens 和费用中较宽的读数预留宽度，辉光共用最大管位数，切换指标保持位置与尺寸。切换主题时原位更换双表，两个非激活面板共用运动与停靠逻辑，组合时由里程表驱动位置，跟随鼠标所在屏幕，关闭跟随后固定当前可见屏幕。浮动面板留在桌面空间，避让菜单栏和 Dock。开启自动隐藏后，30 秒无新用量时隐藏里程表，新用量唤醒。右键菜单展开期间暂停里程表自动隐藏与时速表冷却。隐藏时释放视图与音效。运动帧在主 RunLoop 直接更新。
HUDLayout.swift: 根据屏幕和 Dock 位置计算停靠区域，仅在需要估算 Dock 尺寸时读取图标数量。偏好和图标数到期时分别失效一次，Dock 收回后不重复刷新图标数。
HUDAnimator.swift: 首次、跨日与指标变化静默落位；小步进采用进位缓动，大跨度使用限转滚动；新读数保留当前位置、速度与时钟，实际数字齿位驱动音效。
HUDUsageSound.swift: 九档新增量对应 1 至 23 次脉冲，拉姆斯减速收尾，辉光成对触发，速度或回报间隔控制疏密。复用主题 PCM 生成不足 600 毫秒的一次性音效。
HUDSound.swift: 在串行队列管理音频设备和播放器，同类音效只保留最近的待播请求。传动声与翻片、继电器分轨，设置试听同时呈现两层声音。停滞警报使用独立播放器和错误状态，沿用共用音量。本地 PCM 机械点击声、音量和静音。运动与试听使用独立的 AVAudioPlayer，机械滚轮声 35 毫秒，拉姆斯翻页声 78 毫秒，辉光继电器声 52 毫秒，液态玻璃轻触声 44 毫秒。液态玻璃按可见读数逐步触发，机械表盘按滚动齿位触发，两者最短触发间隔均为 40 毫秒。若输出未能启动，丢弃对应播放器；滚动在下一秒有新齿位时重试。

[PROTOCOL]: Update this header on change, then check AGENTS.md
