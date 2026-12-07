# CI / GitHub Actions

> 面向"没用过 GitHub Actions"的读者：先说清概念与钱，再说本仓库怎么配、怎么看、怎么改。

---

## 1. 它是什么

**GitHub Actions = GitHub 自带的免费 CI/机器人服务。** 你把 YAML 放在仓库的 `.github/workflows/` 下，GitHub 在"你规定的时机"把一台**临时虚拟机**开起来，按步骤执行命令，跑完销毁。

| 概念 | 含义 | 本仓库对应 |
|---|---|---|
| workflow | 一个 YAML 文件 = 一条流水线 | `ci.yml` / `build-android.yml` / `build-ios.yml` / `release.yml` / `site.yml` |
| trigger (`on:`) | 什么时候跑 | push / pull_request / 打 tag / 手动 |
| job | 一台机器上的一组步骤 | `gate` / `apk` / `build` / `release-android` |
| runner | 实际执行的虚拟机 | `windows-latest` / `ubuntu-latest` / `macos-latest` |
| step | job 里的一步（跑命令或调用 action） | `flutter pub get`、`dart run tool/ci.dart check` |
| action (`uses:`) | 别人写好的可复用步骤 | `actions/checkout@v7`、`subosito/flutter-action@v2` |
| artifact | 跑完产出的文件，可下载 | APK、未签名 `.app.zip`、黄金图失败截图 |
| cache | 跨运行复用的目录，省下载时间 | Flutter SDK、Gradle 依赖 |
| secret | 加密变量，日志里自动打码 | Android 发布 keystore / 将来 iOS 签名密钥 |

**它不是**：不是服务器（不能常驻）、不是免费算力池（有额度和时长上限）、不适合做长时间任务（单 job 上限 6 小时）。

---

## 2. 免费吗？算一笔账

| 仓库 | 额度 |
|---|---|
| **公开仓库** | 标准 runner（Linux / Windows / macOS）**完全免费**，不计分钟 |
| 私有仓库（Free 计划） | **2,000 分钟/月**（个人账户下所有私有仓库共享），工件存储 500MB |
| 私有仓库（Pro / Team） | 3,000 / 10,000 分钟/月 |

**计费倍率**（私有仓库才计费）：

| Runner | 倍率 | 说明 |
|---|---|---|
| `ubuntu-latest` | 1× | 最便宜，适合测试/构建 |
| `windows-latest` | **2×** | 我们跑黄金图的门禁 |
| `macos-latest` | **10×** | 一次 10 分钟 iOS 构建 = 100 分钟额度 |

本仓库单次运行的账：

| 流水线 | 机器 | 实际耗时 | 折算额度 | 频率 |
|---|---|---|---|---|
| CI 门禁 | Windows | ~6 min | ~12 min（私有） | 每次 push / PR |
| Android APK | Ubuntu | ~8 min | ~8 min（私有） | main + 手动 |
| iOS 构建 | macOS | ~12 min | **~120 min（私有）** | push / PR / tag / 手动 |

> **本仓库当前是 public → 上表全部免费**，所以三条流水线都跟 push/PR 跑，额度不用管。
> 如果哪天转成私有，需要立刻把 `build-ios.yml` 的 `pull_request` 触发删掉（macOS 10× 计费，一次 PR 跑掉 120 分钟额度）。

结论：
- **仓库公开 → 全免费，随便跑。**
- **仓库私有 → 每月约 100 次门禁没问题；iOS 构建每月别超过 ~15 次**，所以私有化时 iOS 必须退回"仅手动/tag"。
- 计费从 job 开始执行算，排队时间不算；但不足 1 分钟按 1 分钟计，所以别把一个任务拆成 20 个 30 秒的 job。

> 建议：保持 public 仓库（Komga 客户端这类工具开源收益很大），CI 成本持续为 0。

---

## 3. 本仓库的五条流水线

