# 用 URL 打开 Tokenory

从快捷指令、Ground Control 或自己的应用打开 Tokenory。只需切换页面时，直接用第一列。需要接收结果时，使用第二列并添加回调参数。

| 直接打开 | 可带回调的地址 | 目标 |
| --- | --- | --- |
| `tokenory://` 或 `tokenory://open` | `tokenory://x-callback-url/open` | iPhone 和 iPad 保留当前界面，Mac 显示上次使用的统计页 |
| `tokenory://overview` | `tokenory://x-callback-url/overview` | 用量总览，保留已有筛选 |
| `tokenory://settings` | `tokenory://x-callback-url/settings` | iPhone 和 iPad 打开设置首页，Mac 显示设置窗口 |

这些链接仅切换页面。URL 不能执行扫描、导出、同步、删除或写入操作。回调不包含账本、设备、会话、费用或 Token 数据。

## 返回自己的应用

下面的示例打开设置。等设置首页可见后，Tokenory 会显示目标协议 `caller://` 和完整地址 `caller://done?state=123`。只有点「打开」才会跳转。点「取消」会留在设置页，也不会再调用 `x-cancel`。

```text
tokenory://x-callback-url/settings?x-source=Example&x-success=caller%3A%2F%2Fdone%3Fstate%3D123&x-error=caller%3A%2F%2Ffailed%3Fstate%3D123&x-cancel=caller%3A%2F%2Fcancel%3Fstate%3D123
```

把 `caller` 换成调用方注册的自定义 URL scheme。同一次请求的返回地址必须使用同一 scheme。每个地址都需要非空的 ASCII 主机名，可带简单路径和查询项。成功、错误、取消三类结果都需要用户确认。弹窗显示期间，新链接不会替换待确认的地址。

在 Mac 上，确认窗口可滚动查看和复制完整地址，菜单栏及用量表仍可用。关掉确认窗口等同于取消。若 Tokenory 正在等待另一个应用级对话框的答复，本次第三方回调会直接结束，关闭对话框后可重新打开链接。

`x-source`、`x-success`、`x-error`、`x-cancel` 都可以省略。`x-source` 仅作标签，不能证明调用方身份。用 `URLComponents` 和 `URLQueryItem` 把完整返回地址作为参数值传入。嵌套查询中的 `&` 和 `%` 需按层编码。返回地址会原样展示，避免在其中放入密钥或私人数据。

## Ground Control 自动返回

以下示例可以复制。对接时，将三处示例 UUID 换成本次请求在 Ground Control 登记的同一个 UUID。

```text
tokenory://x-callback-url/overview?x-source=Ground%20Control&x-success=gcontrol%3A%2F%2Fcallback%2Fsuccess%3Fid%3D83F43E26-7C4C-4795-93B4-1F62E8058CC1&x-error=gcontrol%3A%2F%2Fcallback%2Ferror%3Fid%3D83F43E26-7C4C-4795-93B4-1F62E8058CC1&x-cancel=gcontrol%3A%2F%2Fcallback%2Fcancel%3Fid%3D83F43E26-7C4C-4795-93B4-1F62E8058CC1
```

只有下表中的 Ground Control 端点可自动返回。提供的每个端点必须与对应结果匹配，且 `id` 必须是同一个 UUID。不能与其他 scheme 混用。无效的 `gcontrol` 地址会被直接拒绝。

| 参数 | 解码后的地址 | 何时返回 |
| --- | --- | --- |
| `x-success` | `gcontrol://callback/success?id=<UUID>` | 应用已激活并到达目标页。无需等待用量或云同步加载完毕 |
| `x-error` | `gcontrol://callback/error?id=<UUID>` | 请求有明确错误。保留已有查询项并追加 `errorCode` 和 `errorMessage` |
| `x-cancel` | `gcontrol://callback/cancel?id=<UUID>` | 用户在完成前主动切换标签，或在 Mac 主动关闭本次打开的统计窗口 |

## 结果与限制

每次请求最多尝试返回一次。没有对应地址就留在 Tokenory。未知操作返回 `404`，目标被弹窗或未保存的编辑挡住、窗口未能就绪等返回 `503`。新导航取代旧请求时，Ground Control 可收到 `409`，其他调用方的旧请求直接结束，以免弹出过期的确认框。

错误回调保留已有查询项。例如 `gcontrol://callback/error?id=83F43E26-7C4C-4795-93B4-1F62E8058CC1&errorCode=404&errorMessage=Unsupported%20action`。

重复参数（含大小写和编码变体）、控制字符、凭据、端口、片段和路径中的 `..` 会使整个请求失效。禁止返回 Tokenory 自身，也不接受网页、文件、网络共享、应用商店、脚本、电话、系统设置或快捷指令等目标。返回地址不能预填错误字段或再嵌入 `x-*` 参数。无效请求不导航、不回调。
