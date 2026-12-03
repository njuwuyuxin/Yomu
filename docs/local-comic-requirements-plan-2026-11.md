# 本地漫画导入与通用阅读器：需求规格与架构演进计划（2026-11）

> **输入调研**：[local-comic-competitor-research-2026-11.md](local-comic-competitor-research-2026-11.md)
> **代码基线**：`Yomu`（`KomgaNative`），已完成 `W0`–`W6` 与 `ARC-01`–`ARC-12`（7 包 Workspace、四大限界上下文仓库、`UserDatabase` 多源 `scope` 分区、99 张黄金图基线）。
> **规划口径**：1 人 + AI Agent 协作，每周 5 个工作日；估时已含纯逻辑单测、Widget/黄金图基线、ADR 与模拟器实操验证。
> **估时单位**：S ≤ 1 天；M = 2–3 天；L = 4–5 天。
> **优先级定义**：P0 = 架构解耦与本地可用底线；P1 = 主流格式/高频本地体验（对标 Panels & 可达 & Mihon）；P2 = 进阶策展/墨水屏增强/局域网协议；P3 = 明确不做或远期观察。

---

## 0. 演进总览：我们还缺什么？

### 0.1 现有资产盘点（可直接 100% 复用的核心底座）

得益于 `ARC-01`–`ARC-12` 的解耦治理，当前项目并非推倒重来，以下核心模块已天然具备通用阅读器条件：

1. **阅读器渲染与交互全栈（零 Komga 耦合）**：`packages/komga_reader_engine` 与 `ReaderScreen` 仅依赖 `ReaderRepository` 接口产出 `Book`、`List<PageInfo>` 与 `Uint8List` 页图字节。单页/双页排版、双页铰接书脊卷页着色器、条漫纵向与自动滚动、动态/沉浸取色背景、自动裁纯色边、锁定缩放、5 套点击区预设、音量键/蓝牙翻页器、阅读器内目录、缩略图滑条、保存原图/双页拼图到系统相册、单页分享全部可**零修改直接服务本地漫画**。
2. **多租户数据隔离主键（`scope` 机制已就绪）**：`komga_native.sqlite` 中的 `LocalProgress`、`PinnedSeriesRows`、`ReadingSessions` 以及 `ReaderPrefs` 中的按系列配置覆盖（`seriesOverrides`）和双页分组修正（`spreadFrom`）均已按 `scope`（原 `serverKey`）分区。本地书库只需分配保留分区键 `local://device`，即可**直接复用现有的置顶、阅读历史（`HistoryScreen`）、阅读统计热力图（`InsightsScreen`）与阅读器按系列记忆**。
3. **跨形态与墨水屏设计系统**：`komga_design_system` 液态玻璃组件、平板双栏（`WindowSizeClass`）与墨水屏自动探测降级（`effectiveEinkProvider`）全套就绪。

### 0.2 当前代码库的 6 处“纯 Komga 假设”硬耦合（必须先拆）

| # | 耦合位置 | 当前行为 | 阻碍现象 | 解耦方向 |
|---|---|---|---|---|
| C1 | `lib/src/router.dart` | `SessionDisconnected` 强制重定向至 `/connect` | 无 Komga 服务器的用户连书架都进不去 | 引入“本地模式 / 已连接服务器”联合守卫，允许免登录直入书架 |
| C2 | `lib/src/providers/komga_session_provider.dart` | `requireKomgaSession` 在未连服时直接抛 `StateError` | 下游默认仓库强依赖非空 `KomgaSession` | 按当前激活内容源（`ActiveSource`）动态注入 `Local*Repository` 或 `Komga*Repository` |
| C3 | `lib/src/data/progress/progress_sync_service.dart` | 所有进度变更写入待上传队列（`pendingSeq`）等待 HTTP `PATCH` | 本地书籍没有远程端点，会产生永远冲洗不掉的 pending 记录 | `scope == 'local://device'` 时直接落盘确认（`pendingSeq = null`）并联动更新本地系列已读计数 |
| C4 | `packages/komga_domain/lib/src/entities.dart` | `MediaProfile` 仅有 `divina / epub / pdf / unknown`，默认服务端已转图片 | 客户端无法区分本地 `CBZ / CBR / CB7 / PDF / ImageFolder / ComicEpub` 解码路径 | 领域层新增 `LocalContainerKind`（或扩展媒体描述），阅读器仓库按容器分发解码 |
| C5 | `lib/src/screens/settings_screen.dart` | 未连接服务器时直接隐藏「书架」设置分组 | 纯本地用户无法在设置页调整网格/封面档位 | 书架设置改为全局生效，脱离服务器连接状态 |
| C6 | `lib/src/screens/downloads_screen.dart` | 只管理“从 Komga 整本缓存的书” | 本地用户需要管理“本地挂载目录、沙盒导入占用与 Wi-Fi 传书” | 存储与离线管理拆分为「本地书库管理」与「服务器离线下载」两个清晰分区 |

### 0.3 需要补充的 7 大功能板块与阶段排期

| 阶段 | 周期估算 | 核心目标 | 需求数 | 里程碑门禁 |
|---|---|---|---|---|
| **L0 架构破壁与双栖底座** | 1.5 周 | 免登录进入 App、本地/Komga 内容源切换、本地 SQLite 目录表与四大本地 Repository 骨架 | 4 | **G0**：不配服务器可正常浏览空本地书架、进设置、看统计；现有 Komga 全量测试零回归 |
| **L1 本地 MVP（核心导入与主流格式）** | 2.5–3 周 | `CBZ/ZIP/CBT` 随机流式读取（含魔数与中文/日文乱码容错）、图片文件夹、纯图漫画 `EPUB`、沙盒导入 + 外部目录挂载（SAF / iOS Bookmark）、`ComicInfo.xml`、智能分卷聚合、宽封裁半 | 9 | **G1（本地 MVP 可发布）**：覆盖 80%+ 本地漫画场景，1GB CBZ 秒开不解压落盘 |
| **L2 全格式攻坚与无线传书** | 2–2.5 周 | 原生 `PDF` 按需光栅化与大纲、`CBR (RAR4/RAR5)` 与 `CB7 (7z)`、加密压缩包密码弹窗与记忆、内置局域网 **HTTP Wi-Fi 拖拽传书**、嵌套压缩包识别 | 6 | **G2（格式大满贯）**：主流漫画归档格式全兼容，跨 PC/Mac 免数据线无线传书闭环 |
| **L3 本地策展与扫图阅读增强** | 2.5–3 周 | 本地收藏集/阅读列表离线 CRUD、系列合并/拆分与元数据编辑、自定义封面、**宽幅合扫页自动切分 + 竖屏临时合页**、**超长条漫分片渲染**、**墨水屏对比度/去底灰滤镜**、单本内嵌目录与书签、本地 FTS 搜索 | 8 | **G3（完整商业级体验）**：本地管理与扫图阅读体验全面看齐 Panels + 可达 + KOReader |
| **L4 局域网文件协议与生态互通** | 2 周（可选） | `WebDAV` Range 流式直读与缓存、`SMB` 局域网共享、导出 `ComicInfo.xml`、备份升级、iPadOS 拖拽与多窗口 | 5 | **G4（发烧友扩展）**：无 Komga 的纯 NAS（飞牛/群晖/Mac 共享）用户也能流式阅读 |