| 文件 | 触发 | 机器 | 做什么 |
|---|---|---|---|
| `ci.yml` | push to main、PR（忽略 `docs/**` / `site/**` / `*.md`）、手动 | `ubuntu-latest` + `windows-latest`（并行） | `gate`（Ubuntu）：`dart run tool/ci.dart check --no-goldens`（格式 + 严格分析 `--fatal-infos --fatal-warnings` + 分层 + 全量非黄金测试）+ `python3 -m unittest discover -s tool/tests`（发版钩子 `tool/sync_site_release.py` 的回归测试）；`goldens`（Windows）：`dart run tool/ci.dart check-golden`（仅跑黄金图基线比对）；两端均按 Drift 表源码精确哈希缓存 `*.g.dart`，并按 `pubspec.lock` 缓存 + 预拉取 `sqlite3` 原生库 |
| `build-android.yml` | push to main（代码路径变化）、手动 | `ubuntu-latest` | `flutter pub get` → Drift codegen 与 `sqlite3` 原生库缓存/预拉取 → 带重试预装 NDK（`tool/prepare_android_ndk.dart`）→ `flutter build apk --release` → 上传 debug 签名 APK artifact |
| `build-ios.yml` | push / PR / `v*` tag / 手动 | `macos-latest` | `flutter pub get` → Drift codegen 与 `sqlite3` 原生库缓存/预拉取 → `flutter build ios --release --no-codesign` → 上传 `.app.zip` |
| `release.yml` | push `v*` tag | `ubuntu-latest` + `windows-latest`（并行门禁）→ `ubuntu-latest` | 并行跑完 `gate` + `goldens` → 校验 tag 与 `pubspec.yaml` 版本一致 → 还原正式 keystore → 缓存/预拉取 `sqlite3` 原生库 → 带重试预装 NDK（`tool/prepare_android_ndk.dart`）→ 构建分架构与通用 release APK（开启应用内自更新） → `apksigner` 验签 → 按 `CHANGELOG.md` 对应版本段落生成中文更新说明、`SHA256SUMS.txt` 与静态 `update-manifest.json` → 自动发布到 GitHub Releases → `sync-site`：把官网主下载按钮指向该正式版并触发 Pages 重新发布（见 §6.4） |
| `site.yml` | push to main、PR（`site/**`、`apps/app/pubspec.yaml`、`tool/site_build.py`、自身）、手动、`release.yml` 的 `sync-site` 主动 dispatch | `ubuntu-latest` | 调用 `python3 tool/site_build.py --out build/site --origin "$SITE_ORIGIN" --check`：从 `pubspec.yaml` 注入版本、从 git 注入 `lastmod`、从 `site/release-assets.json` 注入最新正式版 APK 直链、过滤仓库文档（`README.md` / `DESIGN.md` / `release-assets.json`）并强校验占位符清零、`CNAME` 一致、站内无断链、两个主页都直连最新 APK、零 JS/第三方请求与 XML/JSON-LD 合法；非 PR 场景打包 `build/site` 并 `deploy-pages` 发布到 <https://yomu.yasai.site> |

**为什么 Android 构建要先预装 NDK**：`jni` / `jni_flutter` 插件会真正编译 NDK 原生代码，所以 NDK 必须存在；而 Flutter 3.50 在 Gradle 配置阶段发现 `android.ndkVersion` 缺失时，只会一次性执行 `sdkmanager --install "ndk;<version>"`，既不重试也不校验下载完整性。一次解压损坏就让整条构建以 exit 1 结束（2026-12-02 run 46889150730：`Error reading Zip content from a SeekableByteChannel`）。因此两个 Android 构建流水线都先跑 `dart run tool/prepare_android_ndk.dart`：版本从 Flutter SDK 的 `FlutterExtension.ndkVersion` 读取（不手写常量），失败时清掉残留目录再重试 3 次；本地全新机器遇到同类下载失败也可以手动跑这条命令。

