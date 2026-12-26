# Tokenory 官网

英文位于 `/`，简体中文位于 `/zh-hans/`。两种语言都有首页、常见问题、更新记录和支持页。HUD 试玩在首页，切换语言时保留当前页面。

`/privacy/` 是 Tokenory iPhone、iPad 和小组件的公开隐私政策，正文由 `privacy.html` 维护。官网页脚和移动端设置都使用这条固定链接。

```sh
python3 site/test_build.py
python3 site/build.py
python3 -m http.server 8772 --bind 127.0.0.1 --directory site/dist
```

构建使用 Python 标准库，默认读取本地 `releases.json`。使用 `python3 site/build.py --refresh-releases` 可通过已认证的 `gh` 刷新正式发布数据、下载链接和更新说明。最新版本以 GitHub Latest 的公开记录为准，历史版本从发布列表读取。每个版本号链接至 GitHub Release。双语说明跟随页面语言，历史版本使用 GitHub 渲染的已发布正文。

`build.py` 的 `mac_archive` 为首页和导航栏选择已上传的 Mac 安装包。优先选构建号最高的附件，同一构建优先选 DMG，只有 ZIP 的历史版本仍可下载。Sparkle 自动更新继续使用 ZIP。`test_build.py` 离线验证附件选择和下载地址。

`site_copy.py` 保存界面文案，`page.html` 保存共享页面结构。构建从品牌目录读取应用图标，从 `site/fonts/` 复制机械 HUD 数字字体及许可证。该 Saira Extra Condensed SemiBold 字体提取自最初的机械 HUD 原型。支持页使用单独绘制的救生圈，其他共享导航使用与 RuaKey 相同的 Phosphor 图标，许可证在 `site/icons/LICENSE.txt`。

首页 `demo.js` 每次点击生成一笔模拟输入和输出，按仓库随附的标准 API 费率估算费用。站点使用的费率出处见 [OpenAI](https://developers.openai.com/api/docs/pricing) 和 [Anthropic](https://platform.claude.com/docs/en/about-claude/pricing)。单击沿用原生 HUD 的 4.2 秒曲线。连点合入同一次滚动，从滚动开始计，最多 6 秒后停在实际累计值。滚轮按十进制进位，高速时允许略过中间齿位。满 6 秒后继续连点即时入账。停稳后，间隔超过 400 毫秒的点击会开启新的滚动。费用累加到显示时再舍入。

移动端入口链接到 [Tokenory 的 App Store 页面](https://apps.apple.com/app/id6838636706)。中英文首页分别使用 Apple 官方提供的[简体中文](https://tools.applemediaservices.com/api/badges/download-on-the-app-store/black/zh-cn?size=250x83)和[英文](https://tools.applemediaservices.com/api/badges/download-on-the-app-store/black/en-us?size=250x83)徽章，构建时从 `site/icons/` 原样复制到静态资源目录。

支持页位于 `/support/` 和 `/zh-hans/support/`，不加载 GA4。表单使用浏览器 GET 直接打开 `ryekee/tokenory/issues/new`，通过 `title` 和 `body` 预填公开 Issue。访客在 GitHub 登录并确认发布。内容会出现在 GitHub 网址和浏览器历史中，请勿填写敏感信息。官网无需保存 GitHub 凭据。构建时检查两个语言版本的 App Store 徽章、下载链接和支持入口。

官网使用 RuaKey 所在 Cloudflare 账号的独立 `tokenory` Worker，绑定 `tokenory.ryek.ee`。发布已验收的改动时，先刷新 GitHub Releases 再部署静态资源。

```sh
python3 site/build.py --refresh-releases
npx --yes wrangler@4.158.0 deploy --dry-run
npx --yes wrangler@4.158.0 deploy
```

通过 Cloudflare 控制台部署时，上传 `site/dist/`，使用生产 Worker `tokenory`，HTML handling 设为 `force-trailing-slash`。首次部署通过该入口完成，生产站点位于 [tokenory.ryek.ee](https://tokenory.ryek.ee/)。

GitHub 正式发布会触发 **Tokenory website** 工作流，更新官网下载和更新记录。仓库的 Actions Secrets 需要 `CLOUDFLARE_ACCOUNT_ID` 和 `CLOUDFLARE_API_TOKEN`。在 Cloudflare 创建账号级 API Token 时，将 **Individual Workers Editor** 权限限定到 **tokenory** Worker。工作流上传并发布 Worker 版本，沿用现有域名和路由。

只改了历史发布正文时，在 main 分支手动运行 **Tokenory website**，并勾选 **deploy**。
