# site/ — Yomu 官网

静态站点，托管在 GitHub Pages，线上地址 <https://yomu.yasai.site>。
零 JS、零第三方请求：纯 HTML + CSS，推上去经校验后直接发布。

## 目录

```
site/
  index.html            中文主页  ->  /
  en/index.html         英文主页  ->  /en/
  404.html              任意缺失路径都走它（所以里面只能用根绝对路径）
  DESIGN.md             官网设计契约（基于 design-atlas theme:coral，不发布到线上）
  assets/css/tokens.css 设计 token（暖棉纸 / 墨色 / 朱红点缀 / 间距 / 同心圆角）
  assets/css/site.css   布局与组件（零硬编码色值与字体名）
  assets/img/*.webp     截图派生件（原图在 docs/assets/）
  assets/img/og.png     分享卡 1200x630
  assets/icon/*         favicon / apple-touch-icon
  robots.txt, sitemap.xml
  CNAME                 自定义域名（与 site.yml 的 SITE_ORIGIN 强校验一致）
  .nojekyll             关掉 Jekyll；Actions 部署其实用不到，切回分支部署时需要
  release-assets.json   最新正式版 APK 直链（由 release.yml 的 sync-site 生成，不发布到线上）
```

## 下载按钮与发版钩子

官网是零 JS 静态站，主下载按钮的地址只能在构建期写死。它的「永远指向最新正式版」靠一条
发版钩子，不靠运行时探测：

1. `release.yml` 发布正式版后，`sync-site` job 用 `tool/sync_site_release.py` 把 Release
   自带的 `update-manifest.json` 固化成 `site/release-assets.json`，提交回 `main`；
2. 同一 job 再 `workflow_dispatch` 触发 `site.yml`（`GITHUB_TOKEN` 推的提交不会触发其他
   workflow），等 Pages 发布成功后钩子才算完成；
3. `tool/site_build.py` 构建时把 `__ANDROID_ARM64_APK_URL__` 替换成该文件里的
   `downloadUrl`，并校验两个主页都真的有一个 `<a>` 指向它。

规则：

- **`release-assets.json` 是生成物，不要手改**。要改下载链接，改 Release 或重新跑
  `python tool/sync_site_release.py --manifest <update-manifest.json>`；
- 预发布（`-rc.1` / `-beta.1`）不会更新官网主按钮，站点永远指向最新**正式**版；
- 主按钮必须是 APK 直链，不是 Release 页面；「更多版本」才跳
  <https://github.com/njuwuyuxin/Yomu/releases>；
- 钩子失败时 `sync-site` job 变红并自动开（或复用）一个 GitHub issue，站点只会停在上一版
   链接（不会 404），按 issue 里的步骤手动补救即可。细节见 `docs/ci.md` §6.4。

## 本地预览与校验

推荐用构建脚本本地预览（自动读取 `apps/app/pubspec.yaml` 版本号、替换占位符并执行全量校验，输出到 `build/site/`，不修改 `site/` 源码）：

```powershell
python tool/site_build.py --serve 8080
# http://127.0.0.1:8080/
```

只跑发布前静态校验（与 CI 完全一致）：

```powershell
python tool/site_build.py --out build/site --origin https://yomu.yasai.site --check
```

## 发布流程

`.github/workflows/site.yml` 在 `site/**`、`apps/app/pubspec.yaml`、`tool/site_build.py` 或 workflow 自身变化时触发，也会被 `release.yml` 的 `sync-site` job 用 `workflow_dispatch` 主动拉起：

1. **PR 校验**：Pull Request 上只跑 `build` 校验任务，不触发线上部署；
2. **构建与强校验（`tool/site_build.py`）**：
   - 从 `apps/app/pubspec.yaml` 读取版本号、从 `SITE_ORIGIN` 读取域名、从 git 提交历史读取 `sitemap.xml` 的 `lastmod`、从 `site/release-assets.json` 读取最新正式版 APK 直链，输出到干净的 `build/site/`；
   - 自动排除 `site/README.md`、`site/DESIGN.md`、`site/release-assets.json` 等仓库文档/构建输入，不泄露到线上域名；
   - 强校验：占位符清零、`site/CNAME` 与 `SITE_ORIGIN` 主机名一致、所有站内根绝对路径存在无断链、零 JS（仅允许合法 JSON-LD）、零第三方脚本/样式/字体/图片请求、两个主页都含有指向最新正式版 APK 的直链、`sitemap.xml` 与 `robots.txt` 合法；
3. **部署**：`main` 分支与手动触发在校验通过后执行 `upload-pages-artifact`（打包 `build/site`）与 `deploy-pages`。

所以：

- **版本号不要手写**，改 `apps/app/pubspec.yaml` 即可；
- **域名也不要手写**，改 `site.yml` 的 `SITE_ORIGIN` 与 `site/CNAME` 两处（不一致会被 CI 拦截）；
- **APK 直链也不要手写**，它来自最新 Release，由发版钩子自动同步（见上一节）；
- 仓库根的其他文件（`apps/`、`packages/`、`docs/`）以及 `site/README.md`、`site/DESIGN.md`、`site/release-assets.json` **都不会被发布**。

## 图片

原图只放 `docs/assets/`（README 也在引用，别搬）。派生件用脚本生成，可随时重跑：

```powershell
python tool/site_assets.py
```

它产出两张 WebP 截图、两个 favicon 和 `og.png`（1200×630 分享卡，暖棉纸底 + 装裱书架截图）。
换截图时把新图放进 `docs/assets/screenshots/`，重跑脚本，提交派生件。

## 几条硬规则

1. **站内链接一律根绝对路径**（`/assets/…`、`/en/`）。站点在域名根上，而 404 页会在
   任意深路径下渲染——相对路径到那时会解析到错误目录。
2. **不放 service worker**，也不引第三方脚本、字体或 CDN。零 JS、零第三方请求由
   `tool/site_build.py --check` 强校验。
3. **`site/CNAME` 只是冗余保险**。自定义域名必须在仓库 Settings → Pages 里配，文件本身不会
   添加或移除域名。
4. 官网视觉设计与 token 契约记录在 `site/DESIGN.md`；改配色或排版先改 `site/DESIGN.md`，
   再同步 `site/assets/css/tokens.css` 与 `tool/site_assets.py`。
5. **主下载按钮必须是 APK 直链**（`__ANDROID_ARM64_APK_URL__` 占位符），「更多版本」才跳
   Releases 页面；两者都别写死版本号——直链由 `site/release-assets.json` 提供。
