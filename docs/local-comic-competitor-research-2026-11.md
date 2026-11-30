# 本地漫画导入与通用阅读器：2026-11 主流竞品深度调研报告

> **盘点时间**：2026-11-26。
> **本仓库基线**：`Yomu`（`KomgaNative`），已完成 `W0`–`W6` 全部 42 项功能收敛与 `ARC-01`–`ARC-12` 架构治理。
> **调研目标**：将产品从“纯自建 Komga 客户端”扩展为“**支持本地漫画导入/管理 + 自建服务器双栖的通用漫画阅读器**”，系统性拆解主流阅读器在**本地文件格式、导入通道、目录组织、离线元数据与本地扫图阅读增强**上的真实能力边界。
> **证据准则**：遵循本仓库《API 与竞品真值规则》，所有结论均基于各竞品官方文档、开源源码、App Store / 版本发布日志及格式规范（链接汇总见 §7）；未从公开材料证实的标「未核实」，绝不臆测。

---

## 0. 结论先行

1. **我们的阅读器核心底座已经具备“一线通用阅读器”的上限，缺口不在“怎么画一页图”，而在“怎么把本地千奇百怪的文件变成页图序列与有序书架”**：
   - 之前依赖 Komga 服务端统一把 `CBZ / CBR / PDF / EPUB` 栅格化为图片接口 `/pages/{n}`，并用服务端数据库提供系列聚合、封面与检索；
   - 转通用阅读器后，客户端必须自己承担**容器随机解压、PDF/漫画 EPUB 页面提取、文件名编码容错、目录增量扫描、系列自动归并、封面生成与本地 SQLite 索引**。
2. **格式支持的行业分水岭非常清晰：80% 的现代资源靠 `CBZ/ZIP + 图片目录 + 漫画型 EPUB`，剩下 20% 的硬骨头在 `RAR5 (CBR) + PDF + 加密包/乱码文件名`**：
   - **Panels** 与 **可达阅读器** 之所以在 iOS 端口碑稳固，核心是同时吃下了 `CBZ / CBR (含 RAR5) / CB7 / PDF / 纯图漫画 EPUB`，并把“不支援纯文字排版 EPUB”的边界向用户坦诚说明；
   - **Aidoku** 的内置 `Local` 源只支持 `.cbz/.zip` 沙盒拷贝，不支持 `CBR/PDF/EPUB` 与原位目录挂载，至今仍被用户当作附属功能而非主力本地阅读器；
   - 中文与日文存量资源有三大高频陷阱：**伪后缀**（`.cbr` 实为 ZIP 或 `.cbz` 实为 RAR）、**老 ZIP 内 Shift-JIS / GBK 非 UTF-8 文件名乱码**、以及 **Kmoe / Vol.moe 等站点的纯图漫画 EPUB**。处理好这三点，本地兼容性立刻拉开代差。
3. **本地导入必须同时提供“沙盒托管导入（Copy-in）”与“外部目录原位挂载（In-place Mount）”两条腿，缺一不可**：
   - 几十本漫画的用户习惯“从微信/Safari/文件 App 分享导入，或局域网 Wi-Fi 浏览器拖拽上传”；
   - 几十 GB 存量漫画的用户（尤其是 iPad 大容量、Android SD 卡、墨水屏拷贝党、iCloud Drive 同步党）**绝不接受把 50 GB 漫画复制双份塞进应用私有目录**——必须支持 Android SAF `ACTION_OPEN_DOCUMENT_TREE` 持久化树权限与 iOS Security-Scoped Bookmark 原位读取。
4. **本地扫图与服务器整理库的最大差异，在于“双页合扫单图”与“发黄低对比度老扫图”**：
   - 本地下载的单行本扫图常把跨页甚至普通左右两页合扫成一张宽幅单图（`width > height`）。在手机竖屏或 6–7.8 寸墨水屏上，**宽图自动切分为左右两单页（按 RTL/LTR 决定先右后左还是先左后右）+ 竖屏长按“临时合页”查看跨页**（可达阅读器、Mihon 标配），是本地阅读的第一刚需；
   - 墨水屏（Boox / 海信）读本地黑白漫时，纸底发灰会导致墨水屏抖动出满屏噪点，**KOReader** 的“对比度/Gamma 增强 + 白场阈值（去底灰漂白）”是墨水屏漫画体验的真正杀手锏。
5. **元数据标准已收敛于 `ComicInfo.xml`（Anansi Project v2.0/v2.1）+ EPUB `content.opf` + 目录/文件名启发式三层回退**：
   - Mihon、Panels、Kuro Reader+、YACReader、Komga、Kavita 全部识别 `ComicInfo.xml`；但大量民间压缩包没有任何 XML，若像 Mihon 那样死板要求 `<local>/<Series>/<Chapter>` 二级目录，用户丢进单本 `OneShot.cbz` 就会抓瞎。**“支持任意目录树 + 自动聚合平铺多卷 + 允许手动合并/改名”** 才是最人性化的方案。