- **MVP 交付（L0 + L1）**：约 **4–4.5 周**（13 项需求），立刻让 App 成为体验完整的跨平台本地漫画阅读器。
- **标准完整版（L0 – L3）**：约 **8.5–10 周**（27 项需求）。

---

## 1. 架构演进与技术方案设计

### 1.1 Workspace 多包边界扩展（严守 `AGENTS.md` 不变量）

```
packages/
  komga_domain/          # 纯 Dart：扩展 ContentSource、LocalContainerKind、BookChapter、PageBookmark
  komga_local_engine/    # [新增] 纯 Dart：容器魔数嗅探、ZIP/TAR/EPUB 随机流式解析、自然排序、
                         #        GBK/Shift-JIS 文件名解码、ComicInfo.xml 与 OPF 解析、文件名卷号推断
  komga_reader_engine/   # 纯 Dart：新增宽页切分虚拟页映射（splitWidePages）、长图分片几何（tileSlices）
  komga_platform/        # Flutter 原生通道扩展：
                         #   1. 目录持久化授权（Android SAF DocumentTree + FD 读取 / iOS Security-Scoped Bookmark）
                         #   2. 原生 PDF 页面光栅化与大纲提取（Android PdfRenderer / iOS PDFKit）
                         #   3. 可选原生归档桥（RAR5 / 7z C/C++ FFI 或平台解包流）
```

**分层铁律（同步写入 `tool/ci_checks.dart`）**：
- `packages/komga_local_engine` 属于 `_purePackages`，**严禁** import `flutter`、`dio`、`drift`、`go_router`；只接收抽象的随机字节源接口 `RandomAccessByteSource`（`length()` + `readRange(offset, count)`），从而可在纯内存单测中毫秒级验证 2GB 大包边界、伪后缀、乱码文件名与损坏压缩包。
- `apps/app/lib/src/screens/**` 与 `widgets/**` **严禁**直接碰 `dart:io` 文件句柄、压缩包解码器或 SQLite DAO，一律经四大限界上下文 Repository 访问。

### 1.2 内容源模型与免登录会话状态机

将原先二元的“未连 Komga / 已连 Komga”升级为支持纯本地、单服务器、多源并存的 `WorkspaceSource`：

- **本地书库源**：固定常驻源 `LocalSource(scope: 'local://device')`，安装即就绪，永远在线，无需鉴权。
- **远程 Komga 源**：`0..N` 台已保存的 `StoredServer(scope: server.address.baseUrl)`。
- **激活源与引导逻辑**：
  - 首次安装启动页（或连接页）：提供双主入口——**「浏览本地漫画（免登录）」** 与 **「连接 Komga 服务器」**；一旦用户选择本地模式，持久化 `allowLocalWithoutServer = true`，后续冷启动直接进首页，不再拦截到 `/connect`；
  - 书架左上角（手机）或侧边栏顶部（平板 `ShelfSideRail`）提供轻量 **「书源切换胶囊」**（`本地书库` / 各台 `Komga 服务器`），切换书源时四大 Repository Provider 自动响应式重绑定到对应实现；
  - 「正在读（Reading Now）」首页支持展示当前激活源的在读书籍，并可选开启“合并展示本地与当前服务器的最近阅读”。

### 1.3 本地数据库 Schema 设计（扩展 `komga_native.sqlite`）

本地漫画的书目索引、用户手动修改过的元数据、本地收藏集均属于**不可再生用户资产**（清空 HTTP 缓存绝不能丢失），因此统一建在用户库 `UserDatabase`（原 `ProgressDatabase`）中，缩略图文件单独存放在 `${ApplicationSupportDirectory}/local_covers/`：

| 表名 | 核心字段 | 说明 |
|---|---|---|
| `LocalRoots` | `id`, `kind` (`sandbox` / `externalTree`), `displayName`, `uriOrPath`, `bookmarkToken`, `addedAt`, `lastScanAt`, `status` | 管理的根目录（内置沙盒目录 + 用户挂载的多个外部目录） |
| `LocalSeriesRows` | `id`, `rootId`, `title`, `titleSort`, `folderRelPath`, `readingDirection`, `summary`, `authorsJson`, `publisher`, `releaseYear`, `tagsJson`, `coverPath`, `customCoverLocked`, `metadataLocked`, `booksCount`, `createdAt`, `updatedAt` | 本地系列表；`metadataLocked = true` 的字段在重扫文件时不被文件元数据覆盖 |
| `LocalBookRows` | `id`, `seriesId`, `rootId`, `relPath`, `uriOrPath`, `containerKind`, `name`, `number`, `numberSort`, `pagesCount`, `sizeBytes`, `fileMtimeMs`, `coverPath`, `hasPassword`, `missing`, `createdAt`, `updatedAt` | 本地单册/单话表；按 `(rootId, relPath)` 唯一标识，通过 `sizeBytes + fileMtimeMs` 判定增量扫描跳过 |
| `LocalBookPagesMeta` | `bookId`, `pageNumber`, `entryName`, `width`, `height`, `isDoubleSpread`, `isIgnored`, `chapterTitle` | 首次打开或后台扫描缓存的页级尺寸、章节锚点与屏蔽标记，避免每次打开重扫全包 |
| `LocalCollections` / `LocalCollectionItems` | `id`, `name`, `ordered`, `createdAt`, `updatedAt` + `(collectionId, seriesId, position)` | 纯本地收藏集，完整实现 `CollectionsRepository` 接口 |
| `LocalReadLists` / `LocalReadListItems` | `id`, `name`, `summary`, `ordered`, `createdAt`, `updatedAt` + `(readListId, bookId, position)` | 纯本地阅读列表（跨系列追漫单） |
| `PageBookmarks` | `scope`, `bookId`, `page`, `note`, `createdAt` | 通用页级书签表（本地与 Komga 书籍均可打书签！） |

### 1.4 新增依赖与原生实现策略（遵循 ADR 准入制）

本仓库严禁随意引入第三方包，本地化演进所需的最小依赖清单与选型理由如下（实施前逐一立项 `docs/adr/0008+`）：

