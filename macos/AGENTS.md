# macos/
> L2 | Parent: ../AGENTS.md

project.yml: XcodeGen 源配置；代理文档不进入应用资源。
Tokenory/: AppKit 应用、状态、服务与资源。App/TokenoryApp.swift 管理 NSApplication、主菜单和独立窗口。App/AppAppearance.swift 统一管理应用外观，所有窗口跟随同一偏好。
Tokenory/App/LaunchCoordinator.swift: 按同一账本、运行中应用签名与构建号选择保留的应用，唤回窗口或请求旧版退出。
Tokenory/Views/UpdateNotice.swift: 更新结果使用不激活应用的独立面板，不联动打开主窗口，未完成时提供重试和手动下载。
Tokenory/App/TokenoryApp.swift: 隐藏菜单栏图标后，手动启动或重新打开应用可唤回主窗口。从 HUD 右键菜单直接打开设置的 HUD 分区。从菜单栏打开所选本机对话，接收跨日、时区变更和唤醒通知，在主线程触发用量刷新。统计窗口默认 1034 × 907 pt，使用隐藏标题的原生工具栏。关闭统计时保留窗口和视图状态；打开时恢复已有窗口。
Tokenory/Support/Localization.swift: 复用语言资源包和系统日期格式，跟随所选语言及当前时区。
TokenoryTests/: XCTest 原生测试。
Tokenory.xcodeproj/: XcodeGen 生成项目，不直接编辑。

[PROTOCOL]: Update this header on change, then check AGENTS.md