6. **我们的核心战略机会（市场空白）**：
   - iOS 端 **Panels / 可达** 体验优秀，但**没有 Android 与墨水屏版本**，且高级本地/局域网能力（iCloud 库、Wi-Fi 传书、SMB、滤镜）大多锁在付费订阅墙后；
   - Android 端 **Mihon** 强在图源聚合但本地目录死板、UI 偏工具化；**KOReader** 墨水屏极强但 UI 停留在十年前的文件管理器形态；**Kuro / CDisplayEx** 无 iOS 端且免费版含广告；
   - **Yomu** 凭借已成型的 **iOS 液态玻璃设计系统 + 双页铰接书脊卷页 + 原生 Android 墨水屏适配 + 深度 Komga 双栖能力**，补齐本地引擎后即可成为市面上罕见的**跨 iOS / Android / 墨水屏三端一致、无广告、兼顾本地发烧友与 NAS 自建库用户的现代漫画阅读器**。

---

## 1. 竞品选型与定位画像

本次选取 **6 款具有代表性的标杆产品**（覆盖 iOS 商业设计标杆、中文区本地/NAS 标杆、Android 开源生态标准、老牌纯本地阅读器、全平台桌面联动与墨水屏硬核标杆），并以 **Aidoku** 本地源作为轻量参照：

| 产品 | 调研基线版本 | 覆盖平台 | 核心定位 | 商业模式 | 入选理由 |
|---|---|---|---|---|---|
| **Panels** | 3.13.11（2026-11） | iOS / iPadOS / macOS | 现代设计驱动的本地 + 云盘 + OPDS 阅读器 | 免费下载 + Premium 订阅/买断 | iOS 视觉交互天花板，“文件夹即书库”与 iCloud 按需同步范本 [P1][P2] |
| **可达阅读器（Keda）** | 2.1.15（2025-04 持续维护） | iOS / iPadOS / macOS | 中文圈离线漫画与 NAS 流式阅读标杆 | 买断 / 内购解锁高级特性 | 对中文生态资源（纯图 EPUB/MOBI、加密 RAR/中文密码、嵌套包、宽图切分/临时合页、Wi-Fi 传书）打磨最深 [K1][K2] |
| **Mihon**（原 Tachiyomi） | v0.21.3（2026-10-25） | Android（含墨水屏） | 开源漫画聚合与本地归档阅读器 | 免费开源（Apache-2.0） | Android 事实标准，`local` 目录规范、`ComicInfo.xml` 读写与宽/长图切分代表作 [M1][M2] |
| **Kuro Reader+ / CDisplayEx** | 2026-10 在售版 | Android（CDisplayEx 另有旧 Win 版） | 纯本地漫画归档与局域网 SMB 阅读器 | 免费版（含广告/限制）+ 付费 Pro | 欧美漫画归档（CBZ/CBR/CB7/CBT/PDF）与 `ComicInfo.xml` 多维分面浏览老牌标杆 [T1][U1] |
| **YACReader** | iOS 3.41.0（2026-10-09） | iOS / Android / Win / Mac / Linux | 桌面书库管理 + 移动端离线导入阅读器 | 桌面开源免费，移动端付费买断 | 多渠道本地导入（USB/Wi-Fi/云盘/Files）与 RAR5 稳定支持标杆 [T1] |
| **KOReader** | 2026.07.1（2026-08-01） | Android（墨水屏主力）/ Linux / Kindle / Kobo | 开源电子墨水屏全能阅读器 | 免费开源（AGPL-3.0） | 墨水屏漫画阅读天花板：对比度/去底灰阈值、半自动裁边、分栏导览、Boox 硬件刷新控制 [R1][R2] |
| *参照：Aidoku* | v0.9 (4)（2026-10-16） | iOS / iPadOS / macOS | 开源图源聚合阅读器 | 免费开源（GPL-3.0） | 反面警示：仅把 `.cbz` 沙盒导入当作附加 source，缺少格式与目录深度会导致本地体验受限 [A1][A2] |

---

## 2. 格式与容器支持深度对比

本地漫画阅读器的第一道门槛是“用户手里的包能不能不转码直接秒开”。

### 2.1 归档容器与文档格式矩阵

图例：✅ 原生完整支持 / 🟡 部分或受限支持 / ❌ 不支持。

