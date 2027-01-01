# 从源码构建 Tokenory

[返回首页](../README.md) · [项目结构](../AGENTS.md) · [官网构建与预览](../site/README.md) · [发布流程](../RELEASE.md)

## 在 Mac 上运行

准备 macOS 15 或更高版本、Xcode、[XcodeGen](https://github.com/yonaskolb/XcodeGen) 和 [rust-toolchain.toml](../rust-toolchain.toml) 指定的 Rust 工具链。当前验证平台为 Apple 芯片。构建脚本也支持项目内的 `.tools/cargo` 和 `.tools/rustup`。

```sh
git clone https://github.com/ryekee/tokenory.git
cd tokenory
TOKENORY_CONFIGURATION=Debug ./script/build_and_run.sh
```

运行脚本会在构建通过后请求旧版和项目的 QA 实例退出，打开新构建的总览。确认新窗口可见后，脚本会将临时 QA 应用移到废纸篓。只想编译时用下面的命令。

| 命令 | 产物 |
| --- | --- |
| `./script/build.sh` | `.build/xcode/Build/Products/Debug/Tokenory.app` |
| `TOKENORY_CONFIGURATION=Release ./script/build.sh` | `.build/xcode/Build/Products/Release/Tokenory.app` |

两种本地构建都使用 ad-hoc 签名，应用内包含 Rust helper。工程由 XcodeGen 根据 [macos/project.yml](../macos/project.yml) 生成。修改工程配置时请编辑这个文件。

## 内置订阅采集组件

Xcode 的构建阶段调用 [embed_subscription_helper.py](../script/embed_subscription_helper.py)。首次构建按目标架构从 [CodexBar 0.88.3](https://github.com/steipete/CodexBar/releases/tag/v0.88.3) 下载 macOS CLI 归档。脚本验证固定的 SHA-256、版本和开发者签名，再把可执行文件与同版资源包一起放进应用的 `Contents/Helpers`。应用资源保留 MIT 许可、版本和第三方声明。独立安装的 CodexBar 不参与构建。

可以先执行 `python3 script/embed_subscription_helper.py --arch arm64` 将归档缓存到 `.build/subscriptions`。后续构建会重新校验缓存。更新固定版本时需核对两个架构的发布摘要和签名、内置服务商清单、凭据字段、滚动时间窗和可能收费的查询，再运行打包和原生测试。

0.88.3 的清单与命令行可用选项有差别。用空配置和测试值核对 `config set-cookie`，其中 DeepSeek、Sakana 和 Proton Lumo 的手动登录没有在清单中标出。DeepSeek 的 API 密钥需写入 `tokenAccounts` 并执行 `config validate`。检查 Kimi 的网页来源时，使用其站点选择与 `usage --source web`。

## 验证改动

在仓库根目录运行。改过 worker 或 IPC 时，先重建 Debug helper，Xcode 才能复制到应用中。

```sh
python3 -m unittest discover -s script/tests -p 'test_embed_subscription_helper.py'
cargo test --manifest-path cli/Cargo.toml --workspace
cargo clippy --manifest-path cli/Cargo.toml --workspace --all-targets -- -D warnings
./script/build.sh
xcodebuild test -project macos/Tokenory.xcodeproj -scheme Tokenory \
  -derivedDataPath .build/xcode -destination 'platform=macOS'
```

测试使用独立数据目录。修改计价或桌面交互时，另见[计价维护](../AGENTS.md#计价维护)和[桌面交互性能验收](../DESKTOP-PERFORMANCE.md)。

## CloudKit 联调

团队成员直接运行 `./script/build_and_run.sh` 时，默认构建带 CloudKit Production 权限的 Release 版本。脚本从钥匙串匹配 Hiko 的 Developer ID，核对 Xcode 或项目已有签名包中的描述文件。也可用 `TOKENORY_DEVELOPER_ID_PROFILE` 指定路径。签名包位于 `.build/trials/latest/Tokenory.app`。

与 iPhone 上的 TestFlight 或正式版联调，见[实机同步测试](../AGENTS.md#实机同步测试)。在 CloudKit Development 环境测试时，使用具备 Hiko 团队开发签名和容器权限的 Xcode 账号运行 `TOKENORY_CONFIGURATION=CloudDebug ./script/build.sh`。

## 源码与致谢

| 目录 | 职责 |
| --- | --- |
| [macos/](../macos/) | 原生 AppKit 应用、菜单栏和桌面仪表 |
| [cli/tokenory/](../cli/tokenory/) | 用量采集、SQLite 账本、计价和进程通信 |
| [cli/tokens-core/](../cli/tokens-core/) | 复用并维护上游的工具发现、日志解析和去重逻辑 |
| [site/](../site/) | 双语官网和交互演示 |

解析核心基于 [missuo/tokens](https://github.com/missuo/tokens) 的 `c2f3857c328478e2599a3ba871151ec255e00831`。上游提供 CLI、Web 和自托管部署方式。Tokenory 在 Mac 上独立运行，使用本地账本，无需注册或自建服务。

项目保留上游版权，遵循 [MIT 许可](../LICENSE)。图标归属见[品牌资源说明](../assets/brand/NOTICE.md)、[双色图标说明](../assets/duotone/NOTICE.md)和[单色图标说明](../assets/line/NOTICE.md)。