**为什么黄金图单独留在 Windows、其余门禁放到 Ubuntu**：黄金图基线以 Windows 为唯一平台（`AGENTS.md` 的约定），在 Linux/macOS 上跑会因字体光栅化差异失配；但 Windows runner 的 Flutter 环境恢复与全量单测显著慢于 Ubuntu，因此把非黄金门禁与全量测试拆到 `ubuntu-latest` 与 `windows-latest` 并行执行，大幅缩短单次 CI 墙钟时间。两端都走同一个 `tool/ci.dart`（`check --no-goldens` 与 `check-golden`），本地仍只需跑 `dart run tool/ci.dart check`。

**为什么 iOS 现在也跟 push**：仓库是 public，macOS runner 免费。三条流水线都跑，PR 能同时看到"Android 能编、iOS 能编"。
**如果转私有**：删掉 `build-ios.yml` 的 `pull_request` 与 `push` 触发，只留 `workflow_dispatch` 和 tag。

> **日常不必等 CI**：本地 `dart run tool/ci.dart check` + 模拟器验证通过即可提交推送；
> CI 结果是异步反馈（红了再单独修），见 `AGENTS.md`「标准交付流程」。

**为什么两条构建流水线在 `flutter build` 前都要跑 `codegen`**：`*.g.dart`（drift）与
`app_localizations*.dart` 都在 `.gitignore` 里，而 CI 是全新 clone。`flutter pub get` 只会顺带生成 l10n
（`flutter.generate: true`），**不会**跑 `build_runner`。跳过这一步，`flutter build` 会在 AOT 编译阶段直接失败：

```
Error: Target of URI hasn't been generated: '.../progress_database.g.dart'
Error: The getter 'cachedResponses' isn't defined for the type 'HttpCacheDatabase'
```

门禁（`tool/ci.dart check`）内部会先 codegen，所以 Windows 门禁一直绿，两条构建流水线却从引入 drift 的
提交起一直红——这是 v1 收尾时补的坑。本地验证"全新 clone 能不能编"不要用工作区（生成物还在），用
`git worktree add --detach ..\ci-sim HEAD` 后只跑 `flutter pub get` + `flutter build`。

### 3.1 产物（artifact）怎么拿

两条构建流水线都会上传产物，**保留 14 天**（`retention-days: 14`），过期后该次运行的 Artifacts 区域为空：

| 产物名 | 内容 | 来源 |
|---|---|---|
| `komga-native-apk` | `app-release.apk`（debug 签名，仅验证构建链路） | `build-android.yml` |
| `komga-native-ios-unsigned` | `Runner.app.zip`（**未签名**，`--no-codesign`） | `build-ios.yml` |

> **release APK 的 Android 权限只来自 `apps/app/android/app/src/main/AndroidManifest.xml`**：
> `src/debug` / `src/profile` 里的 `INTERNET` 不会合并进 release。缺了它，真机装包后任何地址都提示
> "无法连接到 xxx"（系统直接拒绝 socket），而模拟器的 debug 包完全正常——2026-11-17 真机测试踩过。
> 源码由 `apps/app/test/platform/android_manifest_test.dart` 钉住；拿到 artifact 后也可用
> `aapt2 dump permissions app-release.apk` 复核。

网页：仓库 → **Actions** → 点某次运行 → 页面底部 **Artifacts** → 下载。

命令行：**artifacts 下载需要认证**（对匿名请求返回 `401`，public 仓库也一样），
所以需要一个 `repo` 权限的 token：

```powershell
$token = $env:GITHUB_TOKEN          # 或本地 PAT
$run = Invoke-RestMethod -Headers @{Authorization="Bearer $token"} `
  "https://api.github.com/repos/<user>/KomgaNative/actions/workflows/build-ios.yml/runs?per_page=1"
