# script/
> L2 | Parent: ../AGENTS.md

embed_subscription_helper.py 按架构校验开源采集组件的固定摘要和上游签名，内置 CLI、资源和版权声明。sign_cloudkit_app.sh 在签主包前依次签组件。tests/test_embed_subscription_helper.py 用临时归档和模拟工具核对失败保护。

build.sh: 构建 Rust helper 与 Xcode 应用并验证签名。
build_and_run.sh: 「打开最新 build」的统一入口。默认准备 Developer ID 和 Production 描述文件，构建 Release，签名并验证后替换试用包。通过 --preview-update 在后台启动并仅模拟升级成功通告。支持显式配置、LLDB、日志及启动验证。
launch_latest.swift: 正常退出 Tokenory 和本项目的 QA 应用，安装已验签的 Release 试用包。核对新构建的运行路径和可见窗口后，将本项目的临时 QA 副本移到废纸篓。换包后启动失败时保留上一版签名包。
generate_brand_icons.py: 从 `assets/brand/glyphs.json`、vendor 品牌素材和供应商图标生成原生资源，展开 CoreSVG 无法区分的紧凑弧线标志。
generate_line_motion.mjs: 用本地 Kubai Line 的 motion.mjs 和无头 Chrome 离线生成单色点击动效，KUBAI_LINE_DIR 可指定技能目录。
generate_duo_motion.mjs: 用本地 Kubai Duotone 和 rsvg-convert 生成订阅圆环等控件的深浅色点击和通告悬停动效，KUBAI_DUOTONE_DIR 可指定技能目录。
generate_line_icons.mjs: 把 assets/line 中选用的轮廓 SVG 生成桌面模板图像资源。
generate_duotone_icons.mjs: 从 assets/duotone/icons.json 生成适配明暗主题的 macOS 双色功能图标。
generate_icons.py: 从品牌源图生成应用图标，并复用 menu-icon.svg 的轮廓和滚轮数字生成菜单栏原色与镂空模板图标。强调色由原生资源目录独立维护。
check_update_notice.py: 发版前校验通告版本、分类、翻译和双色动效条，构建后核对实际包内版本及通告。
package_release.sh: 校验双语更新说明，核对 Developer ID 与 Production CloudKit 签名，生成并分别公证应用和 DMG，使用装订后的 ZIP 生成 Sparkle 更新源。通过 TOKENORY_RELEASE_BUILD_SUFFIX=1 为同版本新构建生成独立目录和文件名。
sign_cloudkit_app.sh: 本地试用及发布共用，从内到外签名并严格验证签名和 CloudKit 权限。
cloudkit_release_profile.py: 匹配 Hiko 的签名证书、正式 App ID 与 iCloud 容器，提取 XML 并核对签名权限。可用 TOKENORY_DEVELOPER_ID_PROFILE 指定描述文件；本地启动也可从保留的试用包及发布包匹配。
publish_pricing.py: 校验并独立发布 updates/pricing.json。
pricing_aliases.py / tests/test_pricing_aliases.py: 校验工具与提供方限定的别名、修订和官方目标价。覆盖离线、幂等、撤回和拒绝异常写入。
sync_pricing.py: 基于 updates 核对标准价、分档价和独立维护的模型别名。仅写入官网可核实且与 models.dev 原厂记录一致的变更。由 .github/workflows/pricing.yml 定时检查和发布，规则变化或缺证时报告异常；Meta 已核实退役的按量计费 ID 保留历史价格。
pricing_openai.py、pricing_google_anthropic.py、pricing_xai_meta.py: 解析五家原厂文本 API 价格、速度和按请求计价的上下文分档。OpenAI 核对短上下文上限（含缓存输入的 272,000 tokens），超出时按整次请求计价。Gemini 按二级标题划分模型，只读 Standard 表格的付费列，兼容 Markdown 标签和内嵌 HTML。Meta 按标题隔离视频等非文本价格，区分 Standard 单列及文本上下文分档。xAI 的 Grok 5 Beta 限时半价与原价并列，校验明确的优惠规则后只暂缓该未发布模型，其他模型继续核对；条款变化或已发布模型仍报告异常。测试位于 tests/test_*pricing*.py。
publish_release.py: 核对 ZIP 和 DMG 的公证结果、草稿附件、校验和及公开下载地址，发布双语版本说明及三份指向 ZIP 的 Sparkle 更新清单。
release_notes.py: 校验更新说明 JSON，生成 GitHub Markdown 和 Sparkle 本地化说明。
tests/: 发布脚本和 QA 应用清理范围的测试。
update-smoke/: 更新验收记录和工具。


update_provider_catalog.py: 从 models.dev 生成全量离线目录和供应商品牌源文件。

[PROTOCOL]: Update this header on change, then check AGENTS.md

generate_glass_tick.py: 生成液态玻璃里程表与试听共用的轻触声。
generate_nixie_relay.py: 生成辉光里程表增量和试听共用的短继电器声。
generate_rams_flap.py: 生成拉姆斯里程表翻页与试听共用的短 PCM 音效。
