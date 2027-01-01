# macos/
> L2 | Parent: ../AGENTS.md

订阅额度：project.yml 在构建阶段嵌入固定版本的 CodexBarCLI 与资源包。App/TokenoryApp.swift 在主进程把订阅导航定位到现有总览或设置，管理登录确认和通知。DashboardProcess.swift 将独立统计进程的打开请求交回主进程，启用订阅时交回统计窗口。

project.yml: XcodeGen 源配置。LSEnvironment 在 AppKit 启动前启用紧凑内存分配。代理文档不进入应用资源。
Tokenory/: AppKit 应用、状态、服务与资源。App/TokenoryApp.swift 管理 NSApplication、主菜单和独立窗口。App/AppAppearance.swift 统一管理应用外观，所有窗口跟随同一偏好。
Tokenory/App/TokenoryLink.swift: 与移动端共用导航协议和回调约束。TokenoryApp.swift 在启动交接后处理外部 URL，只在目标窗口确认就绪后返回成功，第三方回调在可滚动的非模态窗口中逐次确认完整目标地址。已有应用级模态窗口时不再弹出确认。
Tokenory/App/LaunchCoordinator.swift: 按同一账本、运行中应用签名与构建号选择保留的应用，唤回窗口或请求旧版退出。
Tokenory/Views/UpdateNotice.swift: 更新结果使用不激活应用的独立面板，不联动打开主窗口，未完成时提供重试和手动下载。
Tokenory/App/TokenoryApp.swift: 隐藏菜单栏图标后，手动启动或重新打开应用可唤回主窗口。从 HUD 右键菜单直接打开设置的 HUD 分区。从菜单栏打开所选本机对话，接收跨日、时区变更和唤醒通知，在主线程触发用量刷新。统计窗口默认 1034 × 907 pt，使用隐藏标题的原生工具栏。默认关窗后保留窗口和视图。确认重开时先请求激活，恢复窗口后提交首帧，悬停和单击不触发。独立统计实验在 AppKit 初始化时接收命令，先恢复导航与首屏，再响应已到达的开窗请求。统计进程退出后再次双击会创建新窗口。
Tokenory/Support/Localization.swift: 复用语言资源包和系统日期格式，跟随所选语言及当前时区。
TokenoryTests/: XCTest 原生测试。
Tokenory.xcodeproj/: XcodeGen 生成项目，不直接编辑。

[PROTOCOL]: Update this header on change, then check AGENTS.md