| 能力域 | 推荐方案 | 备选方案 | 选型理由 |
|---|---|---|---|
| **ZIP / CBZ / CBT / EPUB 容器读取** | `package:archive`（纯 Dart，`InputFileStream` 随机偏移读取） | 原生 `libarchive` | 纯 Dart 零原生编译负担，支持 `InputFileStream` 只读 Central Directory 按条目流式解压，天然跨平台且便于无头单测 |
| **`ComicInfo.xml` 与 `OPF` 解析** | `package:xml`（纯 Dart 标准库级生态） | 手写正则（禁止，XML 实体/命名空间易崩） | 稳定解析 `ComicInfo.xml`、EPUB `container.xml`/`content.opf`/`toc.ncx` |
| **GBK / Shift-JIS 文件名解码** | `komga_local_engine` 内置精简码表或原生 `Charset` / `CFStringConvertEncoding` 通道 | 第三方大型编码包 | 仅压缩包 Entry 文件名（几十字节）在 `utf8.decode` 失败时回退调用平台系统编码转换，体积零增长 |
| **外部目录挂载与文件选择** | 扩展自有薄插件 `packages/komga_platform`（Android `ACTION_OPEN_DOCUMENT_TREE` + `ContentResolver` 游标 + `ParcelFileDescriptor`；iOS `UIDocumentPickerViewController` + `bookmarkData`） | `file_picker` + `dir_picker` | 社区 `file_picker` 官方已明确拒绝支持 iOS Security-Scoped Bookmark 持久化（Issue #2037）；自写约 200 行 Kotlin + 200 行 Swift 即可同时拿到持久化权限与高速随机读文件描述符 `FD` |
| **PDF 按需光栅化** | 扩展自有薄插件 `packages/komga_platform` 调用系统内置 **Android `android.graphics.pdf.PdfRenderer` + iOS `PDFKit`** | `pdfrx`（内置 PDFium 二进制） | 系统内置引擎 **APK/IPA 体积增量为 0 MB**，天然兼容现有的“按页输出位图”阅读管线；若后续发现加密 PDF 需求强烈再通过 ADR 评估切换 `pdfrx` |
| **CBR (RAR4/RAR5) 与 CB7 (7z)** | 基于 Dart `ffi` 绑定轻量静态编译 `libarchive`（或 `unarr` + `7z` C SDK），封装为独立包 | 仅支持 CBZ | 纯 Dart 无法解码专有 RAR5 算法；通过单 C 动态库 `libarchive` 可一次性统一吃下 `RAR4 / RAR5 / 7z /加密 ZIP / 加密 RAR` |

---

## 2. 需求总表（L0 – L4，共 32 项）

| 阶段 | ID | 需求名称 | 优先级 | 估时 | 前置依赖 |
|---|---|---|---|---|---|
| **L0** | `LOC-01` | 免登录启动守卫与「本地 / 服务器」双栖会话状态机 | P0 | M | — |
| **L0** | `LOC-02` | 内容源切换器（本地书库 ↔ 多台 Komga 服务器）与设置页解耦 | P0 | M | `LOC-01` |
| **L0** | `LOC-03` | 本地书目 SQLite 表结构（`UserDatabase` 迁移）与四大 `Local*Repository` 骨架 | P0 | M | `LOC-01` |
| **L0** | `LOC-04` | 纯本地阅读进度直写（免 Outbox 堆积）与本地「正在读 / 下一卷」推导 | P0 | S–M | `LOC-03` |
| **L1** | `LOC-05` | 抽象随机字节源 `RandomAccessByteSource`、文件头魔数嗅探与自然排序器 | P0 | M | — |
| **L1** | `LOC-06` | `CBZ / ZIP / CBT` 中央目录按需流式解压与 `GBK / Shift-JIS` 文件名容错 | P0 | M | `LOC-05` |
| **L1** | `LOC-07` | 图片文件夹（含多级目录与 `.nomedia` 防污染相册）容器支持 | P0 | S | `LOC-05` |
| **L1** | `LOC-08` | 漫画型 `EPUB`（固定版式/纯图）解析：`OPF` 阅读顺序、`RTL` 方向与内嵌目录提取 | P1 | M | `LOC-06` |
| **L1** | `LOC-09` | 沙盒托管导入：系统多选文件导入、iOS「文件」App 共享目录暴露与系统 `Open In` 关联 | P0 | M | `LOC-03`, `LOC-06` |
| **L1** | `LOC-10` | 外部目录原位挂载：Android SAF 持久化目录树与 iOS Security-Scoped Bookmark | P0 | L | `LOC-03` |
| **L1** | `LOC-11` | 后台增量扫描器、智能系列/分卷自动聚合与缺失文件/iCloud 卸载状态检测 | P0 | L | `LOC-09`, `LOC-10` |
| **L1** | `LOC-12` | `ComicInfo.xml`（v2.0/v2.1）解析器：元数据、日漫 `RTL` 方向与页级属性映射 | P1 | M | `LOC-06` |
| **L1** | `LOC-13` | 本地封面缩略图异步生成、磁盘缓存与日漫宽封面（封底+封面）自动裁半 | P1 | M | `LOC-11` |
| **L2** | `LOC-14` | 原生 `PDF` 阅读支持：按视口/缩放倍率动态光栅化、页尺寸提取与 PDF 大纲目录 | P1 | M–L | `LOC-03` |
| **L2** | `LOC-15` | `CBR (RAR4 / RAR5)` 与 `CB7 (7z)` 原生 FFI 随机/流式解码支持 | P1 | L | `LOC-05` |
| **L2** | `LOC-16` | 加密压缩包与加密 PDF 密码输入弹窗、中文密码编码尝试与钥匙串按书记忆 | P1 | M | `LOC-06`, `LOC-15` |
| **L2** | `LOC-17` | 内置局域网 **HTTP Wi-Fi 传书服务**（电脑浏览器拖拽上传文件/文件夹、进度与可选密码） | P1 | M–L | `LOC-09`, `LOC-11` |
| **L2** | `LOC-18` | 嵌套压缩包（合集包内含多卷 `CBZ/CBR`）导入拆包或透明挂载策略 | P2 | M | `LOC-06`, `LOC-15` |
| **L2** | `LOC-19` | 本地存储与书库管理中心（挂载源状态、重扫、孤立封面清理、权限失效重授权） | P1 | M | `LOC-10`, `LOC-11` |
| **L3** | `LOC-20` | 宽幅合扫页自动切分（Split Wide Pages，按 `RTL/LTR` 拆两页）+ **竖屏长按临时合页** | P1 | M–L | — |
| **L3** | `LOC-21` | 超高条漫长图（> 4096px）自动分片解码绘制（防 GPU 纹理越界黑屏与 OOM） | P1 | M | — |
| **L3** | `LOC-22` | 漫画图像增强滤镜：对比度 / Gamma / **去底灰漂白（White Threshold）** / 灰阶（含墨水屏预设） | P1 | M | — |
| **L3** | `LOC-23` | 单本书内部多章节目录（EPUB `TOC` / PDF Outline / 压缩包子文件夹 / `ComicInfo` 书签）与页级书签 | P1 | M | `LOC-08`, `LOC-12`, `LOC-14` |
| **L3** | `LOC-24` | 本地收藏集与阅读列表离线 CRUD（无缝对接现有「收藏」Tab 与批量栏） | P1 | M | `LOC-03` |
| **L3** | `LOC-25` | 本地书目策展与元数据编辑（修改标题/卷号/方向/标签、手动**合并系列 / 拆出单本**） | P1 | M–L | `LOC-03`, `LOC-11` |
| **L3** | `LOC-26` | 自定义系列/书籍封面（相册选图 + 阅读器菜单「将当前页设为封面」） | P2 | S–M | `LOC-13` |
| **L3** | `LOC-27` | 本地书架「按文件夹树浏览」模式 + SQLite FTS5 离线全文检索与标签分面筛选 | P1 | M | `LOC-03`, `LOC-11` |
| **L4** | `LOC-28` | `WebDAV` 远程目录挂载与 ZIP Range 流式阅读（支持内外网双地址切换） | P2 | L | `LOC-05`, `LOC-06` |
| **L4** | `LOC-29` | `SMB (v2/v3)` 局域网共享浏览、按需下载导入与流式读取 | P2 | L | `LOC-05` |
| **L4** | `LOC-30` | 应用内本地文件物理删除、批量重命名与汉化组插播页（`Ignore Page`）手动屏蔽 | P2 | M | `LOC-10`, `LOC-23` |
| **L4** | `LOC-31` | 本地元数据导出写回 `ComicInfo.xml` 及备份协议 v2（含本地收藏集与元数据修正） | P2 | M | `LOC-12`, `LOC-25` |
| **L4** | `LOC-32` | iPadOS 分屏拖拽导入（Drop Target）与多窗口阅读适配 | P2 | M | `LOC-09` |

