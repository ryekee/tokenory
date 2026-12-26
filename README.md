<h1 align="center">
  <img src="assets/brand/app-icon.png" width="72" alt=""><br>
  Tokenory
</h1>

<p align="center">
  在 Mac 菜单栏查看 Codex、Claude Code 等工具的 Token 用量、估算费用和生成速度。<br>
  Apple 芯片 · macOS 15+ · 简体中文 / English
</p>

<p align="center">
  <strong><a href="https://github.com/ryekee/tokenory/releases/latest">下载 Mac 版</a></strong> ·
  <a href="https://tokenory.ryek.ee/zh-hans/">试玩桌面仪表</a> ·
  <a href="guide/README.md">使用指南</a>
</p>

<p align="center">
  <img src="guide/images/menu-and-hud.png" width="770" alt="Tokenory 菜单栏同时显示 Codex 和 Claude Code 的用量与实时速度，右侧是机械表盘、拉姆斯和辉光三款桌面仪表">
</p>

打开 DMG，把 Tokenory 拖到「应用程序」并启动。点菜单栏图标查看今日用量。

无需注册，账本默认保存在本机。可用 [iCloud](guide/data.md) 汇总多台 Mac 的用量，在 [iPhone 或 iPad](https://apps.apple.com/app/id6838636706) 上查看。

## 这段对话今天花了多少钱？

在「对话」里打开会话，看「今日」一行。下图的会话跨了两天，合计 0.96 美元。今天的 **2 次请求** 用了 **24.47 万 Tokens**，约 **0.46 美元**。

按 API 费率估算，扣费以服务商账单为准。

<p align="center">
  <img src="guide/images/conversation.png" width="770" alt="对话顶部显示两天合计 0.96 美元，下方按天列出请求数、Tokens、估算费用和平均速度">
</p>

## 支持的客户端

支持 [43 个工具](guide/clients.md)，包括 Codex、Claude Code、Antigravity、Gemini CLI 和 OpenCode。Cursor、Trae 和 Warp 需先[同步本机缓存](guide/clients.md#同步缓存)。

[计价说明](guide/metrics.md) · [用量缺失](guide/clients.md#缺少用量时) · [源码构建](guide/development.md) · [MIT 许可](LICENSE)

感谢 [missuo/tokens](https://github.com/missuo/tokens) 提供日志发现与解析能力。