| 格式 / 容器能力 | Panels 3.13 | 可达阅读器 2.1 | Mihon 0.21.3 | Kuro Reader+ | YACReader 3.41 | KOReader 2026.07 | Aidoku v0.9 | **Yomu 现状 → 目标** |
|---|---|---|---|---|---|---|---|---|
| **CBZ / ZIP（含 ZIP64）** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ❌ → **✅（L1 必做）** |
| **图片文件夹（Folder）** | ✅（作集合） | ✅ | ✅（推荐 `.nomedia`） | ✅ | 🟡（导入打包） | ✅ | 🟡（内部目录） | ❌ → **✅（L1 必做）** |
| **漫画型 EPUB（纯图/固定版式）** | ✅（文字 EPUB 告警） | ✅（含内置目录） | ✅（提取图片） | ❌（CDisplayEx 亦不支持） | ❌ | 🟡（官方建议转 CBZ） | ❌ | ❌ → **✅（L1 必做）** |
| **PDF** | ✅ | ✅（支持流式） | ❌ | ✅ | ✅ | ✅（MuPDF 引擎） | ❌ | ❌ → **✅（L2 必做）** |
| **CBR / RAR4** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ❌ | ❌ → **✅（L2 必做）** |
| **CBR / RAR5** | ✅ | ✅ | ✅（v0.17+） | ✅ | ✅ | ✅ | ❌ | ❌ → **✅（L2 必做）** |
| **CB7 / 7z** | ✅ | ✅（含分卷 7z） | ✅（v0.17+） | ✅ | ✅ | ❌ | ❌ | ❌ → **✅（L2 必做）** |
| **CBT / TAR** | ❌ | 🟡 | ❌ | ✅ | ✅ | ✅ | ❌ | ❌ → **✅（L1 顺带，纯 Dart 零成本）** |
| **纯图 MOBI / AZW3** | ❌ | ✅（仅纯图） | ❌ | ❌ | ❌ | 🟡（极弱） | ❌ | ❌ → **⏸ 暂缓（引导用 EPUB/CBZ）** |
| **纯文字流式 EPUB（轻小说）** | ❌（明确不做） | ❌ | ❌ | ❌ | ❌ | ✅ | ❌ | ❌ → **🚫 明确不做（保持漫画专注）** |

### 2.2 真实世界“脏数据”容错与内部图片编码

很多阅读器在测试标准样本时一切正常，一遇真实网盘资源就崩溃或乱码。竞品在底层的差异主要体现在以下 6 点：

1. **按需流式随机读取 vs 全量解压落盘**：
   - **优秀实践（Panels / 可达 / Mihon / CDisplayEx）**：读取 ZIP 末尾的 `Central Directory`（中央目录），打开一本 1.5 GB 的高清单行本合集只需几毫秒解析索引，翻到第 `N` 页时才通过文件偏移按需解压该页字节进内存 LRU，**磁盘零冗余副本、秒开无等待** [K3]。
   - **劣化实践**：把整个压缩包先解压到 `cache/` 临时目录再看——打开慢、耗闪存寿命、手机剩余空间不足直接报错。
2. **文件头魔数（Magic Bytes）识别伪后缀**：
   - 民间资源中大量 `.cbr` 实际是 `PK\x03\x04` 开头的 ZIP 文件，或 `.zip` 实际是 `Rar!\x1A\x07` 开头的 RAR 文件。**可达阅读器 2.1.13** 专门针对错误后缀做了魔数嗅探修复 [K1]；按扩展名硬调解码器必报错。
3. **非 UTF-8 压缩包内文件名编码（Shift-JIS / GBK）与自然排序（Natural Sort）**：
   - 早期 Windows 打包的日漫/汉化漫 ZIP 未置 UTF-8 标志位，内部文件名为 `Shift-JIS` 或 `GBK`；以及排序时必须按自然数序（`p2.jpg` 排在 `p10.jpg` 前），并自动过滤 macOS/Windows 垃圾文件（`__MACOSX/`、`._*`、`.DS_Store`、`Thumbs.db`）[C2]。
4. **加密压缩包与中文密码**：
   - **可达阅读器** 支持加密 ZIP / 加密 RAR4/RAR5 及中文密码输入 [K1]；多数欧美阅读器（Panels / Mihon / YACReader）遇到加密包直接报损坏或打不开。
5. **嵌套压缩包（Archive-in-Archive）**：
   - 用户从网盘下载的“整套合集.zip”里面往往包着 `Vol.01.cbz`、`Vol.02.cbz`（甚至文件夹套压缩包）。**可达阅读器** 支持免手动解压直接展开或导入时自动拆包 [K1]；**Mihon** 则忽略压缩包内目录结构、把所有图片拍平成单章 [M1]。