---

## 3. 详细需求规格与验收标准

### 3.1 阶段 L0：架构破壁与双栖底座

#### `LOC-01` 免登录启动守卫与「本地 / 服务器」双栖会话状态机
- **现状**：`router.dart:43` 在 `SessionDisconnected` 时强制跳转 `/connect`，无服务器用户被锁死在登录表单。
- **需求**：
  1. `ConnectionScreen` 升级为双入口欢迎/连接页：保留服务器连接表单，底部/顶部提供醒目的次要主动作 **「仅使用本地书库（稍后也可在设置中添加服务器）」**。
  2. `AppSettings` 新增 `localModeEnabled`（布尔）与 `activeSourceKey`（`'local://device'` 或服务器 `id`）。
  3. `router.dart` 守卫规则改为：仅当 `!localModeEnabled && session is SessionDisconnected` 时重定向至 `/connect`；若已开启本地模式，冷启动即使没有任何保存的服务器也直接进入 `/reading` 或 `/library`。
- **验收**：清空应用数据首次启动 → 点击「仅使用本地书库」→ 顺利进入主界面五个 Tab 且无任何未捕获异常；杀进程冷启动直接进主界面；黄金图新增双入口连接页基线。
- **估时**：M（1.5 天）。

#### `LOC-02` 内容源切换器与设置页解耦
- **现状**：`requireKomgaSession` 未连接即抛异常；`SettingsLibrarySection` 在未连服时隐藏。
- **需求**：
  1. 定义密封类型 `ActiveContentSource`：`LocalContentSource` 与 `KomgaContentSource(StoredServer)`。
  2. 在书架页顶栏（窄屏标题旁胶囊下拉）与平板左栏 `ShelfSideRail` 顶部增加 **内容源切换器**：显示「本机书库」+ 所有已配置的 Komga 服务器 +「添加服务器 / 导入本地漫画」快捷项。
  3. 移除 `SettingsScreen` 中“未连接服务器隐藏书架组”的限制，书架视图设置对本地与远程统一生效。
- **验收**：在「本机书库」与两台模拟 Komga 服务器间来回切换，书架、收藏集、搜索结果各自干净隔离、零串库；未配任何服务器时设置页全部常规分组正常交互。
- **估时**：M（2 天）。

#### `LOC-03` 本地书目 SQLite 表结构与四大 `Local*Repository` 骨架
- **需求**：
  1. `UserDatabase` 升级 `schemaVersion`，创建 `LocalRoots`、`LocalSeriesRows`、`LocalBookRows`、`LocalBookPagesMeta`、`LocalCollections`、`LocalReadLists` 等表，编写无损迁移测试。
  2. 实现 `LocalLibraryRepository`、`LocalCollectionsRepository`、`LocalReadStatusRepository`、`LocalReaderRepository`，在 `activeSourceProvider` 为 `LocalContentSource` 时自动注入给既有 UI Provider。
  3. 本地空书架展示专属空态引导卡片，主导入按钮先打开「选择导入方式」面板（导入文件 / 导入漫画文件夹 / Wi-Fi 传书），并给出本地书库管理中心入口（挂载外部目录），避免首次使用者误以为只能选单个文件。
- **验收**：Drift 迁移单测覆盖旧库升级；本地模式下四个 Repository 的分页、空值、404 返回 `null` 契约与 `Komga*Repository` 100% 一致；补齐本地书架空态黄金图（phone/tablet/eink）。
- **估时**：M（2.5 天）。

#### `LOC-04` 纯本地阅读进度直写与本地「正在读 / 下一卷」推导
- **现状**：`ProgressSyncService` 会为每次翻页生成 `pendingSeq` 并尝试联网上传。
- **需求**：
  1. 当 `scope == 'local://device'` 时，`ProgressStore.recordLocal` 直接写入最新页码与 `completed` 状态并将 `pendingSeq` 置为 `null`（永不入远程上传队列），同时在同一事务内重算 `LocalSeriesRows` 的已读卷数。
  2. `LocalLibraryRepository.ondeck()` 本地实现：优先按 `LocalProgress.updatedAt` 倒序取在读中的本地书籍（`IN_PROGRESS`），并自动为每个最近阅读但刚读完某卷的系列推导出按 `numberSort` 紧邻的**下一本未读卷（Up Next）**，体验与 Komga `ondeck` 完全对齐！
- **验收**：离线读本地第 1 卷到第 5 页 →「正在读」大卡立即显示该系列与 `Vol. 1 · p. 5/24`；读完第 1 卷末页 →「正在读」自动浮现 `Vol. 2`；阅读会话照常计入 `ReadingSessions` 与 `Insights` 热力图。
- **估时**：S–M（1.5 天）。

---

### 3.2 阶段 L1：本地 MVP（核心导入与主流格式）

#### `LOC-05` 抽象随机字节源 `RandomAccessByteSource`、文件头魔数嗅探与自然排序器
- **需求**：
  1. 在 `packages/komga_local_engine` 定义平台无关的 `RandomAccessByteSource`（支持本地 `RandomAccessFile`、内存 `Uint8List`、Android SAF `FileDescriptor` 以及未来的 HTTP Range 流）。
  2. **魔数嗅探（`sniffContainerKind`）**：读取文件头前 16 字节识别真实容器：
     - `50 4B 03 04` / `50 4B 05 06` → ZIP 系（进一步检查首条目 `mimetype == application/epub+zip` 区分 `EPUB` 与 `CBZ`）；
     - `52 61 72 21 1A 07 00` → `RAR4`；`52 61 72 21 1A 07 01 00` → `RAR5`；
     - `37 7A BC AF 27 1C` → `7Z`；`25 50 44 46` (`%PDF`) → `PDF`；`ustar`（偏移 257）→ `TAR/CBT`。
     - 即使文件后缀被误改为 `.cbr` 也能正确按 ZIP 打开！
  3. **自然排序器（`compareNaturalPath`）** 与垃圾条目过滤器：确保 `Ch2/p2.jpg < Ch2/p10.jpg < Ch10/p1.jpg`，自动剔除 `__MACOSX/`、`._*`、`.DS_Store`、`Thumbs.db`、`.nomedia` 及非图片文件。
- **验收**：纯 Dart 单测覆盖全部魔数、伪后缀样本、`1/2/10/100` 混合中英文路径自然排序、全隐藏垃圾包边界。
- **估时**：M（2 天）。

