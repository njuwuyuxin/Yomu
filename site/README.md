# site/ — Yomu 官网

静态站点，托管在 GitHub Pages，线上地址 <https://yomu.yasai.site>。
零 JS、零构建步骤、零第三方请求：推上去是什么，浏览器就跑什么。

## 目录

```
site/
  index.html            中文主页  ->  /
  en/index.html         英文主页  ->  /en/
  404.html              任意缺失路径都走它（所以里面只能用绝对路径）
  assets/css/tokens.css 颜色 / 间距 / 圆角（色值抄自 yomu_design_system）
  assets/css/site.css   布局与组件
  assets/img/*.webp     截图派生件（原图在 docs/assets/）
  assets/img/og.png     分享卡 1200x630
  assets/icon/*         favicon / apple-touch-icon
  robots.txt, sitemap.xml
  CNAME                 自定义域名（真值以仓库 Settings -> Pages 为准）
  .nojekyll             关掉 Jekyll；Actions 部署其实用不到，切回分支部署时需要
```

## 本地预览

站点挂在域名根上（`/`），所以本地也要从根开始伺服：

```powershell
python -m http.server 8080 --directory site
# http://localhost:8080/
```

页面里的 `__VERSION__`、`__SITE_ORIGIN__` 是两个占位符，本地会原样显示；
真正替换发生在 CI（见下），所以本地看到的 `v__VERSION__` 是正常的。

## 发布

`.github/workflows/site.yml` 在 `site/**` 变化时：

1. 从 `apps/app/pubspec.yaml` 读版本号，从 workflow 的 `SITE_ORIGIN` 读域名；
2. 用 `sed` 替换 `site/` 里所有 `__VERSION__` / `__SITE_ORIGIN__`，**替换不干净就让构建失败**；
3. `actions/upload-pages-artifact` 把 `site/` 打成 artifact，`actions/deploy-pages` 发布。

所以：

- **版本号不要手写**，改 `apps/app/pubspec.yaml` 即可；
- **域名也不要手写**，改 `site.yml` 里的 `SITE_ORIGIN` 与 `site/CNAME` 两处；
- 仓库根的其他文件（`apps/`、`packages/`、`docs/`）不在 artifact 里，**不会被发布**。

## 图片

原图只放 `docs/assets/`（README 也在引用，别搬）。派生件用脚本生成，可随时重跑：

```powershell
python tool/site_assets.py
```

它产出两张 WebP 截图、两个 favicon 和 `og.png`（1200×630 分享卡，带手机截图一角）。
换截图时把新图放进 `docs/assets/screenshots/`，重跑脚本，提交派生件。

## 几条硬规则

1. **站内链接一律根绝对路径**（`/assets/…`、`/en/`）。站点在域名根上，而 404 页会在
   任意深路径下渲染——相对路径到那时会解析到错误目录。
2. **不放 service worker**，也不引第三方脚本（统计、字体、CDN 都不要）。零 JS 是这个站点的
   设计目标，既换来首屏速度，也避免和主站之外的任何东西共享状态。
3. **`site/CNAME` 只是冗余保险**。自定义域名必须在仓库 Settings → Pages 里配，文件本身不会
   添加或移除域名。
4. 颜色改动要同时改 `packages/yomu_design_system/lib/src/themes.dart`（`AppTheme.seed`）和
   `assets/css/tokens.css`。官网不复用 App 代码，只共享色值与 `docs/assets/` 的图。