6. **新一代内部图片编码**：
   - 除常规 `JPEG / PNG / GIF / WebP / BMP` 外，压制组近年大量采用高压缩比的 **`AVIF`**、**`HEIC`** 与 **`JPEG XL (JXL)`**。**Panels**（iOS 17+ 原生支持 AVIF/HEIC/JXL）[P1] 与 **Mihon**（自研解码器补齐 AVIF/HEIF/JXL/JPEG2000）[M2] 已全面跟进。

---

## 3. 本地导入通道与存储模型对比

由于 iOS 沙盒机制与 Android 分区存储（Scoped Storage）的限制，主流竞品演化出了 **4 种互补的文件接入范式**：

| 接入通道 | Panels（iOS/Mac） | 可达阅读器（iOS/Mac） | Mihon（Android） | Kuro / CDisplayEx（Android） | KOReader（Android/E-Ink） |
|---|---|---|---|---|---|
| **1. 应用沙盒托管目录（Copy-in）** | ✅ 默认 `On My iPhone/Panels`，在系统「文件」App 与 Mac Finder USB 直接可见 [P2][P3] | ✅ 应用内自由目录树，「文件」App 与 USB 可见 | ❌ 统一走外部授权目录 | 🟡 可选导入副本 | ➖ 直接读写文件系统 |
| **2. 外部目录原位挂载（In-place 零拷贝）** | ✅ 添加设备任意文件夹、外接 U 盘/移动硬盘、**iCloud Drive 目录**（按需下载）[P2][P4] | ✅「挂载文件夹」直接读取外部目录与移动硬盘，不占双份空间 [K2] | ✅ Android SAF 选定根工作目录（`<storage>/local`）[M1] | ✅ SAF 授权本地/SD 卡漫画目录 | ✅ 直接浏览设备目录树 |
| **3. 系统分享 / Open With / 拖拽** | ✅ AirDrop、Share Sheet、iPad 分屏拖拽 [P3] | ✅ 微信/QQ/Safari「用其他应用打开」一键入库 [K4] | 🟡 需手动放入 `local/` 目录 | ✅ 系统文件关联直接打开单本 | ✅ 系统文件打开 |
| **4. 局域网无线传书（内置 HTTP Web Server）** | ✅ 内置 Web Server，电脑浏览器打开局域网地址拖拽上传（Premium）[P3] | ✅ 内置 HTTP Wi-Fi 传书：支持**整文件夹上传**、框选、设置密码、反向打包下载 [K1] | ❌ 无（依赖文件管理器/ADB/Syncthing） | ❌ 无（依赖 SMB 拉取） | ✅ 内置 SSH / WebDAV / 云同步插件 |
| **5. 局域网共享与网盘协议（SMB / WebDAV / Cloud）** | ✅ SMB、Dropbox、OneDrive、OPDS（均属 Premium；Google Drive 已下线）[P5] | ✅ **WebDAV / SMB 原生 Range 流式直读**（2GB ZIP 2 秒打开免全量下载）+ 百度/阿里/OneDrive [K1][K3] | ❌ 本体不含（靠插件或外部挂载） | ✅ SMB / FTP / Google Drive / OneDrive / Mega [T1] | ✅ WebDAV / FTP / Dropbox / OPDS |

### 关键架构启示

1. **iOS 必须打开 `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`**：
   Panels 把自己的默认库直接暴露在系统「文件」App 的「我的 iPhone → Panels」下 [P2]。用户无论是用数据线连电脑 Finder 拖入 20 个文件夹，还是在系统「文件」App 里自己剪切移动整理，回到 App 就能自动增量重扫，**不需要任何私有导入格式**。
2. **iCloud Drive / 云同步目录的“按需驻留（Eviction）”陷阱**：
   Panels 官方文档专门指出了 iOS 的坑：当用户挂载 iCloud Drive 文件夹时，iOS 会在空间紧张时自动把大体积漫画卸载为云端占位符（`.icloud`）[P4]。优秀做法是：**首次扫描只提取并缓存几百 KB 的本地封面缩略图**，列表浏览完全不触发整书下载；点开阅读时若检测到文件未在本地，显示明确的云端拉取进度或离线提示，绝不卡死主线程。
3. **Android 11+ SAF 的系统级禁区**：
   Android 官方规定 `ACTION_OPEN_DOCUMENT_TREE` **禁止授权内部存储根目录、SD 卡根目录与 `Download` 根目录**，且每个 App 持久化的 URI 权限上限为 512 条（Android 10 及以下为 128 条）。因此首次引导用户挂载本地目录时，UI 必须明确提示“请选择或新建一个专门的漫画文件夹（如 `Comics` 或 `Download/Manga`）”。