#### `LOC-06` `CBZ / ZIP / CBT` 中央目录按需流式解压与文件名乱码容错
- **需求**：
  1. 基于 `archive` 的 `InputFileStream` 只解析 ZIP 末尾 Central Directory 建立页索引表，**绝不在打开书籍或扫描书库时把整个压缩包解压到磁盘**；单页读取在后台 `Isolate` 中按 Entry 偏移解压对应图片字节返回 `Uint8List`，接入 `LocalReaderRepository` 的 64 页内存 `ByteLruCache` 与 `ReaderPreloader` 预取管线。
  2. **非 UTF-8 文件名回退解码**：当 ZIP General Purpose Bit 11（UTF-8 标志）未置位且字节序列非合法 UTF-8 时，按字符集特征依次尝试 `Shift-JIS` 与 `GBK / GB18030` 解码，彻底消灭老日漫/汉化包内路径乱码导致的章节顺序错乱。
  3. 同步支持未压缩 `CBT / TAR` 漫画归档。
- **验收**：构造 500 页模拟大体积 ZIP（验证打开索引耗时 < 50ms、翻第 400 页不解压前 399 页）；单测覆盖 Shift-JIS 日文文件名与 GBK 中文文件名 ZIP 样本。
- **估时**：M（2.5 天）。

#### `LOC-07` 图片文件夹（含多级目录与 `.nomedia`）容器支持
- **需求**：
  1. 支持将包含图片序列（`jpg/jpeg/png/webp/gif/bmp/avif/heic`）的文件夹直接识别为一本书（单话/单卷）。
  2. 在 Android 应用托管目录及拥有写权限的挂载目录下，可一键写入 `.nomedia` 空文件，防止几万张漫画内页污染用户系统相册（对标 Mihon 最佳实践）。
- **验收**：导入/挂载含 3 话图片子文件夹的系列，正确识别为 1 个系列、3 本书，阅读翻页与预取正常。
- **估时**：S（1 天）。

#### `LOC-08` 漫画型 `EPUB`（固定版式 / 纯图）解析支持
- **背景**：Kobo、BookWalker 及中文圈 Kmoe / Vol.moe 导出的正版/精排日漫大量采用纯图 EPUB（每个 XHTML 包裹一张全屏图片）。
- **需求**：
  1. 解析 `META-INF/container.xml` 定位 `.opf` 文件：
     - 读取 `<metadata>`：`dc:title`、`dc:creator`、`dc:publisher`、`dc:description`、`dc:subject`、Calibre/EPUB3 `belongs-to-collection`（系列名）与 `group-position`（卷号）；
     - 读取 `<spine page-progression-direction="rtl|ltr">` 自动设定阅读方向；
     - 遍历 `<spine>` 指向的 XHTML/SVG 页面，提取其中引用的主图资源路径映射为有序 `PageInfo` 序列（跳过版权纯文字页或无图页）；
     - 若检测到整本 EPUB 的 `<spine>` 中有效图片页少于 3 张且以长段落文本为主，抛出明确的结构化错误提示：「当前文件为纯文字电子书，Yomu 专注于漫画与画集阅读」（对齐 Panels 诚实边界）。
  2. 解析 `toc.ncx` 或 EPUB3 `nav.xhtml` 提取单行本内部话次目录，存入 `LocalBookPagesMeta` 供阅读器目录跳转。
- **验收**：使用标准固定版式 RTL 日漫 EPUB 夹具与纯文字小说 EPUB 夹具做单测，断言页序、RTL 方向、系列卷号、内嵌章节目录与纯文字拦截提示全部精准。
- **估时**：M（2.5 天）。

#### `LOC-09` 沙盒托管导入：多选文件导入、iOS「文件」App 暴露与 `Open In` 关联
- **需求**：
  1. **应用内文件导入**：点击「导入漫画文件」调起系统文件选择器（支持多选 `.cbz/.zip/.cbr/.rar/.cb7/.7z/.cbt/.pdf/.epub`），异步拷贝至应用沙盒书库目录并触发增量入库，底部或通知条展示导入进度。
  2. **iOS `Files.app` 与 Finder 数据线直通**：在 `apps/app/ios/Runner/Info.plist` 开启 `UIFileSharingEnabled = true` 与 `LSSupportsOpeningDocumentsInPlace = true`；应用启动及从后台切回前台（`AppLifecycleState.resumed`）时自动轻量校验沙盒 `Documents/Comics` 目录变更并增量索引——用户直接从电脑 Finder 或系统「文件」App 拖进来的文件夹自动变成书架系列！
  3. **系统「用 Yomu 打开 / 分享到 Yomu」**：在 `AndroidManifest.xml` 与 iOS `CFBundleDocumentTypes` 注册上述漫画扩展名与 MIME 类型，从微信、QQ、Safari、网盘 App 点击“用其他应用打开”选 Yomu，自动入库并可选立即打开阅读。
- **验收**：模拟器实测通过系统文件选择器批量导入 3 本漫画入库并打开阅读；验证前后台切换自动发现沙盒目录新增文件。
- **估时**：M（2.5 天）。

#### `LOC-10` 外部目录原位挂载：Android SAF 持久化树与 iOS Security-Scoped Bookmark
- **需求**：
  1. **Android 端（`packages/komga_platform`）**：
     - 调起 `Intent.ACTION_OPEN_DOCUMENT_TREE` 选定文件夹，调用 `takePersistableUriPermission` 持久化读（及可选写）权限；移除目录时调用 `releasePersistableUriPermission` 释放配额；
     - **严禁使用慢速的 `DocumentFile.listFiles()` 逐个反射遍历**：必须基于 `DocumentsContract.buildChildDocumentsUriUsingTree` 批量查询游标列（`DOCUMENT_ID, DISPLAY_NAME, MIME_TYPE, SIZE, LAST_MODIFIED`），确保 3,000 本漫画目录枚举在 1 秒内完成；
     - 读取文件内容通过 `ContentResolver.openFileDescriptor(uri, "r")` 获取底层 `ParcelFileDescriptor` 实现随机偏移 `pread`，**零临时文件拷贝**；
     - 挂载引导弹窗显式说明 Android 11+ 系统规则（不可直接选内部存储根目录或 `Download` 根目录，引导选择 `Comics` 等子目录）。
  2. **iOS 端（`packages/komga_platform`）**：
     - 调起 `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`（不拷贝模式），生成 `bookmarkData` 持久化到 `LocalRoots`；
     - 每次访问与冷启动恢复时解析 Bookmark、处理 `bookmarkDataIsStale` 自动刷新令牌，并配对管理 `startAccessingSecurityScopedResource()` / `stopAccessingSecurityScopedResource()` 引用计数。
- **验收**：在 Android 模拟器挂载外部目录（含 10+ 本漫画），不复制原文件直接完成建库与翻页；杀进程重启后无需重新授权即可继续打开阅读。
- **估时**：L（4 天）。

#### `LOC-11` 后台增量扫描器、智能系列/分卷自动聚合与云端卸载感知
- **需求**：
  1. **增量扫描引擎**：对比 `(relPath, sizeBytes, fileMtimeMs)`——未变更的文件 0 I/O 跳过；新增/修改文件入队解析元数据与封面；物理路径消失的文件标记为 `missing = true`（**保留已读进度与历史**，若用户重新插上移动硬盘或恢复路径可自动重连，直到用户在管理页确认清理）。
  2. **智能系列聚合规则（解决 Mihon 二级目录死板痛点）**：
     - 若压缩包/EPUB 内含显式系列名（`ComicInfo` `<Series>` 或 OPF `belongs-to-collection`），优先按该系列名归组；
     - 否则若文件位于挂载根目录的子文件夹下（如 `迷宫饭/Vol.01.cbz`），以父文件夹名 `迷宫饭` 作为系列名；
     - 若挂载根目录下直接平铺多个文件（如 `[汉化组] 葬送的芙莉莲 第01卷.cbz`、`[汉化组] 葬送的芙莉莲 第02卷.cbz`），剥离前缀括号与卷话号后缀，若同前缀匹配 ≥ 2 本则自动聚合为同名系列，单本独立文件归为单册系列。
  3. **iOS iCloud Drive 卸载感知**：扫描遇到 `.icloud` 占位文件（或 `NSURLUbiquitousItemDownloadingStatusNotDownloaded`）时，记录书目但不强拉整书，UI 书行显示云端未下载角标，点击阅读时触发系统按需下载并展示进度。