$art = Invoke-RestMethod -Headers @{Authorization="Bearer $token"} `
  "https://api.github.com/repos/<user>/KomgaNative/actions/runs/$($run.workflow_runs[0].id)/artifacts"
$id = $art.artifacts[0].id
curl.exe -L -H "Authorization: Bearer $token" `
  "https://api.github.com/repos/<user>/KomgaNative/actions/artifacts/$id/zip" -o ios.zip
```

> **未签名的 `.app.zip` 装不到 iPhone 上**。它只能证明"能编过"，或者用来检查包内容。
> 真机安装需要签名（Apple ID 免费 provisioning，7 天有效；或付费开发者账号），
> 要么在 Mac 上用 Xcode 重签，要么在 CI 里配好证书走 `flutter build ipa`（见 §8）。


---

## 4. 怎么接到你的 GitHub

### 4.1 首次：建仓并推送

1. 网页建一个空仓库（**不要**勾选 README/.gitignore，避免冲突）：<https://github.com/new>
2. 本地执行（把 `<你>` 换成你的 GitHub 用户名）：

```bash
git remote add origin https://github.com/<你>/KomgaNative.git
git push -u origin main
```

首次推送会要求认证：GitHub 已不支持密码，用 **Personal Access Token（classic，勾 `repo`）** 当密码，或改用 SSH：

```bash
git remote set-url origin git@github.com:<你>/KomgaNative.git
```

3. 推送成功后打开仓库页面的 **Actions** 标签，能看到四条 workflow 自动出现。

### 4.2 双机开发时

两台机器用同一个远端即可：

```bash
# 家里机器
git clone https://github.com/<你>/KomgaNative.git
cd KomgaNative
powershell -NoProfile -ExecutionPolicy Bypass -File tool\bootstrap.ps1 -CheckOnly
```

凭证建议用 Git Credential Manager（Git for Windows 自带）或 SSH key，避免每次输 token。

---

## 5. 怎么看一次运行

1. **Actions** → 左侧选 workflow → 点某次 run。
2. 左侧是 job，点进去是逐步日志（可展开每一步）。
3. 失败时先看**第一个红色步骤的最后 30 行**——90% 的问题都在那里。
4. 跑到一半失败也能看：`Upload golden failures` 这一步在失败时才执行，产物在 run 页面底部 **Artifacts**。
5. 重跑：右上 **Re-run jobs**（可只重跑失败的 job）。

**常见失败与判断**：

| 现象 | 大概率原因 | 处理 |
|---|---|---|
| `golden` 失配，diff 百分比很小 | 字体/平台/Flutter 版本不一致 | 确认 runner 是 windows-latest 且 Flutter 版本 = `.fvmrc`；必要时本地 `dart run tool/ci.dart golden` 重生成 |
| `golden` 失配，**本地却全绿**，diff 只有几个像素（通常是一个数字） | 测试读了系统时钟：基线在本地那天/那个时区烙的，CI 跑 UTC、或者已经隔天 | 把"今天"注入进页面（如 `InsightsScreen(now:)`），黄金图里传固定值。门禁的 `goldens` 步会拦住 `test/golden` 里的 `DateTime.now()` |
| `flutter pub get` 超时 | runner 访问 pub.dev 抖动 | 重跑；持续失败再考虑镜像（但要写进 AGENTS.md，否则本地/CI 不一致） |
| `Building assets for package:sqlite3 failed` / `618 jwt:expired` | `sqlite3` 原生库首次从 GitHub Releases 下载时 CDN 返回过期 JWT | 四条工作流已接入 `.dart_tool/hooks_runner/shared/sqlite3/build` 缓存与 `tool/prefetch_sqlite3.dart`（带退避重试 + GitHub API 回退）；如仍偶发失败可重跑 |
| `Build APK` / `Build iOS` 报 `isn't defined`、`Target of URI hasn't been generated` | 全新 clone 没有 drift 生成物 | 确认该 workflow 在 build 前有 `dart run tool/ci.dart codegen`；本地用干净 worktree 复现 |
| iOS job 报 `not acquired by Runner of type hosted` | GitHub macOS 容量不足，不是代码问题 | 直接 Re-run failed jobs |
| Gradle 下载超时 | 依赖没命中缓存 | 首次必慢；检查 `actions/cache` 的 key 是否因 `pubspec.lock` 变化频繁失效 |
| `Permission denied` / 工作流不出现 | 仓库 Actions 被禁用 | Settings → Actions → General → 允许 |
| macOS job 排队很久 | macOS runner 紧张 | 正常现象，别在 PR 上跑 iOS |

---

## 6. 发版（GitHub Releases）

推 `v*` 标签会触发 `.github/workflows/release.yml`，自动构建**正式签名**的 Android APK（`arm64-v8a` / `armeabi-v7a` / `x86_64` / `universal` + `SHA256SUMS.txt`）并发布到仓库 Releases 页面。

### 6.1 一次性配置：GitHub Actions Secrets

在仓库 **Settings → Secrets and variables → Actions → New repository secret** 中添加以下 4 项：

| Secret 名称 | 说明 |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | 正式 `.jks` 文件的 Base64 编码（Windows PowerShell：`[Convert]::ToBase64String([IO.File]::ReadAllBytes("yomu-release.jks"))`） |
| `ANDROID_KEYSTORE_PASSWORD` | Keystore 密码（`storePassword`） |
| `ANDROID_KEY_ALIAS` | Key 别名（`keyAlias`） |
| `ANDROID_KEY_PASSWORD` | Key 密码（`keyPassword`） |

> `apps/app/android/app/build.gradle.kts` 仅在存在 `apps/app/android/key.properties` 时启用正式签名（显式同时开启 v1 + v2 + v3 签名方案以兼容所有国产 ROM 与墨水屏设备），本地开发与日常 CI 未配置时自动回退 debug 签名；`release.yml` 会在构建前校验 Secrets 并在打包后用 `apksigner` 验签，防止误发 debug 签名包或缺失签名方案。

### 6.2 发布步骤

1. 更新 `apps/app/pubspec.yaml` 的 `version: <semver>+<build>`（`semver` 须与 tag 去掉 `v` 后一致，`build` 须严格递增），并在 `CHANGELOG.md` 顶部补充对应版本段落（`## <semver> (YYYY-MM-DD)`）；`release.yml` 会自动提取该段落写入 GitHub Release 说明与应用内更新弹窗 `update-manifest.json`。
2. 本地跑完门禁与模拟器验证后提交推送到 `main`：
   ```bash
   dart run tool/ci.dart check
   dart run tool/ci.dart install
   ```