4. **内置 Wi-Fi 传书在 iOS 与墨水屏上价值极高**：
   Windows 电脑用户往 iPhone/iPad 传漫画没有 AirDrop，往墨水屏电纸书传漫画懒得找数据线——内置一个零依赖的 `dart:io` `HttpServer`（局域网浏览器打开 `http://192.168.x.x:8080` 拖拽上传文件/文件夹），开发成本仅 2–3 天，却是用户感知最强的“开箱即用”能力。

---

## 4. 本地书库组织、目录推断与元数据规范

脱离 Komga 服务端后，“一堆散乱文件夹和压缩包如何变成漂亮的书架卡片”决定了产品的精致度。

### 4.1 目录组织哲学对比：刚性两级 vs 纯文件夹树 vs 智能混合

| 模式 | 代表竞品 | 规则说明 | 优势 | 致命短板 |
|---|---|---|---|---|
| **刚性两级规范** | **Mihon** | 强制要求 `local/<系列名>/<章节包或图片目录>`，系列封面放 `local/<系列名>/cover.jpg` [M1] | 结构确定，与在线漫画“系列→话”模型 100% 映射 | 用户直接丢入单本 `短篇集.cbz` 或三级目录 `作者/系列/卷01.cbz` 就无法正确识别；压缩包内子目录被无情拍平 |
| **文件夹即集合（Folder = Collection）** | **Panels / 可达 / KOReader** | 100% 尊重物理文件夹层级，子文件夹就是子集合，文件挪动后书架同步反映 [P2][K1] | 心智模型最直观，不绑架用户的整理习惯，兼容任意深度目录 | 若同一文件夹下平铺了 30 本 `迷宫饭 Vol.01.cbz` ~ `Vol.30.cbz` 而没建子文件夹，若无系列聚合逻辑，书架会被 30 张单本淹没 |
| **元数据分面 + 目录双视图** | **Kuro Reader+** | 扫描全量 `ComicInfo.xml`，侧栏可切换“按系列 / 按作者 / 按年份 / 自定义收藏集 / 按原始文件夹”浏览 [U1] | 兼顾“整理控”与“文件夹党” | 无 `ComicInfo.xml` 的民间扫图若缺少文件名正则兜底，分面视图会退化为“未知系列” |

**对 Yomu 的最优解——「智能聚合 + 文件夹浏览双模」**：
- 默认提供与现有 Komga 一致的 **「系列书架视图」**（优先按子文件夹或 `ComicInfo.xml` 的 `<Series>` 归组；同目录下平铺的多卷按文件名前缀如 `芙莉莲 第01卷.cbz`、`芙莉莲 第02卷.cbz` 自动聚合成一个系列；独立单本归为单卷系列）；
- 同时在书架侧栏/筛选处保留 **「按文件夹浏览」** 视图，并允许用户长按手动“合并到系列 / 拆出系列”，彻底消除两套流派的痛点。

### 4.2 行业事实元数据标准：`ComicInfo.xml` 与 EPUB `content.opf`

经核查 **Anansi Project `ComicInfo.xml` v2.0 / v2.1 规范** [C1][C2] 与 Mihon/Komga 源码 [M3]，本地解析器应按以下优先级提取元数据：

1. **第一优先级：压缩包内嵌 `ComicInfo.xml`（大小写不敏感匹配）或系列目录 `series.json`**
   - **书目与归属**：`<Series>`（系列名）、`<Number>`（卷/话号，字符串如 `"1"`, `"12.5"`）、`<Volume>`、`<Count>`（总卷数）、`<Title>`（单本标题）、`<Summary>`（简介）；
   - **创作者与出版**：`<Writer>`、`<Penciller>`、`<CoverArtist>`、`<Translator>`（汉化组）、`<Publisher>`、`<Year>`/`<Month>`/`<Day>`、`<Genre>`、`<Tags>`（v2.1 新增）、`<LanguageISO>`、`<Web>`；
   - **阅读方向关键字段**：`<Manga>` 取值为 `YesAndRightToLeft` 时，**自动将该系列/书籍设为日漫右翻（RTL）**，无需用户每本手调 [C1]！
   - **页级精细指令 `<Pages><Page .../></Pages>`**：
     - `Type="FrontCover"`：指定哪一页是真正的封面（跳过扫图组放在第 0 页的招募页/彩页附赠）[C1]；
     - `DoublePage="true"`：显式标记跨页大图；
     - `Type="Delete"` / `Deleted`：指示阅读器默认跳过该页（正好解决可达用户痛点反馈中的“屏蔽汉化组插播广告页”问题 [K1][C1]）；
     - `Bookmark="..."`：内嵌章节/书签锚点，可直接映射进阅读器目录（TOC）！
