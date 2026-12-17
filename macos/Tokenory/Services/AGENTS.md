# macos/Tokenory/Services/
> L2 | Parent: ../../../AGENTS.md

UserFacingError.swift: 将本地文件、采集、导入导出和用量读取失败转换为对应操作指引。
EngineClient.swift: 按顺序读取退出诊断，启动超时仅停止未就绪的 worker。保留请求操作名，隔离底层错误。区分账本占用与其他退出原因，按需探测写入锁。Rust worker 生命周期、IPC 请求和事件。使用选中的完整记录请求有效单价。按请求 ID 拼接有序快照分块，校验结束计数，在取消、超时或 worker 结束时释放请求。超时将操作名和请求 ID 写入 macOS 统一日志的 `ee.ryek.tokenory / EngineIPC`，不记录请求数据。
DeviceCloudSync.swift: CloudFailure 区分账号限制、断网、配额与校验错误。私有 CloudKit 设备汇总、发布顺序、远端资产校验缓存。停传阻止新上传，确认前等待已提交的上传结束。明确区分新删除与核实上次删除；持久保留远端撤销状态。
DeviceCloudErrors.xcstrings: 依照应用所选中英文显示同步与账号错误。
LoginItemService.swift: 系统登录启动状态与操作。
UpdateChecker.swift: Sparkle 更新检查、计划及按应用语言选择更新清单。菜单栏仅在空闲时发起静默检查，发现新版后进入原生更新流程。跳过版本清除提示，检查结束后可重试。
SpeedHUDState.swift: 汇总未过期的根对话速度，计算可暂停的三秒冷却以及双表的可见外壳间距。
HUDController.swift: 液态玻璃组合时将时速表嵌入里程表面板，支持展开、收回和拆分。双表按 Tokens 和费用中较宽的读数预留宽度，辉光共用最大管位数，切换指标保持位置与尺寸。切换主题时原位更换双表，两个非激活面板共用运动与停靠逻辑，组合时由里程表驱动位置，跟随鼠标所在屏幕，关闭跟随后固定当前可见屏幕。浮动面板留在桌面空间，避让菜单栏和 Dock。开启自动隐藏后，30 秒无新用量时隐藏里程表，新用量唤醒。右键菜单展开期间暂停里程表自动隐藏与时速表冷却。隐藏时释放视图与音效。运动帧在主 RunLoop 直接更新。
HUDLayout.swift: 根据屏幕和 Dock 位置计算停靠区域，仅在需要估算 Dock 尺寸时读取图标数量。偏好和图标数到期时分别失效一次，Dock 收回后不重复刷新图标数。
HUDAnimator.swift: 首次、跨日与指标变化静默落位；小步进采用进位缓动，大跨度使用限转滚动；新读数保留当前位置、速度与时钟，实际数字齿位驱动音效。
HUDSound.swift: 本地 PCM 机械点击声、音量和静音。运动与试听使用独立的 AVAudioPlayer，机械滚轮声 35 毫秒，拉姆斯翻页声 78 毫秒，辉光继电器声 52 毫秒，液态玻璃轻触声 44 毫秒。液态玻璃按可见读数逐步触发，机械表盘按滚动齿位触发，两者最短触发间隔均为 40 毫秒。若输出未能启动，丢弃对应播放器；滚动在下一秒有新齿位时重试。

[PROTOCOL]: Update this header on change, then check AGENTS.md