- **验收**：纯逻辑单测覆盖 15+ 种真实杂乱目录树与中英日命名格式（`v01`、`第01话`、`12.5`、`番外`、平铺单行本、三级作者目录）的聚合准确性，以及重扫幂等性与 `missing` 恢复。
- **估时**：L（4 天）。

#### `LOC-12` `ComicInfo.xml`（v2.0 / v2.1）全量解析器
- **需求**：
  1. 大小写不敏感匹配压缩包内 `ComicInfo.xml`；完整解析 `Series`、`Title`、`Number`、`Volume`、`Summary`、`Writer`/`Penciller`（合并进 `Series.authors`）、`Publisher`、`Year`/`Month`/`Day`、`Genre` + `Tags`、`Manga`（`YesAndRightToLeft` → `ReadingDirection.rightToLeft`）。
  2. 解析 `<Pages>` 数组：提取 `Type="FrontCover"` 指定封面页索引、`DoublePage="true"` 跨页标记、`Type="Delete"|"Deleted"` 默认跳过标记与 `Bookmark` 章节名。
- **验收**：使用 Anansi Project v2.0 与 v2.1 标准 XML 样本及畸形缺字段 XML 样本跑单测，100% 容错不崩。
- **估时**：M（2 天）。

#### `LOC-13` 本地封面缩略图异步生成与「日漫宽封面自动裁半」
- **需求**：
  1. 后台低优先级队列提取每本书封面页（优先目录内 `cover.jpg/png/webp`，其次 `ComicInfo` `FrontCover` 页，最后第 1 页），降采样解码至宽 `360px` 编码保存至 `local_covers/{bookId}.jpg`；系列封面默认取第 1 卷封面（或系列目录 `cover.*`）。
  2. **宽封面智能裁半（设置可开关，默认开启）**：当封面原图宽高比 `w / h > 1.35`（典型单行本连体封皮：封底+书脊+封面）时，若该书为日漫 `RTL` 则自动裁取右侧 `48%` 区域作为书架封面，欧美漫 `LTR` 裁取左侧 `48%` 区域，告别书架封面被压扁或露封底！
- **验收**：单测验证普通竖版封面不裁、RTL 宽封裁右半、LTR 宽封裁左半；书架快速滚动 100 个本地系列帧率稳定无卡顿。
- **估时**：M（2 天）。

**L1 阶段出口（本地 MVP）**：完成以上 13 项后，`dart run tool/ci.dart check` 全绿，模拟器实测免登录挂载文件夹 + 导入 CBZ/EPUB/图片文件夹 + 阅读进度/历史/统计全链路跑通！

---

### 3.3 阶段 L2：全格式攻坚与无线传书

#### `LOC-14` 原生 `PDF` 阅读支持（按需光栅化 + 大纲目录）
- **需求**：
  1. 在 `packages/komga_platform` 实现跨端 `PdfDocumentBridge`（Android `PdfRenderer` + iOS `CGPDFDocument` / `PDFKit`）：
     - `open(pathOrFd)` 返回总页数、每页原始宽高比与嵌套书签大纲（Outline）；
     - `renderPage(pageIndex, targetWidth, targetHeight)` 在后台线程渲染出高清位图字节交给阅读器。
  2. 与阅读器缩放联动：默认按屏幕视口物理像素 `1x` 光栅化保证秒开与低内存；双指放大停止后若倍率 `> 1.8x`，按高清尺寸重渲染当前页无缝替换，确保文字对白边缘锐利。
- **验收**：模拟器打开 200 页漫画画集 PDF，单页/双页/卷页着色器/裁白边/保存当前页图片全部与 CBZ 一致可用，内存峰值受控。
- **估时**：M–L（3.5 天）。

#### `LOC-15` `CBR (RAR4 / RAR5)` 与 `CB7 (7z)` 原生解码支持
- **需求**：
  1. 立项 ADR 引入轻量 C/C++ `libarchive` FFI 封装（覆盖 Android `arm64-v8a / x86_64` 与 iOS `arm64` 构建），实现与 `LOC-06` 相同的归档条目枚举与按需提取接口。
  2. 针对**固实压缩（Solid Archive，常见于 7z 与部分 RAR）**做专门优化：固实包随机跳到第 180 页需要顺序解压前置数据块——阅读器检测到固实包时自动在后台会话缓存目录建立流式滑动解压窗口，避免翻一页重头扫一遍导致卡死。
- **验收**：单测与真机验证 RAR4、RAR5、普通 7z、固实 7z 四类样本均可正常建库、提取封面与流畅翻页；GitHub Actions `ci.yml` / `build-android.yml` / `build-ios.yml` 三端编译全绿。
- **估时**：L（4–5 天）。

#### `LOC-16` 加密压缩包与加密 PDF 密码弹窗与记忆
- **需求**：
  1. 扫描或打开遇到加密 ZIP（Traditional PKWARE / AES-256）、加密 RAR4/RAR5、加密 7z 或加密 PDF 时，标记 `hasPassword = true`（扫描阶段不阻塞，书架封面显示精致锁标）。
  2. 用户首次点开该书时弹出毛玻璃密码输入框；支持**中文密码**（后台依次以 `UTF-8` 与 `GBK` 编码传入密钥尝试解密）；解密成功后可选将该密码加密存入 `flutter_secure_storage`（按书或加入“常用解压密码词典”自动试密，非常适合习惯用固定站点解压码的用户！）。
- **验收**：使用带英文密码和中文密码的加密 ZIP/RAR 样本测试，输入一次后后续打开与生成封面全自动无感完成；常用密码词典命中时零弹窗秒开。
- **估时**：M（2.5 天）。

#### `LOC-17` 内置局域网 HTTP Wi-Fi 传书服务
- **需求**：
  1. 基于 `dart:io` `HttpServer`（零新增第三方包！）在本地局域网开启临时 Web 传书服务（如 `http://192.168.1.x:8080`），开启期间自动保持 `WakeLock` 防锁屏断连，退出页面或切后台超时自动关闭。
  2. 内置单页现代响应式管理前端（内联 HTML/JS，支持中英双语与深浅色）：
     - 支持电脑浏览器**多文件拖拽上传**与**整个文件夹拖拽上传**（利用 `webkitGetAsEntry` 完整保留子目录层级写入沙盒书库！）；
     - 实时展示上传队列、速率、剩余空间，每传完一本手机书架实时增量浮现；
     - 支持可选的 **4 位访问 PIN 码 / 密码开关**，防止公共局域网内他人窥探或乱传文件（对齐可达 2.1.14 安全改进）。
