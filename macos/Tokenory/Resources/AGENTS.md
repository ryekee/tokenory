# macos/Tokenory/Resources/
> L2 | Parent: ../../../AGENTS.md

CodexBar-LICENSE.txt 保留内置采集组件的 MIT 许可。版本和第三方声明由构建脚本从验证后的归档复制。Localizable.xcstrings 提供订阅、登录、订阅排序、零点估算、推断重置边界和每 1% 同期用量的中英文文案。Assets.xcassets/Line-gauge 与 Motion-Line-gauge 为菜单的 HUD 开关提供 Kubai 仪表图标和按下动效。

RecapPortraits.xcassets: 八张按年度类型 ID 命名的物理学家插画。爱因斯坦参考 Shake Head 的 EinsteinCard，统一为 Tokenory 终章的炭黑与暖橙色。
RecapChronicles: 中英双语年度精选，按 YYYY.MM.DD 排序。每条保留官方来源和 model 或 agent 类型，工具使用不等于使用某项新功能。
Assets.xcassets/MobilePreview.imageset: 侧栏弹窗与设置下载页共用 iOS 项目 docs/previews/iphone-dark.png 的缩小版。
Assets.xcassets/Duo-chart-donut 和 Motion-Duo-chart-donut 为订阅入口的双色圆环与按下动效。
Assets.xcassets/Motion-*: Kubai 功能控件按下后播放的本地帧条，由 script/generate_line_motion.mjs 和 script/generate_duo_motion.mjs 生成。
Localizable.xcstrings: 含第三方 URL 回调的目标协议确认标题和打开按钮。包含跨日回合的开始时间和按日平均速度说明。包括「回到今天」。 包含窄侧栏移动端短标题、移动端用量、小组件介绍、隔空投送、扫码、复制和按版本隐藏的中英文文案。含旧版退出、数据占用、导入导出、价格、iCloud 和安装异常的中英文操作指引。手工维护中英文 UI 文案，包括对话搜索与复制会话 ID、费率刷新与重估预览的独立错误提示、部分采集状态、明细有效单价、子代理支持范围、计数依据和桌面洞察文案。洞察说明区分选区日均决定的月度总额和按历史分布绘制的预测柱，下月预测说明数据截止日、两个时间段的权重、完整自然月的对比费用及计数不完整时的计算依据，并说明单日小时均值和截至所选末日的七天节律。
Fonts/: 统计界面从 App 内加载 Maple Mono NF CN SemiBold，HUD 启动时注册 Saira Extra Condensed SemiBold。两款字体附原始 SIL Open Font License。
Kubai-Icons-LICENSE.txt: Duo Tone 功能图标的 Kubai MIT 许可证。
Kubai-Icons-Skill-LICENSE.txt: 本次 Kubai Line 移动下载、菜单与工具栏图标、下月预测的望远镜与三枚速度页 Kubai 双色图标使用的原始授权。
LobeHub-Icons-LICENSE.txt: 图标生成器复制的 LobeHub 许可证。
UpdateNotice.json: 0.6.0 的版本、构建号和订阅额度、消耗提醒、菜单栏与总览的中英文条目。每项对应独立的 Duo 静态图及 Motion-Duo 动效条。
Assets.xcassets/: 四组 HUD*Stall.dataset 保存各主题的停滞提醒采样。HUDGlassTick.dataset 提供液态玻璃轻触音效。生成的品牌素材、单色模板、双色功能图标、应用图标、同源的 MenuBarIcon 与 MenuBarIconTemplate，以及与 WorkspaceStyle.selection 同步的原生深浅蓝色强调色。HUDDrumClick.dataset、HUDRamsFlap.dataset 和 HUDNixieRelay.dataset 分别包含 44.1 kHz 单声道的低频加强滚轮声、翻页声和继电器声。
AppIcon.icon/: Icon Composer 应用图标源。


ProviderCatalog.json: 生成的供应商名称、图标标识和订阅属性。

[PROTOCOL]: Update this header on change, then check AGENTS.md