2. **第二优先级：漫画型 EPUB 的 `OPF` 清单（`META-INF/container.xml` → `content.opf`）**
   - `dc:title`、`dc:creator`、`dc:publisher`、`dc:description`、`dc:subject`、`belongs-to-collection`（系列名）与 `group-position`（卷号）；
   - `<spine page-progression-direction="rtl">`：**100% 精准识别日漫右翻方向**；
   - `toc.ncx` / EPUB3 `nav.xhtml`：**单本合集/单行本内的章节目录**（如《第 1 话》《第 2 话》《番外篇》），可达阅读器已支持在阅读器内直接按此跳章 [K2]。
3. **第三优先级：目录结构与文件名正则启发式（Fallback）**
   - 识别常见命名模式：`[作者/汉化组] 系列名 第01卷`、`Series Name v01 (c001-008)`、`Vol.1`、`Ch.012.5`、`#003`，剥离方括号标签提取干净的系列名与浮点排序号 `numberSort`。
4. **封面缩略图的“宽封裁半”细节（日漫单行本高频痛点）**
   - 许多日漫单行本扫图的第 1 张图是「封底（左）+ 书脊 + 封面（右）」连在一起的超宽图（`w / h > 1.3`）。直接居中缩略会导致书架封面挤成一条或显示成封底。**可达阅读器 v2.1.0** 专门加入了“宽封面自动裁取右半页（RTL）/ 左半页（LTR）作为书架封面”的机制 [K2]，细节体验极佳。

---

## 5. 本地阅读器专属增强功能对比

我们现有的阅读器（`packages/komga_reader_engine` + `ReaderScreen`）在单页/双页排版、铰接书脊卷页、动态背景、自动裁纯色白边、5 种点击区、条漫自动滚动、阅读时长统计上**已经追平甚至超越 Panels 与 Aidoku**。但针对**本地非标扫图资源**，竞品还提供了以下几项关键能力：

| 本地阅读专属能力 | Panels | 可达阅读器 | Mihon | KOReader | **Yomu 现状** | **差距评估与建议** |
|---|---|---|---|---|---|---|
| **宽幅合扫页自动切分（Split Wide Pages）** | ❌（主要靠双页合并，非单图裁切） | ✅ 竖屏自动把宽图切成两页（支持 RTL 先右后左） | ✅ `Split wide pages`（运行时无损切分） | 🟡 靠分栏模式（Columns=2 + Zigzag）实现 | ❌ 仅有 `wideSolo`（双页下宽页独占），**无单页下把宽图拆两半** | **P1 必补**：竖屏手机与小尺寸墨水屏看双页合扫版漫画的生死线 |
| **竖屏“临时合页”查看跨页** | ❌ | ✅ 切分模式下遇到真跨页大图，长按页角或微转机身即可临时合页看全图 [K1][K2] | ❌（需进菜单关开关） | ❌ | ❌ | **P2 高光差异化**：解决“自动切分把真跨页插画劈成两半”的千古难题 |
| **超高条漫长图自动分片解码（Split Tall Images）** | ✅ | ✅ | ✅ 阅读器直切，防超过 GPU 4096/8192px 纹理上限黑屏 [M2] | ➖ | ❌ 单张 `MemoryImage` 整图解码 | **P1 稳定性必补**：本地韩漫/条漫常有 `1080×15000` 巨图，不切条必触发纹理越界或 OOM |
| **图像增强滤镜（对比度 / Gamma / 去底灰漂白 / 锐化）** | ✅ 降噪/锐化/去摩尔纹（Premium） | ✅ 老漫画去发灰、彩漫转黑白滤镜 [K1] | ✅ 自定义色调/亮度/灰度/反色滤镜 | ✅ **Contrast (1.5–2.0) + White Threshold 去底灰** [R1] | 🟡 仅有亮度暗化遮罩 + 自动去纯色边 | **P1/P2 必补（墨水屏刚需）**：用 GPU `ColorFilter` 矩阵即可低成本实现对比度 + 去底灰 + 灰阶，零重编码开销 |
| **单本内部章节目录（EPUB TOC / PDF Outline / 子目录）** | ✅ TOC | ✅ EPUB 目录 + 压缩包子文件夹树跳转 [K1][K2] | ❌ 单包视作单章 | ✅ 完整多级目录 + 缩略图 + 书签 | 🟡 仅有“系列内换书”目录，无**单本书内部章节**目录 | **P1 必补**：本地单行本（1 本 220 页含 8 话）需要跳话，不能只跳卷 |
| **页级书签 / 屏蔽特定页（跳过汉化尾页）** | 🟡 会话记录 | 🟡 用户高赞需求（屏蔽插播广告页） | ❌ | ✅ 页书签 + 笔记列表 | ❌ | **P2 实用增强**：支持单页打书签 + 识别 `ComicInfo` `Delete` 页 |
| **墨水屏深度控制（全刷间隔 / 硬件键）** | ❌ 无 Android | ❌ 无 Android | 🟡 纯黑/白主题 + 关动画 + 音量键 | ✅ **Boox EPD 直驱 + 每 N 页全刷防残影** [R2] | ✅ 自动探测 + 纸白零动画 + 音量键 | **我们已领先**，后续补“每 N 页闪白/黑全刷”与对比度滤镜即封神 |

