# 支持的客户端

[返回首页](../README.md) · [使用指南](README.md) · [缺少用量时](#缺少用量时)

Tokenory 能发现以下 43 个工具的用量来源。多数工具可直接读取本机日志或数据库。Cursor、Trae 和 Warp 需要[先同步缓存](#同步缓存)。

| | | | |
| --- | --- | --- | --- |
| Amp | Antigravity | Antigravity CLI | Claude Code |
| Cline | CodeBuddy | Codebuff | Codex CLI |
| Command Code | Copilot | Crush | Cursor |
| Devin CLI | Devin Desktop | Droid | Fx |
| Gemini CLI | Goose | Grok Build | Hermes Agent |
| Jcode | Junie | Kilo | Kilo CLI |
| Kimi | Kiro | MiMo Code | Mux |
| OpenClaw | OpenCode | OpenCodeReview | Orca |
| Pi | Qwen | Reasonix | Roo Code |
| Paseo | Trae | TRAE CLI | Warp |
| WorkBuddy | ZCode | Zed Agent | |

## 同步缓存

安装 [tokens CLI](https://github.com/missuo/tokens)，只运行所用工具对应的命令。先登录，再同步。

| 工具 | 首次登录 | 同步到本机 |
| --- | --- | --- |
| Cursor | `tokens cursor login` | `tokens cursor sync --json` |
| Trae | `tokens trae login` | `tokens trae sync` |
| Warp | `tokens warp login` | `tokens warp sync` |

**TRAE CLI** 直接读取 `~/.trae/cli`，使用自定义目录时可在采集设置中添加路径。

**Antigravity** 正式版、Insiders 和 CLI 可直接读取本机 SQLite。旧版 IDE 可在客户端运行时执行 `tokens antigravity sync`，让 Tokenory 读取生成的缓存。

## 缺少用量时

1. 打开「设置 → 采集与来源」，展开对应工具。
2. 核对发现的文件、记录数和读取问题。需要定位文件时展开「技术详情」。
3. 如果日志保存在其他位置，给支持自定义目录的工具添加路径。保存时会自动合并同一工具的重复路径。
4. 点统计窗口左下角的采集状态，重新扫描。

默认每轮扫描结束 60 秒后再次扫描。在「设置 → 采集与来源」可选 30、60 或 120 秒。重复扫描不会重复累加。

## 哪些对话能显示「进行中」

Codex、Claude Code、Antigravity、Antigravity CLI、Cline、Devin CLI、Gemini CLI、Kilo CLI、Kimi CLI、MiMo Code、OpenCode、OpenClaw、Pi 和 Qwen CLI 支持显示进行中的会话。

工具需要及时写入可识别的会话和回合状态。只在结束时写入记录的对话会直接进入历史。仅提供账号或每日汇总的来源，可在「明细」查看。

- Codex 会继续检查闲置后恢复的会话。更新、中断或上下文压缩后自动续跑的任务，能确认归属时沿用原对话，不增加用户回合数。
- Claude Code 的任务通知要等主对话实际发起请求后才显示。MiMo Code 导入的旧消息和后台整理不会触发「进行中」。
- Cline 可能把用量写回请求开始时的记录。缺少可靠结束时间时，可以看到用量和费用，速度显示「—」。

## 特殊来源如何统计

| 工具 | 处理方式 |
| --- | --- |
| Codex CLI | 读取 `.jsonl` 和 `.jsonl.zst` 历史会话。同一会话的文本和压缩副本只计一次。 |
| Copilot | 读取 SDK 日志，包括 VS Code Agent 模式。已有桌面库或 OTEL 用量的会话沿用原来源。补回轮转日志后重新扫描。可添加 Copilot 主目录或其中的 `session-state`。 |
| Devin | CLI 与 Desktop 记录重叠时优先使用 CLI 的有效用量。重扫会移除已核实的本机重复记录，保留导入记录。 |
| Hermes Agent | 根据助手消息的时间，将会话总量近似分配到每天。 |
| Kiro | 同时检查会话的配套消息文件。 |
| Pi | 用日志条目标识和时间区分请求。同一响应 ID 下的不同请求分别计数，派生会话中的副本只计一次。 |
| Paseo、Orca | Paseo 的用量归入 Claude 或 Codex，Orca 归入 MiMo Code。两者均不重复计入总量。 |