3. 打标签并推送：
   ```bash
   git tag -a v0.1.0 -m "Release v0.1.0"
   git push origin v0.1.0
   ```
   - 稳定版（如 `v0.1.0`、`v1.0.0`）会自动标记为 **Latest**，其附带的 `update-manifest.json` 会被 App 稳定版通道通过 `releases/latest/download/update-manifest.json` 零限流拉取；
   - 预发布版（含 `-`，如 `v0.2.0-rc.1`、`v0.2.0-beta.1`）会自动标记为 **Pre-release**，在设置 → 关于中连续点击 5 次「版本」解锁更新通道后，可手动切换到「测试版」通道尝鲜。

### 6.3 分发渠道构建开关（GitHub 版 vs Google Play 版）

应用内自更新功能通过单一编译期开关 `YOMU_ENABLE_SELF_UPDATE` 同时控制 Dart UI/逻辑与 Android 清单权限：

| 分发渠道 | 构建命令 | 行为与权限 |
|---|---|---|
| **GitHub 分发版（默认）** | `flutter build apk --release`（或显式 `--dart-define=YOMU_ENABLE_SELF_UPDATE=true`） | 开启应用内检查更新、Pre-release 通道切换、SHA-256 校验与安装；Gradle 自动合并 `:self_update_permission`（含 `REQUEST_INSTALL_PACKAGES` 与 `FileProvider`） |
| **Google Play 分发版** | `flutter build appbundle --release --dart-define=YOMU_ENABLE_SELF_UPDATE=false` | 完全隐藏自更新 UI 与后台检测；Gradle 自动跳过 `:self_update_permission`，产物清单**不含** `REQUEST_INSTALL_PACKAGES` |

