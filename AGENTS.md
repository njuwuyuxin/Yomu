# KomgaNative — Agent 工作契约

> 这份文件是给 AI Agent 看的操作手册。改代码前先读它，不要靠猜。

## 项目是什么

本地优先且兼容 [Komga](https://komga.org) / WebDAV / SMB 的跨平台原生漫画客户端：iOS / Android / Android 墨水屏，阅读体验优先。
技术选型与理由见 `docs/tech-selection.md`，环境搭建见 `docs/environment-setup.md`。

## 命令（唯一入口）

```bash
dart run tool/ci.dart check      # 全量门禁：格式 + 分析 + 分层 + 全部测试
dart run tool/ci.dart fix        # 自动格式化 + dart fix
dart run tool/ci.dart test       # 只跑测试
dart run tool/ci.dart golden     # 重新生成黄金图基线（Windows）
dart run tool/ci.dart install    # 构建 release 装到模拟器（提交前必须跑，见"标准交付流程"）
dart run tool/emulator.dart      # 启动本地 Android 模拟器（可选，见 docs/environment-setup.md §11）
dart run tool/komga.dart start   # 启停本地 Komga 服务器（可选，联调用；stop / status，见 §12）
```

单包测试（更快，改纯逻辑时优先）：

```bash
dart test packages/yomu_reader
dart test packages/yomu_sync
flutter test apps/app
```

## 仓库结构

```
apps/app                     Flutter 应用 `yomu`（唯一可执行目标：android, ios）
packages/yomu_domain         纯 Dart：通用漫画领域模型（零依赖）
packages/yomu_reader         纯 Dart：分页/双页/缩放/卷页几何计算
packages/yomu_sync           纯 Dart：进度 outbox + 多设备对账
packages/yomu_local_archive  纯 Dart：本地 CBZ/ZIP/MOBI/EPUB/TAR 随机访问、文件夹扫描、宽高嗅探与 ComicInfo.xml 解析
packages/komga_api           Komga 服务器专属 REST 传输层、错误模型、URL 构造
packages/yomu_design_system  Yomu 设计 token、三套主题、基础组件
packages/yomu_platform       平台能力抽象（设备形态、墨水屏探测、按键、相册存储与外部文件打开）
tool/ci.dart                 统一校验入口
tool/emulator.dart           本地模拟器启动器（可选，见 docs/environment-setup.md §11）
tool/komga.dart              本地 Komga 启停（可选，联调用，见 §12）
docs/                        选型、环境、spec、ADR
```

## 架构不变量（违反即失败，`ci.dart layers` 会拦）

1. `yomu_domain` / `yomu_reader` / `yomu_sync` / `yomu_local_archive` **不得** import flutter / dio / drift / go_router。
2. `apps/app/lib/src/screens/**` 与 `widgets/**` **不得** import `package:komga_api` 或数据库/DAO 层，只能经 Provider / Repository；`apps/app/lib/src/providers/**` **不得**直接 import `*_database.dart` / `*_dao.dart` / `package:drift/`（仅放行装配根）或 UI/本地化库 `package:material_ui/`、`package:flutter/material.dart`、`package:flutter/widgets.dart`、`app_localizations.dart`（路由与主题除外）。
3. Widget 里不做网络/磁盘/数据库编排；只读 provider 状态 + 采集用户确认/表单 + 派发单个 intent。
4. 业务错误在数据层或 Action 控制器边界统一映射为 `ShelfFailure` / `ActionResult<T>`（`apps/app/lib/src/data/action_result.dart`），UI 只做密封 `switch`，禁止在 `screens/` 与 `widgets/` 捕获 `on Object` / `FileSystemException` / 裸 `Exception` / `SqliteException` / `PlatformException` 或裸 `catch (_)`。
5. 设计数值只能来自 `design_system` 的 token（`AppSpacing` / `AppRadii` / `AppSizes` / `AppMotion` / `AppMaterial` / `AppShadows` / `AppShapes` / `AppTypography`），禁止魔法数字；毛玻璃与触感反馈只能经 `FrostedSurface` / `AppHaptics`（`ci.dart layers` 会拦）。页面里的玻璃控件只用 `GlassHeaderSliver` / `GlassTopBar` / `GlassSurface` / `GlassIconButton` / `GlassBarAction` / `GlassPillButton` / `GlassSegmentedControl` / `GlassSearchField` / `GlassMenuButton`，不要自己拿 `FrostedSurface` 拼标题栏。说明见 `docs/design-system.md`。
6. 断点判断只在 `WindowSizeClass`（一次性），页面内部不要自己判断"是不是平板"。

## 逻辑拆分标准（以认知减负驱动，严禁为规避行数而切文件）

任何一次拆分必须同时通过**三问检验**，否则宁可保持完整高内聚，也不做物理切块：

1. **黑盒接口检验**：拆出单元有显式构造入参和输出契约，不靠 `part of` 或 `mixin on State` 共享宿主私有字段。
2. **独立可测检验**：可脱离原宿主（不 pump 整页、不建整库）单独编写单元测试。
3. **变化轴心检验**：按真实职责边界拆分（纯计算 vs 副作用、状态机 vs 视图渲染、领域编排 vs 持久化、命令执行 vs UI 反馈），而非按行数切半。

硬性语法与规模红线（`tool/ci_checks.dart` 强校验）：
- **禁止新增非生成 `part`**：`part` / `part of` 仅允许用于代码生成（`.g.dart`）和受 Dart 语法约束必须同库的 `sealed class` 子类家族（如 `shelf_failure.dart`）；禁止用 `part` 拆业务类、`State`、`Notifier`、Scanner 或 DAO。
- **禁止自我扩展与状态切块 mixin**：禁止同包内 `extension X on 本包业务类` 绕过封装（更禁止为此公开 `_ref`）；禁止 `mixin _X on State / ConsumerState / Notifier`，复杂 UI 状态改用独立 `ChangeNotifier` / 控制器组合或独立 `StatelessWidget` / `ConsumerWidget`。
- **按逻辑单元算总账**：门禁将「主文件 + 非生成 `part` + 同包自我 `extension`」合并统计（单文件 ≤ 500 行、单类型 ≤ 350 行、单逻辑单元 ≤ 450 行；存量架构债务登记在 `tool/ci_debt_allowlist.dart`，只减不增）。

## 完成定义（DoD）

- [ ] 新增/修改的纯逻辑有单测；边界值（0、越界、未知、RTL、宽页）覆盖到
- [ ] 新增 UI 有黄金图（`apps/app/test/golden/`），并且**用 `read_image` 自查过**
- [ ] 涉及 API 的变更：新端点先加进 `KomgaUrls`（contract_test 会自动覆盖），解析层用 `test/fixtures/` 里的**真实响应**驱动
- [ ] `dart run tool/ci.dart check` 全绿
- [ ] 相关 `docs/` 段落已更新
- [ ] **提交前**已装到模拟器并实际操作验证：`dart run tool/ci.dart install`（见"装到模拟器"）

## 标准交付流程（本地绿 → 设备验证 → 提交推送）

功能开发完成后按这个顺序走，**不要跳步、不要换序**：

1. **本地门禁**：`dart run tool/ci.dart check` 全绿（格式 + 分析 + 分层 + 全部测试 + 黄金图）。
2. **设备验证**：`dart run tool/ci.dart install` 装 release 到模拟器，**实际操作本次改动的路径**。
   验证的是"将要提交的那份代码"——装完又改了代码，必须重跑第 1、2 步。
3. **提交**：`git add` 只加与本次任务相关的文件；工作区里无关的未提交改动不要顺手带上，
   确实有依赖就先单独提交并在回复里说明。
4. **推送**：`git push origin main`，触发 GitHub Actions（CI / Android / iOS）。
5. **不等 CI**：推送成功即可结束本轮，汇报"已推送 + 本地/设备验证结论"。CI 是最后的保险，
   红了再单独修（平台/版本差异只有 CI 能暴露），**不要为了等绿而空转**。

## 装到模拟器（提交前，强制）

第 2 步的细节。每次**代码提交前**都要把 release 包装到正在运行的模拟器上，确认不是"测试绿、启动崩"：

```bash
dart run tool/emulator.dart                    # 没启动先启动（见 docs/environment-setup.md §11）
dart run tool/ci.dart install                  # 构建 release、安装并启动
dart run tool/ci.dart install emulator-5554    # 多设备时显式指定
```

- 装的是 **release**（debug 签名）；命令用 `flutter run --release --no-resident`，
  **保留应用数据**（`flutter install` 会先卸载，每次都清掉登录态/缓存，别用）；
- 至少确认能启动、书架能出内容，并**实际操作本次改动的路径**；转场 / 动画 / 骨架这类
  只看启动看不出来，必要时用 `adb shell screencap` 抓帧确认；
- 纯文档提交可以跳过，但要在最终回复里说明"本次未跑设备"；
- 命令实现在 `tool/ci.dart` 的 `installApp`：不要自己拼 `adb install`（adb 的路径由 Flutter 管理）。

## API 真值规则（重要）

假实现（fake）只能证明"我调用了我以为的方法"，**不能**证明这个方法/字段/语义是真实的。
Komga 的真实行为记录在 `docs/komga-api-verification.md`，已知与 OpenAPI 规格不符的地方至少两处
（`BookDto.number` 实际是 int；`readingDirection` 规格无枚举且默认空串）。

- 不允许在代码注释或文档里写"实测/已验证"，**除非**有对应证据（fixture、契约测试、或该文档里的一行记录）。
- 新增端点：先抓真实响应存进 `packages/komga_api/test/fixtures/`，再写解析与测试。
- 官方规格文件：`test/fixtures/openapi-1.30.1.json`，升级 Komga 版本时同步替换。

## 黄金图约定

- 基线平台：**Windows**（与 CI 的 `windows-latest` 一致）。不要在 Linux/macOS 上 `--update-goldens`，否则整套基线作废。
- 命名：`<页面>@<形态>_<主题>[_text<缩放>].png`，例如 `library@tablet_dark.png`。
- 新增页面必须同时补齐：手机 light、平板 dark、墨水屏 eink 三张（除非该页面在墨水屏不可达）。
- **黄金图里不得读系统时钟**（`DateTime.now()`）：基线会随运行日期/时区漂移，本地绿、CI 红且复现不出来。
  需要"今天"的页面把时钟作为参数注入（如 `InsightsScreen(now:)`），测试里传固定值；门禁的 `goldens` 步会拦。

## 反模式

- 不写 `dynamic`，不 `catch (_)`，不 `print`；业务代码（`apps/app/lib/src/**`）禁止直接调用 `debugPrint()`，统一走 `AppLogger.instance` 并在源头对路径/标签脱敏（`LogSanitizer.redactPath` / `redactLabel`），`ci.dart layers` 会拦。
- `dart run tool/ci.dart analyze` 开启 `--fatal-infos --fatal-warnings`，不得遗留任何 info / warning 告警。
- 不为"以后可能用到"提前抽象：抽象只在出现**第三个**调用点时引入。
- 不新增第三方依赖；确需新增，先在 `docs/adr/` 写清楚理由（含安全边界或商店权限合规评估）。
- 禁止用 `part` / `extension on 本包类` / `mixin on State/Notifier` 规避规模检查；逻辑单元超过 450 行时按真实职责做黑盒组合重构（见「逻辑拆分标准」）。
- 不要为了让测试通过而改断言；基线变更必须能说出"为什么这次渲染变了"。

## CI

三条 workflow 在 `.github/workflows/`，说明见 `docs/ci.md`：

- `ci.yml`（Ubuntu + Windows 并行）：每次 push/PR 自动运行，`gate`（`ubuntu-latest`）跑格式 / 静态分析 / 分层规则 / 全量非黄金测试，`goldens`（`windows-latest`）专跑黄金图基线比对。**本地绿 ≠ CI 绿**（平台 / Flutter 版本差异只会在 CI 暴露），
  但它**不阻塞交付**：本地检查 + 设备验证通过就提交推送，**不必等结果**；CI 红了再单独修。
- `build-android.yml`（Ubuntu）：main 分支 / 手动，产出 release APK；
- `build-ios.yml`（macOS）：push / PR / tag / 手动，编译验证（public 仓库 macOS 免费；转私有需去掉 push/PR 触发）；
- `site.yml`（Ubuntu）：`site/**` 变化时构建官网 artifact 并发布到 GitHub Pages。

改 workflow 后请同步更新 `docs/ci.md` 的流水线表。

## 官网（`site/`）

官网是纯静态站点，线上地址 <https://yomu.yasai.site>，由 `site.yml` 发布到 GitHub Pages。

- 它**不在 pub workspace 里**，`ci.dart check` 不分析它；`site/**` 的改动已加入 `ci.yml` 的
  `paths-ignore`，只触发 `site.yml`。
- 站内链接一律**根绝对路径**（`/assets/…`、`/en/`）：站点在域名根上，而 404 页会在任意深路径下渲染。
- 零 JS、不注册 service worker、不引第三方脚本——这是设计约束，不是偷懒。
- `__VERSION__` / `__SITE_ORIGIN__` / `__ANDROID_ARM64_APK_URL__` 只在构建时替换（版本读
  `apps/app/pubspec.yaml`，域名读 `site.yml` 的 `SITE_ORIGIN`，APK 直链读 `site/release-assets.json`）；
  **不要在 HTML 里手写版本号、域名或 Release 链接**。主下载按钮必须是 APK 直链，`release.yml` 的
  `sync-site` 会在每次正式发版后自动更新 `site/release-assets.json` 并重新发布站点（见 `docs/ci.md` §6.4）。
- 图片派生件由 `python tool/site_assets.py` 从 `docs/assets/` 生成，原图只存 `docs/assets/`（README 在用）。
- 详细约定见 `site/README.md`。

## 当前阶段

核心功能、架构治理（`ARC-01` ~ `ARC-12`）、本地/多源双栖（`LMA-01` ~ `LMA-12`）、网盘远程挂载（`RM-00` ~ `RM-10`、`ERR-01`）、Wi-Fi 局域网传书、诊断日志脱敏与分发合规自更新已完成：
- **本地优先免登录与多源双栖架构（ADR 0008 / 0009 / 0010 / 0016）**：取消开屏强制登录墙，冷启动免登录直达主界面；通过 `SourceRegistry`（`sourceKey` 插件注册表）实现「编目按源清晰分组（单源时隐藏分组栏）+ 首页正在读/阅读器/历史热力图跨源无感汇聚（云端项配低调小云标）」，支持 `CBZ/ZIP/CBR（RAR4/RAR5，仅 Android）/CB7（仅 Android）/PDF/EPUB/MOBI/AZW/CBT` 与散图文件夹流式入库及原位外部目录挂载（Android SAF / iOS Bookmark）、本地收藏集/阅读列表、本地系列合并/拆分/智能整理/元数据编辑/自定义封面以及系统外部文件「用 Yomu 打开」（iOS 端 CBR/CB7 仍未接入原生解码）。
- **网盘与局域网外部目录挂载（WebDAV & SMB，ADR 0012，见 `docs/remote-mount.md`）**：`apps/app/lib/src/data/remote_mount/` 将 WebDAV（纯 Dart：`PROPFIND Depth: 1` BFS、Basic/Digest、302 跨源剥离 `Authorization`、206 防爆、TOFU 证书固定、主备双地址自动切换）与 SMBv2/v3（`yomu/smb` 平台通道，Android 端为纯 JVM `smbj`）统一接入 `CompositeExternalRootsBridge`；配合 `BufferedRangeByteSource`（128 KB 块对齐 LRU）、`RemotePageDiskCache`（复用 `komga_cache.sqlite`）与 `RemoteStagingCache`（`PDF/CBR/CB7` 512 MB LRU 按需暂存）实现流式阅读与按需转存本机离线；凭据隔离在系统钥匙串（`MountCredentialStore`，ADR 0014），断网或枚举不完整时绝不误删已有索引（见 `docs/local-error-handling.md`）。
- **Wi-Fi 局域网传书**：`apps/app/lib/src/data/local/wifi_transfer_server.dart` / `wifi_transfer_security.dart` / `providers/wifi_transfer_provider.dart` 提供内嵌局域网 HTTP 上传服务、PIN 保护与错误尝试锁定、流式接收自动入库与实时传输日志。
- **诊断日志与隐私脱敏**：`apps/app/lib/src/data/logging/`（`AppLogger`、`RollingFileLogSink` 4×256 KB 环形落盘、`LogSanitizer`、`DiagnosticReportService`）提供结构化日志与脱敏 `.txt` 诊断报告分享/复制；业务代码统一经 `AppLogger.instance` 写入，在源头通过 `LogSanitizer.redactPath` / `redactLabel` / `describeError` 剥离本地路径、挂载根名称、凭据与主机地址，并在导出时对 Komga 服务器与已挂载外部根做二次动态擦除。
- **应用内自更新与商店合规隔离（ADR 0015）**：`apps/app/lib/src/config/distribution_config.dart` 与 `apps/app/lib/src/data/update/` 基于单一编译开关 `YOMU_ENABLE_SELF_UPDATE` 同时控制 Dart 更新 UI 与 Android Gradle 条件模块 `:self_update_permission`（隔离 `REQUEST_INSTALL_PACKAGES` 与更新 `FileProvider`）；GitHub 分发版默认启用并强制 SHA-256 校验，Google Play 构建传 `--dart-define=YOMU_ENABLE_SELF_UPDATE=false` 彻底零权限残留（`android_manifest_test.dart` 钉死）。
- **连接与多服务器隔离**：连接流程、TOFU 自签名证书固定（`lib/src/session/`）、统一共享 `komgaSessionProvider` 连接池；凭据与加密密码经 `flutter_secure_storage`（ADR 0014）托管；本地进度、已下载书籍、下载队列、置顶系列、阅读历史与阅读器按系列覆盖全面按 `sourceKey / serverKey` 复合主键分区物理隔离。
- **数据层与离线能力（ADR 0013 三库隔离）**：按限界上下文拆分为 `LibraryRepository`、`CollectionsRepository`、`ReadStatusRepository`、`ReaderRepository`、`LocalCatalogRepository`、`MountedRootsRepository`；物理分离跨源用户阅读资产库 `komga_native.sqlite`（`ProgressDatabase` v9，4 张表：进度 Outbox、置顶、阅读会话、页级书签）、本机/挂载漫画编目库 `local_catalog.sqlite`（`LocalCatalogDatabase` v2，7 张 `local_*` 表 + 元信息表，支持旧库无损幂等迁出）与可再生缓存库 `komga_cache.sqlite`（`HttpCacheDatabase`）。
- **阅读器与 UI**：单页 / 双页 / 条漫纵向滚动（含超长图 `TallImageSliceCache` 分片克隆句柄缓存与自动滚动）、卷页着色器、纯配置值对象 `ReaderConfig`（预设快照与按系列覆盖零漂移）、平板双栏自适应（`WindowSizeClass` 唯一出口）、中英双语 i18n 与 CJK 字体测试回退、阅读统计热力图。
- **自动化门禁（`tool/ci.dart`）**：代码生成 + 格式检查 + 严格静态分析（`--fatal-infos --fatal-warnings`）+ 分层与逻辑单元红线（单文件 ≤ 500 行、单类型 ≤ 350 行、逻辑单元聚合 ≤ 450 行、非生成 `part` / `mixin on State` / `providers/` 直连 DB 或 UI/l10n / UI 裸异常捕获 / 业务直调 `debugPrint` 禁令、零裸 `catch (_)`）+ 黄金图确定性检查 + 全量单测与黄金图基线。

接服务器时注意：网络访问只能出现在 `lib/src/data/` 的 Repository 层，screen/widget 里禁止 `dio` 与直接读写 Store。
新增 API 调用时同步在 `test/support/` 补假实现，保持"可离线测试"；
但**假实现不等于验证**，端点行为必须按上面"API 真值规则"落到 fixture 与契约测试里。

书架与列表层的既有约定（改动前先看）：
- UI 只认 `ShelfFailure`（`lib/src/data/shelf_failure.dart`），不认 `KomgaError`；
- 封面失败必须返回 `null`，绝不让装饰性资源打断整页；
- 失败时**不清空**已有内容（刷新/翻页失败保留旧列表并在局部提示）；
- 新的列表/分页逻辑一律走 `ShelfController` 或通用增量分页器 `PagedListController<T>`（内置 `_generation` 竞态保护与 `page` 递增），不要在页面里自己发请求或用增大 `size` 重拉第 0 页；
- **不要用 `switch (asyncValue) { AsyncError() => … }` 做错误分支**：Riverpod 3 首次加载失败给的是
  `AsyncLoading` + `hasError`（`test/providers/async_value_behavior_test.dart` 钉住了这个行为），
  一律按 `hasError` / `value` 判断。