---

## 6. 竞品痛点总结与 Yomu 的差异化破局点

综合以上调研，当前本地漫画阅读器市场存在明显的**“平台割裂”与“偏科严重”**：

1. **iOS 阵营（Panels / 可达 / Aidoku）**：
   - Panels 颜值最高，但把 iCloud 目录、Wi-Fi 传书、SMB、OPDS、图像滤镜全部放进昂贵的订阅制，且**对合扫宽图切分、中文乱码压缩包支持弱，永远没有 Android/墨水屏版**；
   - 可达阅读器功能极其接地气，但界面偏传统工具风，同样没有 Android 与墨水屏客户端；
   - Aidoku 免费开源，但本地阅读仅支持 `.cbz` 沙盒导入，2026 年 11 月仍存在本地导入封面丢失 Bug（Issue #1144）[A1]。
2. **Android 与墨水屏阵营（Mihon / KOReader / Kuro / CDisplayEx）**：
   - Mihon 是追更神器，但本地源强制要求二级目录结构，**不支持 PDF**，UI 是标准 Material 列表；
   - KOReader 在墨水屏上图像处理无敌，但复古菜单迷宫劝退 90% 普通用户，且对漫画型 EPUB 支持差 [R1]；
   - Kuro / CDisplayEx 免费版带广告，不支持 EPUB。

### Yomu 的产品破局定位

> **「一套优雅克制的现代设计语言，打通本地文件夹、电子墨水屏与自建 Komga 服务器。」**

我们在转型通用阅读器时，**不需要做网盘全家桶或图源爬虫**，只需精准击穿以下 5 个核心体验点，就能形成独一无二的竞争力：

1. **零门槛免登录启动 + 本地/Komga 无缝双栖**：首次打开即可直接导入本地漫画或挂载设备文件夹；有 NAS 的用户随时添加 Komga 服务器，两者共享同一套「正在读」、阅读热力图统计（`Insights`）、阅读器预设与液态玻璃书架。
2. **现代容器全兼容与中文环境零乱码**：原生随机流式读取 `CBZ / ZIP / 图片目录 / 漫画 EPUB / PDF / CBR(RAR5) / CB7`，内置文件头魔数嗅探与 `UTF-8 → GBK / Shift-JIS` 文件名自动回退，压缩包秒开不占双份存储。
3. **尊重用户习惯的混合书库组织**：iOS 暴露系统「文件」App 目录 + 安全书签挂载外部/iCloud 目录；Android 基于 SAF 游标高速索引外部目录；内置免数据线的局域网 **Wi-Fi 拖拽传书**；支持 `ComicInfo.xml` + 智能文件名卷号聚合 + 文件夹原始视图。
4. **专为单行本扫图打磨的阅读细节**：补齐**宽幅双页扫图自动切分 + 竖屏长按临时合页**、**超长条漫分片渲染**、**宽封面自动裁半页**与**单行本内嵌章节目录（EPUB TOC / PDF Outline / `ComicInfo` 书签）**。
5. **全行业独一份的“设计感 + 墨水屏硬核实力”结合**：在 Boox / 海信等墨水屏上结合已有的自动探测零动画底座，加上 **老扫图对比度/去底灰漂白滤镜**，直接接管墨水屏本地漫画用户的最高频刚需。

> **配套落地规格**：基于本报告拆解的架构演进方案、数据表设计、依赖选型与 32 项分阶段需求清单，详见 [local-comic-requirements-plan-2026-11.md](local-comic-requirements-plan-2026-11.md)。

---

## 7. 证据与参考来源

### Panels（官方指南与产品页）
- [P1] Supported files（CBZ/CBR/CB7/PDF/Comic EPUB 及内部图片格式含 JXL/AVIF）：<https://guides.panels.app/import-content/supported-files>
- [P2] How libraries work（文件夹即集合、本地目录/外接盘/iCloud/OPDS）：<https://guides.panels.app/libraries/how-libraries-work>
- [P3] From your Mac or device（Finder 数据线、AirDrop、内置 Web Server、Files 导入与拖拽）：<https://guides.panels.app/import-content/from-your-device>
- [P4] iCloud Drive libraries（封面提取后释放原文件、iOS 自动卸载与 `Keep Downloaded` 机制）：<https://guides.panels.app/libraries/icloud-drive>
- [P5] From cloud services（Dropbox / OneDrive / SMB / Google Drive 下线说明）：<https://guides.panels.app/import-content/cloud-services>
- [P6] FAQs（账号同步边界、OPDS 流式限制、Panels 4 预告）：<https://guides.panels.app/faqs>