- **验收**：模拟 HTTP multipart 流式上传 500MB 文件（流式写盘，内存占用 < 16MB 不把整包读进内存）；模拟器端口转发用浏览器实测拖拽文件夹上传并自动归入对应系列；补 Wi-Fi 传书面板黄金图。
- **估时**：M–L（3 天）。

#### `LOC-18` 嵌套压缩包（合集包内套多卷包）智能处理
- **需求**：当导入或扫描发现顶层压缩包内没有直接图片（或仅有一张封面），而是包含多个子压缩包（`Vol.01.cbz`、`Vol.02.cbz`）时：
  - 若走「沙盒导入 / Wi-Fi 传书」，自动将外层合集包解包展开为 `<合集名>/Vol.01.cbz ...` 目录结构，免去用户电脑端手动拆包；
  - 若走「外部只读挂载」，提示用户是否一键解包入库或按子包展开。
- **验收**：导入内含 3 个 `.cbz` 的 `葬送的芙莉莲合集.zip`，自动生成包含 3 卷的系列。
- **估时**：M（2 天）。

#### `LOC-19` 本地存储与书库管理中心
- **需求**：新增 `/local-sources` 管理页（从设置页与书架切换器可达）：展示沙盒书库占用体积、已挂载的外部文件夹列表（含卷数、上次扫描时间、权限正常/失效状态）、一键「立即增量扫描」、「全量重建索引」、「清理失效书籍记录」与「重新授权移动过的文件夹」。
- **验收**：撤销或模拟外部目录 URI 失效时，管理页清晰标黄并提供一键重绑，重绑后原阅读进度 100% 保留；补齐黄金图。
- **估时**：M（2 天）。

---

### 3.4 阶段 L3：本地策展与扫图阅读器增强

#### `LOC-20` 宽幅合扫页自动切分（Split Wide Pages）+ 竖屏长按「临时合页」
- **痛点**：本地单行本扫图普遍把左右两页扫成一张横向大图，竖屏手机或 7 寸墨水屏整张缩放后字小如蚁。
- **需求**：
  1. `ReaderConfig` 新增 `splitWidePages`（`off` / `autoInPortrait` / `always`，可随预设与按系列覆盖保存！）。
  2. 在 `packages/komga_reader_engine` 纯几何层新增虚拟子页映射：当单页或纵向模式下遇到 `width / height > 1.2` 的宽图时，无损拆成两个虚拟视口裁剪帧（`rightHalf` 与 `leftHalf`）——**`RTL` 日漫先读右半页、下一拍读左半页；`LTR` 先左后右**！无需二次重编码切图，直接用 `Canvas.drawImageRect` 零拷贝绘制半幅（并叠加已有的自动去白边）！
  3. **高光交互——「临时合页查看」**（致敬并优化可达阅读器）：当处于宽页切分状态且遇到真正的跨页插画时，阅读器角落浮现轻量「合页」微标（或长按左下/右下角），点按即可**在当前屏临时合并完整展示整张跨页大图**（支持双指放大欣赏细节），继续翻页后自动恢复切分节奏！
- **验收**：引擎纯逻辑单测覆盖 RTL/LTR 切分顺序、进度页码换算（两半页映射回同一物理页码，不污染外部页数）、滑杆跳转与书末判定；黄金图新增切分态与临时合页态基线。
- **估时**：M–L（3.5 天）。

#### `LOC-21` 超高条漫长图（> 4096px）自动分片解码渲染
- **痛点**：本地韩漫/国漫拼接条漫常见单张 `1080 × 16000` 像素图片，直接走单张 GPU 纹理会超出移动设备 `GL_MAX_TEXTURE_SIZE`（4096 或 8192）导致整页全黑或直接被系统 OOM 强杀。
- **需求**：
  1. 在 `komga_reader_engine` 增加 `computeTallImageTiles(width, height, maxTileHeight: 3072)` 纯函数。
  2. 当单图高度超过安全阈值时，解码层按纵向条带分片裁剪为多张子纹理，在 `ReaderVerticalView` 中按视口可见性懒挂载无缝拼接绘制（零像素接缝）。
- **验收**：构造 `800 × 12000` 超长合成测试图，断言分片几何零缝隙、滚动流畅不黑屏。
- **估时**：M（2.5 天）。

#### `LOC-22` 漫画图像增强滤镜（对比度 / 去底灰漂白 / 灰阶）
- **痛点**：早期扫描漫画纸张发黄发灰、网点糊成一片，在电子墨水屏上会产生严重残影和灰底噪点。
- **需求**：
  1. `ReaderConfig` 新增 `imageFilter` 配置（无滤镜 / **墨水屏高对比去底灰** / 老漫去黄增黑 / 纯黑白灰阶 / 自定义对比度 `1.0–2.0` + 白场漂白点 `200–255`）。
  2. 基于 Flutter GPU `ColorFilter.matrix`（或轻量 Fragment Shader）在绘制层实时作用：无需改动磁盘原图、零 CPU 重编码延迟；当 `effectiveEinkProvider == true` 时提供一键「墨水屏清晰增强」快捷开关（放入 `AA` 快捷面板）。
- **验收**：颜色矩阵数学单测（断言浅灰像素 `RGB(235, 232, 225)` 在开启去底灰后精准收敛为纯白 `RGB(255, 255, 255)`，深灰线条加深）；黄金图验证滤镜前后渲染效果。
- **估时**：M（2 天）。

#### `LOC-23` 单本书内部多章节目录与页级书签
- **需求**：
  1. 升级现有 `ReaderTocSheet` 为双分段面板：**「本卷章节 / 书签」** 与 **「系列各卷」**（单行本内部无章节且无书签时默认展示系列各卷，保持简洁）。
  2. 单本内部章节自动汇聚自：EPUB `toc.ncx/nav`、PDF Outline、`ComicInfo.xml` `Bookmark`、以及压缩包内包含多级子目录时的子文件夹起始页（如 `01_第1话/001.jpg`）。
  3. 顶栏 `⋯` 菜单支持「添加/移除当前页书签」，落库 `PageBookmarks`（本地书与 Komga 远程书通用！）。
- **验收**：打开含 5 个章节的本地 EPUB/子目录 CBZ，在阅读器内点击第 3 话精准跳转对应页码并高亮当前所在话；添加书签重启后保留。
- **估时**：M（2.5 天）。

#### `LOC-24` 本地收藏集与阅读列表离线 CRUD
- **需求**：补全 `LocalCollectionsRepository` 的新建、改名、删除、增删系列/书籍与拖拽排序实现。与 Komga 不同，**本地收藏集允许创建空集合**，且支持离线把任意本地系列收入收藏集或跨系列组建阅读顺序单（如《漫威大事件阅读顺序》）。
- **验收**：在本地书库模式下，书架多选栏「加入收藏集」、收藏页新建/改名/删除/封面拼贴全部与在线模式无缝一致。
- **估时**：M（2 天）。

#### `LOC-25` 本地书目策展与元数据编辑（含系列合并与拆分）
- **痛点**：民间漫画文件名不规范，自动扫描偶尔会把同系列的两卷拆成两个系列，或识别错阅读方向。
- **需求**：
  1. 系列详情页与长按菜单（仅本地源时显示）新增 **「编辑系列信息」**：修改标题、作者、简介、标签、默认阅读方向（`RTL / LTR / 条漫`），保存后置 `metadataLocked = true` 防止下次增量扫描冲掉。
  2. 书架多选模式（本地源）新增 **「合并为一个系列」**：选中多个散落的本地系列/单本，指定主系列后一键归并并按卷号重排；系列详情书行菜单支持 **「拆出为独立系列」** 与修改单册标题/卷号 `number`。