### 6.4 官网下载按钮与发版钩子

官网 <https://yomu.yasai.site> 的主下载按钮不再跳 Release 页面，而是直接下载**最新正式版**的
`arm64-v8a` APK（现代 Android 手机 / 平板 / 墨水屏）；「更多版本」才跳 Releases 页面。
官网是零 JS 静态站，运行期没法询问「最新版本是哪个」，下载地址只能在构建期写死，
所以靠一条发版钩子保持最新：

1. `release.yml` 的 `sync-site` job 在 Release 发布成功后 `gh release download` 取回该版本的
   `update-manifest.json`；
2. `tool/sync_site_release.py` 校验 manifest（四个 ABI 齐全、URL 属于该 tag）后固化成
   `site/release-assets.json`（含 `downloadUrl` 与四个架构的直链）；
3. 内容有变化就 `git commit` 到 `main`（push 冲突自动 rebase 重试 3 次）；
4. `gh workflow run site.yml` 主动触发 Pages 重新发布，并 `gh run watch --exit-status` 等它成功。
   **必须显式 dispatch**：用 `GITHUB_TOKEN` 推的提交不会触发其他 workflow，`site/**` 的
   push 触发在这里不生效。

行为约定：

| 场景 | 结果 |
|---|---|
| 正式版（如 `v0.3.0`） | 钩子把官网按钮切到该版本并重新部署 Pages |
| 预发布（如 `v0.3.0-rc.1`） | 脚本跳过，官网继续指向最新正式版 |
| 重跑更旧的 tag（如已发 `v0.3.0` 后又重跑 `v0.2.9`） | 脚本按版本号比较后跳过，不会把官网拉回旧版本 |
| 站点发布失败 / push 失败 / 找不到新 run | `sync-site` job 变红，并自动开一个「官网下载链接同步失败」issue（已有未关闭的同名 issue 则追加评论） |
| 钩子中途失败 | 官网保持在**上一个正式版**的直链：不是 404，只是版本落后 |

手动补救（issue 正文里也写了）：确认 Release 页上是 Latest → 本地跑
`python tool/sync_site_release.py --manifest <update-manifest.json>` 并提交
`site/release-assets.json` → 在 Actions 里手动触发 Site workflow。

钩子脚本的回归测试在 `tool/tests/`（`python3 -m unittest discover -s tool/tests -p "test_*.py"`），
`ci.yml` 与 `release.yml` 的 gate 都会跑。v0.2.7 的首发就栽在这里：`sync-site` 用**相对路径**
`--out site/release-assets.json` 调用脚本，脚本写完文件后打印日志时对相对路径调用
`relative_to(ROOT)` 抛 `ValueError`，job 变红、文件没提交，官网停在 v0.2.6。

`site/release-assets.json` 是**生成物，不要手改**；它不发布到线上域名，只作为
`tool/site_build.py` 的构建输入（替换 `__ANDROID_ARM64_APK_URL__` 占位符）。`v0.2.6` 是最后一个
手工回填的基线，从 `v0.2.7` 起由发版钩子自动接管；`v0.2.8` 起发版钩子已稳定，正式版发布后
官网按钮会自动指向新版本。

---

## 7. 后续要补的（按优先级）

1. **iOS 正式签名**：用 App Store Connect API Key + `flutter build ipa` 接 TestFlight / App Store。
2. **契约测试**：job 里 `docker run gotson/komga`，跑真实服务器用例（M1）。
3. **分支保护**：Settings → Branches → 要求 `Gate` 与 `Goldens` 均通过才能合并（这也是"CI 当裁判"真正生效的地方）。