### 可达阅读器 / Keda Reader（官方商店、更新日志与技术说明）
- [K1] App Store 官方详情与 2.1.10–2.1.15 更新日志（格式清单、加密包中文密码、画面滤镜、Wi-Fi 传书文件夹与密码、魔数后缀识别、临时合页）：<https://apps.apple.com/cn/app/%E5%8F%AF%E8%BE%BE%E9%98%85%E8%AF%BB%E5%99%A8-%E7%A6%BB%E7%BA%BF%E5%9B%BE%E7%89%87%E9%98%85%E8%AF%BB%E5%99%A8/id1545372338>
- [K2] 官方更新日志（2.0.2–2.1.10：挂载外部目录免复制、7z 分卷、宽图封面左右半页裁切、EPUB 内置目录、PDF 流式）：<https://blog.kedareader.com/posts/kedamanga-changelog/>
- [K3] 作者架构自述（ZIP Central Directory 流式随机读取原理、嵌套压缩包、大图切分/小图合并）：<https://github.com/xiaogdgenuine/kedamanga-web/issues/5>
- [K4] 官网与导入教程概览：<https://keda.fun/>

### Mihon（官方文档与源码仓库）
- [M1] Local source 官方指南（`<storage>/local/<Series>/<Chapter>` 结构、`.nomedia`、ZIP/CBZ/RAR/CBR/EPUB 支持边界）：<https://mihon.app/docs/guides/local-source/>
- [M2] Mihon Releases & `CHANGELOG.md`（v0.17.0 新增 7z/RAR5；v0.19.1–v0.21.3 `ComicInfo.xml` 解析、宽页切分、长图阅读器直切、AVIF/JXL/HEIF/JP2 解码器）：<https://github.com/mihonapp/mihon/blob/main/CHANGELOG.md>、<https://mihon.app/changelogs/>
- [M3] `ComicInfo.kt` 元数据映射源码：<https://github.com/mihonapp/mihon>

### KOReader、Kuro Reader+、CDisplayEx、YACReader 与 Aidoku
- [R1] KOReader 2026.07 漫画与 CBZ 阅读配置详解（MuPDF 引擎、RTL 翻页、自动/半自动裁边、分栏 Zigzag、Contrast 与 White Threshold 去底灰）：<https://futurion.blog/koreader-settings-for-manga-and-comics-cbz-files-right-to-left-page-turns-and-contrast-on-e-ink/>、<https://koreader.rocks/koreader-user-guide.pdf>
- [R2] KOReader Boox 墨水屏刷新与防残影配置：<https://futurion.blog/how-to-set-up-koreader-on-a-boox-tablet-page-buttons-refresh-fonts-and-progress-sync/>
- [T1] 2026-10 Android 主流漫画阅读器横向核查（CDisplayEx / Kuro Reader / YACReader 3.41.0 / TritonPanels 格式与协议对比）：<https://tritonpanels.tritonapps.com/guides/best-comic-reader-apps-android>
- [U1] Kuro Reader 功能核查（CBZ/CBR/CBT/CB7/PDF、`ComicInfo` 系列/作者/年份索引、自定义收藏集、SMB）：<https://www.clubic.com/telecharger-fiche437820-kuro-reader.html>
- [A1] Aidoku Local CBZ 导入现状与封面提取缺陷（Issue #1144, 2026-11-24）：<https://github.com/Aidoku/Aidoku/issues/1144>
- [A2] Aidoku README（Built-in Local CBZ 说明）：<https://github.com/Aidoku/Aidoku>

### 行业元数据与系统存储规范
- [C1] The Anansi Project — `ComicInfo.xml` v2.0 / v2.1 Schema 官方文档（`Manga="YesAndRightToLeft"`、`ComicPageInfo`、`FrontCover`/`DoublePage`/`Delete`/`Bookmark`）：<https://anansi-project.github.io/docs/comicinfo/documentation>、<https://github.com/anansi-project/comicinfo>
- [C2] CBZ 容器与阅读器通用排序/过滤规则汇总：<https://fileformats.dev/cbz>
- [S1] Android Developers — Storage Access Framework `ACTION_OPEN_DOCUMENT_TREE` 根目录限制与 `takePersistableUriPermission` 规范：<https://developer.android.com/training/data-storage/shared/documents-files>
