# Tokenory macOS 发版标准

每次发版都准备应用内图文通告和对外简短说明。版本号和构建号以 `macos/project.yml` 为准。打包、公证、推送和发布沿用仓库授权要求。

## 1. 准备本版内容

- 核对上一个正式标签到本版的实际改动。更新 `MARKETING_VERSION`，递增 `CURRENT_PROJECT_VERSION`。同版本重新出包也要更新构建号。
- **应用内通告**随代码提交到 [UpdateNotice.json](macos/Tokenory/Resources/UpdateNotice.json)。同步 `version` 和整数 `build`。每条写一个用户能感受到的变化，在 `zh-Hans` 和 `en` 下各写短标题 `title` 和一句或两句 `body`，交代入口或触发条件。按新增 `new`、优化 `improved`、修复 `fixed` 排序，省略空组。默认只写本版变化。0.4.3 首次推出通告，按要求回顾了 0.4.0 以来的变化。
- **逐项配图**。每条 `icon` 使用不同的 Kubai 双色图标名，例如 `gauge`。在 `Assets.xcassets` 核对 `Duo-<name>` 静态图和 `Motion-Duo-<name>` 动效条。浅色和深色均须可读，动作应表现该图标的含义。新增图标时同步生成脚本和素材授权。核对顶部功能演示与本版内容相符。
- **对外说明**放在 `.build/release-prep/v<版本号>/release-notes.json`，由 Sparkle、GitHub 和官网共用。沿用 [release_notes.py](script/release_notes.py) 的 `zh-Hans`、`en` 双语格式，各含 `features` 和 `fixes` 数组，空组用 `[]`，两种语言逐项对应。只写本次升级最值得知道的变化。

## 2. 打包前验收

在仓库根目录执行以下检查。示例从项目文件读取版本号。

```bash
VERSION="$(awk -F"'" '/^    MARKETING_VERSION:/ { print $2 }' macos/project.yml)"
NOTES=".build/release-prep/v$VERSION/release-notes.json"
python3 script/check_update_notice.py
python3 script/release_notes.py "$NOTES"
python3 -m unittest discover -s script/tests -p 'test_*release*.py'
```

构建和签名后，检查 `Contents/Helpers` 中的 `tokenory`、`CodexBarCLI` 与 `CodexBar_CodexBarCore.bundle`。核对三者的签名、应用资源中的 CodexBar 许可和第三方声明。在没有独立 CodexBar 配置的环境核对内置服务清单，不用真实密钥作打包测试。

检查真实窗口和升级行为，记录通过项、未验证项及影响。

- 对照中文和英文、浅色和深色、宽窄屏幕。检查长内容可滚动，末项完整可见，空组不占位。
- 光标移入整条更新时，仅对应的图标播放动效。停留时暂停自动关闭，移开继续。手动关闭、快速移入下一条和「减少动态效果」均应正常。关闭后停止动画。
- 在隔离环境从旧版升级。确认新版启动后在鼠标所在屏幕独立展示图文通告，不唤起主窗口、不新增 Dock 图标、不抢焦点，切换到其他应用后仍能自动消失，同一版本再次启动不重复弹出。首次安装、跳过、取消和没有新版本时不误报。
- 模拟已经请求安装但重启后仍为旧版。确认未完成提示保持可见，重试进入实际更新流程，手动下载打开官方发布页。分别验证关闭和重试成功后的状态。区分模拟结果与真实安装结果。

## 3. 签名、公证与发布

确认授权后，使用已验收并提交的源码打包。执行打包脚本会向 Apple 提交公证。

```bash
TARGET="$(git rev-parse HEAD)"
./script/package_release.sh "$NOTES"
```

脚本在构建前校验通告版本、双语内容、分组、重复项和图标资源，构建后核对实际应用版本及包内通告。检查 Developer ID、CloudKit Production 权限、公证、装订和 Gatekeeper 验收。使用上一正式版内置的 Sparkle 公钥验签最终 ZIP。分别验证 DMG 的签名、公证和装订，核对 ZIP、DMG 与 appcast.xml 的校验和。确认发布提交已在远端主分支，且标签和目标版本无冲突。

正式新版本沿用下列入口，提交号沿用打包前记录的 `TARGET`。

```bash
python3 script/publish_release.py ".build/releases/v$VERSION" --target "$TARGET"
```

## 4. 发布后回读

核对 GitHub 最新版、标签对应的提交及公开 ZIP 和 DMG 的 SHA-256。官网手动下载优先使用同一构建的 DMG，自动更新使用 ZIP。检查 `updates` 分支的 `appcast.xml`、`appcast.en.xml` 和 `appcast.zh-Hans.xml` 对应同一构建及签名下载包。核对官网双语页面及部署结果。在隔离副本验证旧版发现更新、安装、重启和新版无更新。用户要自行体验升级时，保留本机正式版供其操作。