- **验收**：把两本名字不一致的单行本手动合并为一个系列，触发目录重扫后合并关系与自定义标题依然稳固保持。
- **估时**：M–L（3 天）。

#### `LOC-26` 自定义封面与「将当前页设为封面」
- **需求**：
  1. 本地系列/书籍编辑菜单支持从系统文件/相册选取自定义封面图（置 `customCoverLocked = true`）。
  2. 阅读器 `⋯` 菜单（本地源下）新增 **「将当前页设为封面」**：遇到第 1 页是空白衬页或扫图招募页时，翻到彩页第 3 页点一下即可更新该书及所属系列封面！
- **验收**：阅读器内设第 3 页为封面后返回书架，封面即时刷新且重扫不回退。
- **估时**：S–M（1.5 天）。

#### `LOC-27` 书架「按文件夹树浏览」视图 + SQLite FTS5 全文检索
- **需求**：
  1. 书架视图菜单（本地源）增加 **「系列网格 / 系列列表 / 文件夹层级」** 切换：文件夹层级完全按物理子目录逐层下钻（满足 Panels / KOReader 文件夹党习惯），并可选开启“进入文件夹自动定位到上次阅读项”。
  2. 本地搜索接入 SQLite FTS5（或大小写/简繁容错匹配），支持离线毫秒级检索本地系列名、单册名、作者、出版社、标签，并复用现有的 `SearchFacets`（阅读状态 + 标签聚合筛选）。
- **验收**：3,000 本模拟本地书目下搜索关键词响应 `< 30ms`，状态与标签分面过滤结果准确；补文件夹浏览视图黄金图。
- **估时**：M（2.5 天）。

---

### 3.5 阶段 L4：局域网文件协议与生态互通（可选进阶）

#### `LOC-28` `WebDAV` 远程目录挂载与 ZIP Range 流式直读
- **定位**：服务有群晖/飞牛/Alist/坚果云但未部署 Komga 的 NAS 用户（对标可达阅读器核心卖点）。
- **需求**：实现基于 `Dio` 的轻量 `WebDavByteSource`（利用 HTTP `Range: bytes=start-end` 头满足 `RandomAccessByteSource` 接口），只需拉取 ZIP 末尾几十 KB 的 Central Directory 即可秒开 NAS 上的 2GB 漫画包，按翻页窗口流式拉取单页字节并落入现有的 256MB LRU 磁盘缓存；支持配置局域网地址 + 外网备选地址自动切换。
- **估时**：L（4–5 天）。

#### `LOC-29` `SMB (v2/v3)` 局域网共享接入
- **需求**：通过平台原生 SMB 或轻量客户端浏览 Windows / Mac / 路由器共享目录，支持批量勾选拉取到本地沙盒书库或按需流式打开。
- **估时**：L（4–5 天）。

#### `LOC-30` 应用内物理文件删除、重命名与插播广告页屏蔽
- **需求**：沙盒目录及具备写权限的 SAF 目录下支持长按「从设备彻底删除原文件」（二次强确认）；阅读器缩略图长按支持「在本书中隐藏此页」（写入 `LocalBookPagesMeta.isIgnored`，跳过汉化尾页，同时防止双页跨页被插播页错位！）。
- **估时**：M（2 天）。

#### `LOC-31` 元数据导出写回 `ComicInfo.xml` 与备份协议升级
- **需求**：支持将用户在 App 内精心整理的本地系列标题、作者、卷号、阅读方向导出生成标准 `ComicInfo.xml`（写回目录或打包）；扩展 `PrefsBackup` 支持备份/恢复本地收藏集、阅读列表、页书签与本地元数据覆盖映射。
- **估时**：M（2 天）。

#### `LOC-32` iPadOS 拖拽导入与多窗口适配
- **需求**：iPad 分屏状态下支持从系统「文件」App 直接将漫画或文件夹拖拽进 Yomu 书架入库。
- **估时**：M（2 天）。

---

## 4. 关键性能预算与平台合规红线（验收硬指标）

| 指标维度 | 红线要求 | 验证手段 |
|---|---|---|
| **大包打开延迟** | 本地 1.5 GB / 600 页 `CBZ` 从点击到首屏渲染 **< 250ms**；**严禁**整包解压到临时目录 | 单测断言磁盘写入字节数为 0，仅读取尾目录与当前页偏移 |
| **扫描吞吐量** | 1,000 本存量漫画的二次冷启动增量校验 **< 800ms**；首次建库流式渐进上屏（前 20 本 < 1.5s 可见，不白屏等全扫完） | SAF 游标批查询 + 后台分批事务落库基准测试 |
| **内存峰值** | 阅读含 4K 双页大图或 `1080×15000` 条漫时，进程新增内存峰值 **< 300MB** | 解码期 `targetWidth` 降采样 + 长图 `3072px` 分片纹理 |
| **Android SAF 合规** | **绝不申请** `MANAGE_EXTERNAL_STORAGE`（Google Play 拒审高危权限）；全部走 `ACTION_OPEN_DOCUMENT_TREE` + `ACTION_OPEN_DOCUMENT` | `AndroidManifest.xml` 权限白名单静态检查 |
| **多源隔离安全** | 本地书籍进度永不发往任何 Komga 服务器；删除/退出 Komga 服务器绝不影响本地书库与本地阅读统计 | 多源切换回归单测 |
| **代码规模门禁** | 新增/修改的非生成生产 `.dart` 文件严格 **≤ 350 行**、单类 **≤ 300 行**、零裸 `catch (_)` | `dart run tool/ci.dart check` 强制阻断 |

---

## 5. 明确不做（P3 / 防范围蔓延）

| 明确不做项 | 核心理由 |
|---|---|
| **纯文字流式电子书引擎（小说 EPUB / TXT / AZW3 重排）** | 文字排版（字体、行距、分页重算、CSS 引擎、批注划线）是另一套完全不同的产品（Readest / 静读天下赛道）；强塞进漫画阅读器会拖垮包体积与架构纯粹性，Panels 与可达均明确不做 [P1][K1] |
| **第三方在线盗版图源爬虫 / WASM 插件源** | 版权、上架审核与源失效维护三重黑洞；我们专注“用户自有本地文件 + 自建服务器/NAS”正道定位 |
| **国内商业网盘私有 SDK 直连（百度网盘 / 阿里云盘 / 115）** | 官方开放 API 频繁限流、改授权策略（连 Panels 都被迫下线了 Google Drive [P5]）；引导用户通过系统「文件」App 挂载或 `WebDAV / Alist` 标准协议接入更长寿 |
| **端侧 AI 超分辨率（Waifu2x / Anime4K 实时推理）** | 移动端发热与电量消耗巨大，且引入数十 MB 模型与 Vulkan/Metal 依赖；优先用零功耗的对比度/去底灰/锐化滤镜解决 90% 观感问题 |
| **DRM 破解（Kindle KFX/Kobo 加密直解）** | 法律合规红线，仅支持 DRM-free 文件 |
