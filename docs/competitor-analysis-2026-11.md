# Yomu（KomgaNative）× 2026 主流开源/商业漫画阅读器深度竞品对比分析

> **盘点时间**：2026-11-26  
> **我方产品基线**：`Yomu`（`v0.2.0+2`，HEAD `510430d`）——已完成核心体验 `W0`–`W6`（42 项）、架构治理 `ARC-01`–`ARC-12`、本地/多源双栖一期 `LMA-01`–`LMA-12`、本地阅读器二期 `LMB-01`–`LMB-13`（含宽页切分与临时合页、超长条漫分片、图像增强滤镜、漫画 EPUB、书内章节与书签、Shift-JIS/GBK 转码与嵌套拆包、Wi-Fi 传书、SAF/iOS Bookmark 外部目录挂载、增量扫描与本地管理中心、文件夹树双模视图、原生 PDF、Android CB7/RAR4 与加密解锁）以及多源架构加固 `P0`–`P3`。  
> **调研对象**：覆盖市面上 **10 款代表性主流开源与商业漫画阅读器**（Panels、可达阅读器 Keda、Tachimanga、YACReader、CDisplayEx / Kuro Reader+ / Perfect Viewer、Mihon & Komikku、Aidoku、Suwatte、Komelia、KOReader & Boox NeoReader）。  
> **真值准则**：所有竞品结论均源自 2026 年官方文档、开源仓库 Releases/Changelog 与商店页面（见 §7）；所有我方现状与短板均核对本仓库源码（附文件路径），绝不靠印象臆断。

---

## 0. 结论先行（Executive Summary）

经过本轮完整本地化演进，**Yomu 已经从单一的“Komga 配套客户端”跃迁为“跨 iOS / Android / 墨水屏的现代本地 + Komga 双栖漫画阅读器”**。横向对比 2026 年主流竞品，我们的真实段位与核心差距可浓缩为以下 6 条结论：

1. **阅读器主体与视觉设计已稳居第一梯队**：单页/双页/条漫/横屏自动双页、铰接书脊 3D 卷页、5 种点击区、宽页自动切分 + 竖屏临时合页、超长条漫分片、对比度/去底灰滤镜、按系列完整覆盖 + 命名预设、页级书签 + 书内目录、阅读热力图（Insights）——这套组合在**跨平台统一质感**上已经超过绝大多数开源竞品，并在双页卷页、按系列覆盖粒度、墨水屏免配置自适应上形成明显优势。
2. **最紧迫的“隐性短板”藏在底层格式与双端对称性里**（不看源码容易误以为已做完）：
   - **iOS 端无法解压 `.cbr`（RAR）与 `.cb7`（7z）**：`NativeArchiveBridgePlugin` 目前是返回 `UNSUPPORTED` 的占位桥（`apps/app/ios/Runner/SceneDelegate.swift:411`）；
   - **Android 端不支持 RAR5**：`junrar 7.5.5` 遇 RAR5 明确抛 `UnsupportedRarV5Exception`（`NativeArchiveHandler.kt:79`）；
   - **ZIP 仅支持传统 ZipCrypto，不支持 WinZip AES-256**（`zip_entry_extractor.dart:80`）；
   - **新一代图片编码缺失**：`sniffImageDimensions` 仅支持 PNG/JPEG/WebP/GIF/BMP，缺 **AVIF / HEIC / JPEG XL (JXL)** 尺寸嗅探与解码（对比 Panels、可达、Mihon 已全面支持）。
3. **跨设备与网络协议存在结构性空白（本地用户与非 Komga NAS 用户的最大流失点）**：
   - 我们对 Komga 的原生 REST + Outbox 对账是行业顶配，但**不支持 WebDAV（含 Range 流式直读）、SMB v2/v3、OPDS 1.2/2.0、Kavita、Suwayomi**；
   - **纯本地漫画零跨设备同步**，且当前备份（`PrefsBackup v1`）**仅通过剪贴板导出阅读偏好与设置**，不包含本地进度、阅读历史、页级书签、本地收藏集与元数据修改——换机或重装即丢失用户资产。
4. **阅读器还有 4 处高频交互“临门一脚”的体验落差**：
   - **条漫（Vertical）模式不支持双指捏合缩放 / 双击缩放**，也无条漫页间距与左右边距调节（Komikku / Suwatte / Panels / 可达均支持）；
   - **缺少单指缩放（双击按住上下滑）与局部放大镜**（Panels / 可达 / Perfect Viewer 标配，单手手机党极高频）；
   - **缺少 AI/启发式分格阅读（Guided View / Panels View）与 OCR 划词词典/离线翻译**（2026 年 Panels 4、Komelia v0.17+、Aidoku v0.9、YACReader 均将其推为核心卖点）；
   - **缺少 `ComicInfo.xml` `DoublePage`/`Delete` 页级指令与手动屏蔽汉化组插播广告页**（`LMB-14`）。
5. **大库管理与墨水屏“最后一公里”尚未封顶**：
   - 本地书架搜索当前是**全表读入内存过滤**（`local_catalog_query_dao.dart:64`），万本大库必卡顿，缺 SQLite FTS5 与高级搜索语法；
   - 墨水屏虽然已领跑商业/开源主流漫画 App，但对比 KOReader / Boox NeoReader 仍缺**“每 N 页全刷防残影”**、厂商 EPD 刷新模式直控与 6 寸小屏四宫格漫游；
   - 缺少**在线元数据刮削 / `ComicInfo.xml` 写回**、**相册选图换封面**、**外部追踪器（AniList / Bangumi / MAL）**与**生物识别隐私锁**。
6. **国际化与平台覆盖仍偏窄**：仅支持英文与简体中文（2 种语言 vs Aidoku 41 种 / Panels 12 种），无桌面端（macOS/Windows/Linux），无 iPadOS 拖拽导入/多窗口，无手柄/摇杆支持，且尚未上架主流商店。

---

## 1. 2026 主流竞品全景画像

为了避免“拿苹果比橘子”，本次将 10 款主流竞品按**商业模式 × 核心阵地**划分为四大阵营：

| 阵营 | 产品 | 调研基线版本 | 平台覆盖 | 商业模式 | 核心定位与 2026 杀手锏 |
|---|---|---|---|---|---|
| **iOS 商业标杆** | **Panels** | 3.13.11（2026-11）+ Panels 4 预告 | iPhone / iPad / Mac | 免费 + 订阅/买断 | 颜值天花板；iCloud/SMB/OPDS/Web Server、Live Text 翻译与角色贴纸、Panels View（4.0 升级 Dual View）、iPhone Duo 折叠屏适配 [P1][P2][P3] |
| **iOS 中文区标杆** | **可达阅读器（Keda）** | 2.5.1（2026-11） | iPhone / iPad / Mac | 免费 + 内购买断 | 中文生态本地/NAS 之王；**WebDAV/SMB Range 流式直读**、全格式含 RAR5/嵌套包/纯图 MOBI/中文密码、Waifu2x/Anime4K 超分、宽图切分与临时合页、Wi-Fi 传书打包下载、纸张纹理与场景模式 [K1][K2] |
| **iOS 追漫商业标杆** | **Tachimanga** | v5.3–5.5（2026-11） | iPhone / iPad | 免费 + Premium 内购 | iOS 26 液态玻璃重塑；多设备云同步（库/历史/书签）、**Komga/Kavita/Suwayomi 增强追踪** + Bangumi/MAL/AniList 追踪、本地 CBZ/EPUB/RAR4 [TM1][TM2] |
| **全平台商业生态** | **YACReader** | 10.5.1 / iOS 3.41 / Android 1.12（2026-11） | Win / Mac / Linux / iOS / Android / NAS | 桌面开源免费，移动端买断 | 桌面+NAS+移动端闭环；Comic Vine 刮削、智能列表（Smart Lists）、缺卷追踪、**iOS 离线隐私翻译**、双端分格阅读（Guided Reading）、全格式含 RAR5 [Y1][Y2] |
| **Android 商业本地三杰** | **CDisplayEx / Kuro Reader+ / Perfect Viewer** | 2026-08~10 在售版 | Android（主） | 免费（广告/功能限制）+ 付费 Pro | **CDisplayEx**：Komga/Kavita + SMB 流式 + S-Pen；**Kuro+**：按作者/年份/标签/文件夹多维分面 + SMB；**Perfect Viewer**：Lanczos3 缩放滤镜、气泡放大镜、FTP/SFTP/OPDS/Chromecast [CD1][KR1][PV1] |
| **Android 开源标准** | **Mihon & Komikku** | Mihon v0.21.3 / Komikku v1.14.1（2026-10/07） | Android（含墨水屏） | 免费开源（Apache-2.0） | Android 事实标准；**复杂布尔/字段搜索语法**、AVIF/JXL/HEIF 全解码、条漫缩放与宽图自动缩放、**Komikku WebDAV/SyncYomi 跨设备同步**、脱敏日志、断点续传下载、漫画笔记 [M1][KM1] |
| **iOS 开源双雄** | **Aidoku & Suwatte** | Aidoku v0.9 / Suwatte v7.2.1（2026-09/08） | iPhone / iPad / Mac | 免费开源（GPL-3.0 / 社区） | **Aidoku**：41 种语言、**iOS 18+ OCR + Yomitan 离线日语词典**、Komga/Kavita/Suwayomi + 镜像地址；**Suwatte**：**OPDS 1/2 + Komga/Kavita**、PDF/EPUB/小说全栈、自动定时备份 [A1][S1] |
| **Komga 开源宿敌** | **Komelia** | v0.20.0（2026-09） | Android / Win / Linux（无 iOS） | 免费开源（Apache-2.0） | 专为 Komga 打造的 Kotlin Multiplatform 原生端；**端侧 RF-DETR AI 分格阅读**、ONNX 超分、**Komf 自动刮削元数据**、服务端全量编辑、自定义首页筛选、内置流式 EPUB、离线模式 [KL1][KL2] |
| **墨水屏硬核标杆** | **KOReader & Boox NeoReader** | KOReader 2026.07.1 / NeoReader（2026） | Android 墨水屏 / Kindle / Kobo / Linux | KOReader 开源（AGPL）；NeoReader 随硬件内置 | 墨水屏漫画天花板；Contrast/White Threshold/Dewatermark/软件与硬件抖动、**每 N 页全刷与 Regal/HD 刷新直控**、4/9 宫格分栏漫游、手写批注、进度同步服务器 [R1][R2][B1] |
| **我方产品** | **Yomu** | **v0.2.0+2**（2026-11） | **iOS / Android / Android 墨水屏** | 开源免费 / 无广告 | **三端一致的液态玻璃设计语言 + 深度 Komga 原生双栖 + 完整本地引擎 + 墨水屏自动适配** |

---

## 2. 核心能力横向对比矩阵

图例：`✅` 完整支持 / `🟡` 部分支持或存在平台限制 / `❌` 缺失 / `🔷` Yomu 领先或独有 / `🚫` 战略明确不做。

### 2.1 本地容器、加密与底层解码

| 能力项 | Panels | 可达 Keda | YACReader | Mihon / Komikku | CDisplayEx / Kuro+ | KOReader | Aidoku / Suwatte | **Yomu 现状（源码核验）** | **差距判定** |
|---|---|---|---|---|---|---|---|---|---|
| **CBZ / ZIP（ZIP64 + 随机流式）** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ 纯 Dart Central Directory + Isolate 卸载 | ✅ 对齐 |
| **图片文件夹（原位 & 导入）** | ✅ | ✅ | 🟡 导入 | ✅ | ✅ | ✅ | 🟡 沙盒 | ✅ 原位挂载 + 沙盒导入 + 文件夹树 | ✅ 对齐 |
| **漫画型 EPUB（纯图/固定版式）** | ✅ | ✅（含 TOC） | ❌ | ✅ | ❌ | 🟡 | Suwatte ✅ | ✅ OPF 元数据 + RTL + EPUB2/3 TOC + 纯文字拦截 | ✅ 第一梯队 |
| **原生 PDF（缩放重绘 + 大纲）** | ✅ | ✅（含流式） | ✅ | ❌ | ✅ | ✅ MuPDF | Suwatte ✅ | ✅ Android `PdfRenderer` + iOS `PDFKit` + 大纲 + 密码 | ✅ 强于 Mihon/Aidoku |
| **CBR / RAR4（含固实包）** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ❌ / 🟡 | 🟡 **仅 Android**（`junrar` + 滑动窗口）；**iOS 占位不支持** | ❌ **iOS 严重短板** |
| **CBR / RAR5** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ❌ | ❌ **双端均不支持**（Android `junrar` 明确拒 RAR5，iOS 占位） | ❌ **高优格式缺口** |
| **CB7 / 7z（LZMA2 固实）** | ✅ | ✅（含分卷） | ✅ | ✅ | ✅ | ❌ | ❌ | 🟡 **仅 Android**（`commons-compress`）；**iOS 占位不支持** | ❌ **iOS 严重短板** |
| **CBT / TAR** | ❌ | 🟡 | ✅ | ❌ | ✅ | ✅ | ❌ | ✅ 纯 Dart 512B 偏移随机读 | 🔷 优于多数 |
| **纯图 MOBI / AZW3** | ❌ | ✅ | ❌ | ❌ | ❌ | 🟡 | ❌ | ❌ | 🟡 中文区次要缺口 |
| **纯文字流式 EPUB / 轻小说** | 🚫 | 🚫 | ❌ | ❌ | ❌ | ✅ | ✅（双支持） | 🚫 明确不做（保持漫画专注） | 🚫 有意边界 |
| **伪后缀魔数嗅探** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | 🟡 | ✅ `sniffContainerMagic`（ZIP/EPUB/TAR/PDF/RAR/7z） | ✅ 对齐 |
| **Shift-JIS / GBK 文件名转码** | 🟡 | ✅ | 🟡 | 🟡 | 🟡 | ✅ | ❌ | ✅ 纯 Dart 内置码表真转码 | 🔷 中文/日文区领先 |
| **嵌套压缩包（合集包内套卷）** | ❌ | ✅ 直接浏览 | ❌ | ❌ 拍平 | ❌ | ❌ | ❌ | ✅ 导入时自动拆包归系列（外部挂载暂不直接展开） | 🟡 强于多数，略逊可达 |
| **加密包 + 中文密码** | ❌ | ✅（ZIP/RAR/7z） | ❌ | ❌ | 🟡 | ✅ PDF | ❌ | 🟡 ZipCrypto（多编码探测）+ Android 7z/RAR4 + PDF；**缺 ZIP AES-256 与 iOS RAR/7z** | 🟡 强于欧美竞品，缺 AES |
| **现代图片编码（AVIF / HEIC / JXL）** | ✅（含 JXL） | ✅（HEIC/AVIF/APNG） | 🟡 | ✅（含 JXL/JP2） | 🟡 | 🟡 | 🟡 系统 | ❌ 仅嗅探 PNG/JPEG/WebP/GIF/BMP；**无 AVIF/HEIC/JXL 嗅探与 Android JXL 解码** | ❌ 2026 存量压制组刚需 |

> **关键代码证据**：`apps/app/ios/Runner/SceneDelegate.swift:411-430`（iOS `yomu/native_archive` 直接返回 `UNSUPPORTED`）、`NativeArchiveHandler.kt:79-81`（`UnsupportedRarV5Exception`）、`zip_entry_extractor.dart:85`（不支持 method `99` AES）、`image_dimensions.dart:10-16`（仅嗅探 5 种传统格式）。

---

### 2.2 导入通道、远程协议与跨设备同步

| 能力项 | Panels | 可达 Keda | Tachimanga | YACReader | Mihon / Komikku | Aidoku / Suwatte | Komelia | **Yomu 现状** | **差距判定** |
|---|---|---|---|---|---|---|---|---|---|
| **沙盒托管 + iOS「文件」App 暴露** | ✅ | ✅ | ✅ | ✅ | ➖ | 🟡 | ➖ | ✅ 支持 + iOS Files 自发现 | ✅ 对齐 |
| **外部目录原位零拷贝挂载** | ✅（本地/U盘/iCloud） | ✅（目录/硬盘） | ❌ | 🟡 | ✅ SAF | Suwatte ✅ iCloud | ❌ | ✅ Android SAF + iOS Bookmark + `.nomedia` + `.icloud` 占位感知 | ✅ 第一梯队 |
| **系统分享 / Open With 外部打开** | ✅ | ✅ | 🟡 | ✅ | 🟡 | ✅ | ❌ | ✅ 支持外部打开 | ✅ 对齐 |
| **内置 Wi-Fi 局域网传书** | ✅（Premium） | ✅（上传+打包下载+文件管理） | ❌ | ✅ | ❌ | ❌ | ❌ | ✅ 拖拽上传文件夹 + 默认 6 位 PIN + 限流（缺反向打包下载与网页删改） | 🔷 领先多数开源；🟡 略逊可达 |
| **Komga 原生 REST 深度接入** | 🟡 仅 OPDS | 🟡 仅 OPDS | 🟡 扩展+追踪 | ❌ | 🟡 扩展 | 🟡 扩展+追踪 | ✅ 全功能含管理 | ✅ 原生 REST + 收藏集/阅读列表 + Outbox 对账 + TOFU | 🔷 体验领先多数；🟡 管理深度逊于 Komelia |
| **Kavita / Suwayomi 原生支持** | 🟡 OPDS | 🟡 OPDS | ✅ 增强追踪 | ❌ | ✅ 扩展 | ✅ 内置 | ❌ | ❌ 仅 Komga | ❌ 自建库用户重要缺口 |
| **通用 OPDS 1.2 / 2.0 协议** | ✅（1.2 + 2.0） | ✅ | ❌ | ❌ | 🟡 | Suwatte ✅（1+2） | ❌ | ❌ | ❌ 泛自建库入口缺失 |
| **WebDAV 挂载与 Range 流式直读** | ❌ | ✅ **Range 秒开** | ❌ | ❌ | Komikku 同步 | ❌ | ❌ | ❌（排在 `LMB-17`） | ❌ **NAS/网盘中转高优缺口** |
| **SMB (v2/v3) 局域网共享** | ✅（Premium） | ✅ **Range 流式** | ❌ | ❌ | ❌ | ❌ | ❌ | ❌（排在 `LMB-18`） | ❌ **家庭 NAS 高优缺口** |
| **服务器内外网双地址 / 自动镜像** | ❌ | ✅ 内外网切换 | ❌ | ❌ | ❌ | Aidoku ✅ Mirrors | 🟡 LAN 权限 | ❌ 仅单 URL | ❌ 自建 NAS 高频痛点 |
| **商业云盘（Dropbox / OneDrive / 115 等）** | ✅ Dropbox/OneDrive | ✅ 115/阿里/百度/OneDrive | ❌ | ✅ | ❌ | ❌ | ❌ | 🟡 iCloud 经 Files 挂载，无直连网盘 SDK | 🟡 建议走 WebDAV 替代私有 SDK |
| **本地漫画跨设备进度/书签同步** | ✅ Panels/iCloud | 🟡 | ✅ 云同步 | ✅ 桌面同步 | **Komikku ✅ WebDAV / SyncYomi** | Aidoku 🟡 iCloud | ➖ 服务端 | ❌ **纯本地无跨设备同步**（仅 Komga 有服务端对账） | ❌ **核心体验断层** |
| **完整备份与恢复（文件 + 自动计划）** | ✅ 云端 | 🟡 | ✅ | ✅ | ✅ `.tachibk` + 自动备份 | ✅ `.aib` / 自动备份 | ➖ | 🟡 **仅剪贴板 JSON 备份偏好/设置/置顶**，不含本地进度/历史/书签/收藏集 | ❌ **换机丢资产风险** |

---

### 2.3 阅读器核心体验与高级交互

| 能力项 | Panels | 可达 Keda | YACReader | Mihon / Komikku | Aidoku / Suwatte | Komelia | KOReader / NeoReader | **Yomu 现状** | **差距判定** |
|---|---|---|---|---|---|---|---|---|---|
| **单页 / 双页 / 条漫 / 自动横屏双页** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ + 平板默认排版开关 | ✅ 对齐 |
| **横向连续滚动 / 带间距条漫 / 边距调节** | ✅ 横向连续 | ✅ | ✅ 条漫边距 | ✅ 边距/间距 | Aidoku ✅ 带间隙 | ✅ | ✅ | ❌ 条漫无页间距/左右边距调节；无横向连续 | 🟡 中等体验缺口 |
| **3D 铰接书脊卷页动画** | ✅ 卷页 | ✅ | ❌ | ❌ | ❌ | ❌ | ❌ | ✅ **双页带书脊铰接 + 纸背渲染** + 平移/淡入/瞬切 | 🔷 行业独有亮点 |
| **条漫模式双指捏合 / 双击缩放** | ✅ | ✅ | ✅ | **Komikku ✅** | **Suwatte ✅** | ✅ | ➖ | ❌ **`ReaderVerticalView` 不可缩放** | ❌ **高频阅读痛点** |
| **单指缩放（双击拖拽） / 气泡放大镜** | ✅ 单指缩放 | ✅ 可调速单指缩放 | ❌ | ❌ | ❌ | ❌ | ❌ | ❌（Perfect Viewer 另有气泡放大镜） | ❌ 单手手机党高优缺口 |
| **宽幅合扫页自动切分 + 临时合页** | ❌ | ✅ 切分+临时合页 | ❌ | ✅ 切分 + 自动缩放宽图 | 🟡 切分 | ✅ | 🟡 分栏 | ✅ **自动切分（RTL/LTR）+ 竖屏「合页」按钮** | 🔷 追平可达，领先欧美 |
| **超长条漫自动分片防 OOM/纹理越界** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ➖ | ✅ >4096px 自动分片 | ✅ 对齐 |
| **双页分组偏移持久化（Cover Shift）** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ 长按缩略图设定并按书持久化 | ✅ 对齐 |
| **AI / 启发式分格逐格阅读（Guided View）** | ✅ Panels View（4.0 + Dual View） | ❌ | ✅ 双端 Guided | ❌ | ❌ | ✅ **端侧 RF-DETR AI 分格** | ✅ 边框 Panel Zoom / 9 宫格 | ❌ | ❌ **2026 显著趋势差距** |
| **OCR / Live Text / 划词词典 / 离线翻译** | ✅ Live Text + 翻译 + 贴纸 | ❌ | ✅ **iOS 离线翻译** | ❌ | **Aidoku ✅ OCR + Yomitan 词典** | ❌ | ✅ 词典/翻译 | ❌ | ❌ 生肉/外文漫画用户大痛点 |
| **图像增强滤镜（对比度/去底灰/去黄/灰阶）** | ✅ 降噪/锐化/去摩尔纹 | ✅ 去灰/黑白/AI 超分 | ✅ 老扫图修复 | ✅ 色调/亮度/灰阶 | 🟡 实验超分 | ✅ ONNX 超分 + libvips | ✅ Contrast / White Threshold / 抖动 | ✅ 4×5 矩阵（对比度/去底灰/去黄/灰阶/墨水屏预设）；**缺锐化/去摩尔纹/超分** | 🟡 基础已齐，高阶画质有差距 |
| **自动裁边 / 手动裁边 / 屏蔽广告页** | ✅ 去边 | ✅ + 呼声高 | ✅ 去边 | ✅ 裁边 | ✅ 裁边 | ✅ | ✅ 自动/半自动/手动裁边 | 🟡 仅自动纯色去白边；**缺手动裁边、缺 `ComicInfo` `Delete` 跳页、缺手动屏蔽页** | 🟡 实用细节缺口 |
| **点击区自定义 + 反转 + 双击开关** | 🟡 快捷键为主 | ✅ | ✅ 热区 | ✅ 6 种预设 | ✅ 5 种预设 | ✅ | ✅ 高度自定义 | ✅ 5 种预设 + 反转 + 双击开关 | ✅ 对齐 |
| **条漫自动滚动** | ❌ | ✅ | ❌ | ❌ | Aidoku ✅ | ❌ | ✅ 自动翻页 | ✅ 1–10 档 + 触摸即停 + 墨水屏禁用 | 🔷 领先多数 |
| **书内章节 TOC + 系列切卷 + 通用书签** | ✅ TOC | ✅ TOC+嵌套 | ✅ | ✅ 章节+书签 | ✅ 章节 | ✅ | ✅ 多级 TOC + 笔记 | ✅ 分段 TOC + 页书签（**缺书签备注编辑 UI**） | ✅ 仅缺书签笔记入口 |
| **跨卷无感连续翻页 / 预载下一卷** | 🟡 OPDS 不可 | ✅ 连续翻卷 | ✅ | ✅ 预载下一章 | Aidoku ✅ 跨章预载 | ✅ | ❌ | 🟡 书末按钮切下一本，**不能直接滑入下一卷或提前预载下卷首页** | 🟡 连续追卷流畅度差距 |
| **页码滑杆 / 缩略图条 / 阅读时长 / 隐身** | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ | ✅ 全部具备（滑杆+剩余页+分组缩略图+时长+隐身） | ✅ 第一梯队 |

---

### 2.4 电子墨水屏专项能力（核心差异化阵地）

| 能力项 | 主流商业/开源（Panels/Aidoku/Tachimanga/Komelia） | Mihon / Komikku | KOReader | Boox NeoReader | **Yomu 现状** | **差距判定** |
|---|---|---|---|---|---|---|
| **墨水屏自动硬件探测 + 零动画纯黑白主题** | ❌ 无适配 | 🟡 手动选纯黑/白主题+关动画 | ✅ | ✅ 原生内置 | ✅ **自动厂商探测 + 纸白墨边 + 零动画/阴影贯通阅读器** | 🔷 碾压主流漫画 App |
| **实体音量键 / 翻页键翻页** | ❌ | ✅ | ✅ | ✅ | ✅ Android 音量键消费（iOS 暂不支持） | ✅ 对齐 |
| **黑白漫对比度增强 + 去底灰漂白** | ❌ | 🟡 仅色调过滤 | ✅ Contrast + White Threshold + Dewatermark | ✅ 加粗/漂白/深色增强 | ✅ `einkCrisp` 预设 + 自定义对比度/白场阈值 | ✅ 已追上第一梯队 |
| **每 N 页自动全刷防残影** | ❌ | 🟡 仅闪黑/白过渡选项 | ✅ **每 N 页硬件/软件全刷** | ✅ 可配刷新频率 + 深度全刷 | ❌（排在 `LMB-15`） | ❌ **墨水屏最后一公里缺口** |
| **厂商 EPD 刷新模式直控（Regal/HD/Speed）** | ❌ | ❌ | ✅ Boox/Kindle/Kobo 直驱 | ✅ 原生模式切换 | ❌ | 🟡 进阶硬件控制缺口 |
| **6 寸小屏四宫格 / 分栏漫游（2×2 顺序推进）** | ❌ | ❌ | ✅ Columns/Rows + Zigzag + 重叠滑杆 | ✅ 4/9 宫格漫画模式 | ❌（仅有宽页 1 拆 2） | ❌ 6 寸/7 寸墨水屏看密字漫画痛点 |

---

### 2.5 书库组织、元数据、检索与安全隐私

| 能力项 | Panels | 可达 Keda | Tachimanga | YACReader | Mihon / Komikku | Kuro Reader+ | Komelia | **Yomu 现状** | **差距判定** |
|---|---|---|---|---|---|---|---|---|---|
| **多源聚合 + 统一首页/历史/统计** | 🟡 库隔离 | 🟡 | ✅ | 🟡 | ✅ | 🟡 | ❌ 单 Komga | ✅ `SourceRegistry`：编目按源分组 + 首页/历史/热力图跨源汇聚 | 🔷 架构优雅领先 |
| **网格/列表 + 文件夹树双模浏览** | ✅ | ✅ | ❌ 仅两级 | ✅ | ❌ 刚性两级 | ✅ | ❌ | ✅ 网格/列表/捏合缩放 + 本地文件夹树双模 | ✅ 第一梯队 |
| **多维分面浏览（按作者 / 年份 / 出版社 / 标签）** | 🟡 | ✅ 标签 | ✅ 分类 | ✅ Smart Lists | ✅ 分类+筛选 | ✅ **作者/年份/系列/文件夹/标签** | ✅ 复杂首页筛选 | 🟡 仅筛选/搜索标签，**无按作者/出版社/年份独立浏览视图** | 🟡 大库整理体验差距 |
| **全文搜索性能与高级查询语法** | ✅ 重写索引器 | ✅ | ✅ | ✅ 查询语法 | ✅ **`&&`/`||`/`-`/`unread>`/`author:`** | ✅ | ✅ 服务端 | 🟡 **本地搜索全表加载内存过滤**，缺 SQLite FTS5 与布尔/字段语法 | ❌ **大库性能与精准度短板** |
| **本地元数据编辑 + 系列合并/拆分** | 🟡 文件夹移动 | ✅ 批量重命名 | 🟡 手写 JSON | ✅ | 🟡 | 🟡 | ❌ 无本地 | ✅ 手动编辑元数据 + 合并/拆分 + 锁定防覆盖 | 🔷 领先多数 |
| **自定义封面（当前页 / 相册选图 / 宽封裁半开关）** | ✅ | ✅ 含宽封裁半 | 🟡 `cover.jpg` | ✅ | ✅ 相册选图 | 🟡 | ✅ 服务端 | 🟡 支持当前页设封面与 sidecar 封面，**缺相册选图与宽封裁半开关**（`LMB-16`） | 🟡 细节未闭环 |
| **在线元数据刮削 + `ComicInfo.xml` 写回** | ❌ | ❌ | ❌ | ✅ Comic Vine | 🟡 写 `ComicInfo` | ❌ | ✅ **Komf 自动识别** | ❌ 只读 `ComicInfo.xml`，**不能写回、不能在线刮削**（`LMB-19`） | ❌ 整理党高优缺口 |
| **Komga 服务端元数据编辑 / 扫描 / 阅读列表写操作** | ❌ | ❌ | ❌ | ❌ | ❌ | ❌ | ✅ **完整管理能力** | 🟡 仅支持服务端收藏集新建/改名/删，**不支持编辑元数据、写阅读列表或触发扫描** | 🟡 对比 Komelia 有差距 |
| **外部追漫追踪器（AniList / MAL / Bangumi / MangaBaka）** | ❌ | ❌ | ✅ 5 家 + 增强追踪 | ❌ | ✅ 10+ 追踪器 | ❌ | 🟡 Komf | ❌ | ❌ 二次元核心用户常见诉求 |
| **阅读历史 + 热力图统计（Insights）** | 🟡 4.0 预告 | ❌ | ✅ 历史 | 🟡 | ✅ 历史+统计 | ✅ 历史 | ❌ | ✅ 按天历史 + 连续天数 + 12 周热力图（缺历史筛选与批量删） | 🔷 已领先 Panels/Komelia |
| **系列个人笔记 / 评分** | ❌ | ❌ | ✅ 评分(追踪) | ✅ 评分 | **Komikku ✅ 无限字数笔记** | ❌ | ❌ | ❌ | 🟡 轻度差距 |
| **隐私锁 / 生物识别锁 / 隐藏书架** | ✅ Face ID / 密码 | ✅ 长按 Tab 隐私模式 | ✅ App 锁 | ✅ 家长控制 | ✅ 生物识别 + 隐私模式 | ❌ | ❌ | 🟡 仅有阅读器隐身模式（不记进度/历史），**无 App/书架密码与 Face ID 锁** | ❌ 家庭/共用设备明显缺口 |

---

### 2.6 平台覆盖、外设交互、无障碍与分发

| 能力项 | Panels | 可达 Keda | YACReader | Mihon / Komikku | Aidoku / Suwatte | Komelia | **Yomu 现状** | **差距判定** |
|---|---|---|---|---|---|---|---|---|
| **移动端双平台（iOS + Android）** | ❌ 仅 Apple | ❌ 仅 Apple | ✅ | ❌ 仅 Android | ❌ 仅 Apple | ❌ 无 iOS | ✅ **iOS + Android + 墨水屏三端统一** | 🔷 **罕见跨端壁垒** |
| **桌面端（macOS / Windows / Linux）** | ✅ macOS | ✅ macOS | ✅ 全桌面 | ❌ | ✅ macOS | ✅ Win/Linux | ❌ 仅移动端 | ❌ 重度用户缺桌面协同 |
| **平板 / 折叠屏深度适配** | ✅ 侧栏 + **iPhone Duo 折叠屏** | ✅ iPad 专属 | ✅ iPad 分屏 | 🟡 | ✅ iPad 多窗口 | ✅ 平板断点 | ✅ NavigationRail + 书架两栏 + 详情两栏 + 平板排版；**缺 iPad 拖拽导入、多窗口、折叠屏铰链感知** | 🟡 中等差距 |
| **外设输入（键盘 / 翻页器 / 手柄 / 手写笔）** | ✅ 键盘/翻页器/手柄 | ✅ 蓝牙键盘列表 + **手柄摇杆滚条漫** | ✅ 键盘 | ✅ 音量键 | ✅ 键盘 | ✅ 键鼠滚轮 | 🟡 阅读器键盘 + Android 音量键；**缺手柄、iPad 快捷键浮层、全局键盘导航、S-Pen** | 🟡 进阶外设差距 |
| **国际化（i18n）** | 12 种语言 | 4 种语言 | 10+ 种 | 50+ 种 | **Aidoku 41 种** | 多语言（含简中） | ❌ **仅英/简中 2 种**（缺日/繁中/西/法/韩） | ❌ 出海与社区传播瓶颈 |
| **无障碍 & 2.0× 动态字体** | ✅ 系统级 + Switch Control | 🟡 | 🟡 | ✅ | ✅ VoiceOver | 🟡 | 🟡 语义树测试 + 2.0× 金图（底栏与分段仍截断，缺真机 TalkBack/VoiceOver 走查） | 🟡 精细度差距 |
| **脱敏诊断日志与自更新 / 商店分发** | ✅ App Store | ✅ App Store | ✅ 双商店 | ✅ **脱敏日志** + 自更新 | ✅ TestFlight/App Store | ✅ Play / F-Droid / AUR / 自更新 | ❌ 无应用内脱敏日志导出、无版本检查、未上架商店 | ❌ 面向真实用户运维缺口 |

---

## 3. Yomu 已经建立、绝不能被冲淡的 7 大核心护城河

在补齐短板之前，必须明确我们**已经领先市场**的优势——后续所有演进都不得破坏这些根基：

1. **三端一致的现代美学 + 零广告纯净定位**：市面上同时覆盖 **iOS + Android + Android 墨水屏**、拥有自研液态玻璃视觉语言（`yomu_design_system`）且完全无广告、无订阅墙的漫画阅读器几乎是空白。
2. **双页铰接书脊 3D 卷页**：不仅有卷页着色器，还在双页模式下建模了书脊铰接与纸背下一屏渲染，同时在墨水屏/减少动态效果下零开销降级为瞬切。
3. **本地优先免登录 + 真多源双栖架构**：`SourceRegistry` + `SourceCapabilities` 解耦清晰，单源零负担，多源时编目清晰隔离、首页/历史/统计跨源融合，比 Aidoku/Tachimanga 把 Komga 当爬虫源塞进扩展列表优雅得多。
4. **Komga 服务端真值 + Outbox 对账 + TOFU 自签名证书**：断网可读、恢复自动对账、自签名 HTTPS 与反代子路径零配置门槛，可靠性远超 OPDS 客户端。
5. **面向中文/日文存量资源的原生容错**：Shift-JIS/GBK 老包转码、伪后缀魔数嗅探、嵌套合集包自动拆包、宽封面自动裁半、中文密码多编码探测、宽页切分 + 竖屏临时合页——直接击穿欧美阅读器在东亚漫画上的通病。
6. **按系列完整配置的零漂移体系**：纯不可变 `ReaderConfig` 让命名预设、按系列完整覆盖、按书双页分组完全不串台，且按 `sourceKey` 物理隔离。
7. **开箱即用的墨水屏原生一等公民待遇**：自动厂商探测贯通全应用与阅读器，叠加去底灰漂白滤镜，天然具备统治 Boox / 海信 / 文石用户群的潜质。

---

## 4. 六大高频真实场景的体验差距剖析

数据表之外，站在真实用户的日常动线上，有 **6 个最容易让用户“一秒劝退”或“觉得差点意思”的真实场景**：

### 场景 A：iPhone / iPad 用户收到朋友发的 `.cbr`（RAR5）或 `.cb7` 漫画包
- **竞品体验**：Panels / 可达 / YACReader 直接秒开阅读。
- **Yomu 现状**：iOS 端 `NativeArchiveBridgePlugin` 返回 `UNSUPPORTED`，直接打不开；即使在 Android 端，遇到 RAR5 压缩包也会报错 `UnsupportedRarV5Exception`。
- **结论**：这是**本地阅读器“完整性”上的第一号口碑风险**——宣称支持本地漫画，但 iOS 打不开 CBR/CB7、双端打不开 RAR5，会被用户直接判定为半成品。

### 场景 B：手机竖屏看条漫（韩漫/全彩条漫）想放大看对话框小字
- **竞品体验**：Komikku / Suwatte / Panels / 可达支持条漫内双指捏合缩放或双击缩放，还能调左右留白让平板上看条漫不至于糊满整屏。
- **Yomu 现状**：`ReaderVerticalView` 是纯 `ListView.builder`，**完全无法缩放**；在 iPad 横屏上看条漫时图片直接铺满整个宽度，字大到失真。
- **结论**：成本低（M 级）、感知极强，是阅读器最立竿见影的体验修补点。

### 场景 C：老用户换新手机，或者同时用 iPad + Android 墨水屏看本地漫画
- **竞品体验**：Panels 用 iCloud 同步；Komikku 用 WebDAV / SyncYomi 跨设备同步进度、书签与历史；Aidoku / Mihon 一键导出完整 `.aib`/`.tachibk` 备份文件。
- **Yomu 现状**：本地书库进度、阅读会话历史、书签、本地收藏集和精心编辑的系列元数据**全锁在单机 SQLite 里**；设置页的备份功能只能复制一份仅含阅读偏好的剪贴板 JSON。
- **结论**：只要本地库超过 50 本，**“换机丢进度与书库整理心血”**就会成为用户不敢把 Yomu 当主力本地阅读器的最大心理障碍。

### 场景 D：家里有 Synology/飞牛/绿联 NAS 或网盘 WebDAV，但没部署 Komga
- **竞品体验**：可达阅读器 / Panels / CDisplayEx / Kuro+ 填个 SMB 或 WebDAV 地址就能直接浏览，可达甚至支持 HTTP Range 流式读取远程 2GB ZIP 压缩包。
- **Yomu 现状**：只有 Komga 一种远程协议。没有跑 Docker 部署 Komga 的普通 NAS 用户完全接不进来；已经部署 Kavita 或 Calibre/OPDS 的用户同样被拒之门外。
- **结论**：补上 **WebDAV（含 Range 流式）+ SMB** 和 **OPDS / Kavita**，Yomu 的潜在目标用户群会直接扩大 5–10 倍。

### 场景 E：本地导入 3,000+ 卷漫画的大库收藏党
- **竞品体验**：Panels v3.11 重建了索引器、Mihon v0.20.2 支持 `author:尾田 && unread>0` 秒级检索、Kuro+ 支持按作者/年份/标签分层浏览。
- **Yomu 现状**：每次在本地书架敲字或切筛选，`queryLocalSeries` 都会把 `local_series_rows` 和 `local_books_rows` **全表加载进 Dart 内存**再遍历 `.contains(q)`（`local_catalog_query_dao.dart:64-105`），且没有作者/年份分面入口。
- **结论**：小库无感、大库必卡，**SQLite FTS5 + SQL 层分页聚合**必须尽早补齐。

### 场景 F：墨水屏（Boox/文石）与单手通勤党
- **墨水屏党**：连续翻 10 页黑白漫后底灰与残影累积，目前必须依赖系统悬浮球手动全刷，缺少像 KOReader / NeoReader 那样“每 5 页自动全刷一次”的省心开关。
- **通勤单手党**：在地铁上单手握手机看双栏密集对白，不能像 Panels/可达那样**双击按住单指上下滑缩放**，也无法在 6 寸屏上按分格（Guided View / 四宫格）逐格推进。

---

## 5. 下一步演进优先级路线图（建议）

结合上述差距与本仓库已有二期 backlog（`LMB-14` ~ `LMB-19`），建议按 **投入产出比 × 口碑风险** 分为四个阶段推进：

### P0：堵住“宣称完整但实际踩坑”的硬伤（建议立即做，1–2 周）

| 优先级 | 编号 | 能力项 | 解决的核心差距 | 预估成本 |
|---|---|---|---|---|
| **P0** | `GAP-01` | **全平台补齐 RAR5 / iOS CBR & CB7 / ZIP AES-256**（iOS 引入静态 `libarchive` 或 `UnrarKit`+`PLzmaSDK`，Android 补 RAR5 原生/libarchive 桥，纯 Dart 补 WinZip AE-2） | 彻底消除“iOS 打不开 CBR/CB7、双端打不开 RAR5/AES ZIP”的一号差评源 | L |
| **P0** | `GAP-02` | **条漫（Vertical）双指捏合/双击缩放 + 页间距与平板最大内容宽度/左右边距** | 修复条漫不可缩放与平板横屏撑爆的直接体验断层 | M |
| **P0** | `GAP-03` | **完整本地备份/恢复 v2（文件导出 `.yomubk` + 定时自动备份）**，覆盖偏好 + 本地进度 + 阅读历史 + 书签 + 本地收藏集/阅读列表 + 元数据覆盖 | 消除“换机/重装丢全部本地阅读资产”的信任红线（覆盖 `LMB-19` 备份部分） | M |
| **P0** | `GAP-04` | **本地大库 SQLite FTS5 索引 + SQL 层分页过滤 + AVIF/HEIC/JXL 尺寸嗅探** | 消灭万本大库全表内存扫描卡顿与现代压制组图包宽页误判（`LMB-16` 核心） | M |

### P1：拉大差异化护城河 & 击穿高赞刚需（2–4 周）

| 优先级 | 编号 | 能力项 | 解决的核心差距 | 预估成本 |
|---|---|---|---|---|
| **P1** | `GAP-05` | **WebDAV 远程挂载 + HTTP Range ZIP/EPUB 流式直读**（含内外网双地址切换） | 零 Docker 门槛直连 NAS/网盘，对标可达阅读器核心护城河（`LMB-17`） | L |
| **P1** | `GAP-06` | **基于 WebDAV 的本地进度 / 书签 / 历史跨设备同步**（复用 `yomu_sync` 对账器） | 让 iPhone + iPad + Android 墨水屏的纯本地漫画实现跨设备无感续读（对标 Komikku WebDAV Sync） | M-L |
| **P1** | `GAP-07` | **墨水屏每 N 页全刷防残影 + 6 寸屏 2×2 四宫格/分栏漫游** | 补齐对比 KOReader / Boox NeoReader 的最后一公里，巩固墨水屏统治力（`LMB-15`+） | M |
| **P1** | `GAP-08` | **阅读器精细打磨包**：单指缩放（双击拖拽）、跨卷无感预载/连续切卷、书签备注编辑、`ComicInfo.xml` `DoublePage`/`Delete` 支持与手动屏蔽广告页 | 对齐 Panels/可达/Aidoku 的“顺手度”细节（含 `LMB-14`） | M |
| **P1** | `GAP-09` | **SMB (v2/v3) 局域网共享浏览与流式/导入** + **Komga 服务器内外网镜像地址自动切换** | 完整覆盖家庭局域网 NAS 用户（`LMB-18` + Aidoku Mirrors） | L |
| **P1** | `GAP-10` | **本地整理体验闭环**：编辑面板相册选图换封面、宽封裁半开关、编辑元数据写回 `ComicInfo.xml`、生物识别/PIN 隐私锁（App/隐藏收藏集） | 补齐本地库整理与隐私保护刚需（含 `LMB-16`/`LMB-19`） | M |

### P2：生态延展与高阶体验（中长期按需）

| 优先级 | 编号 | 能力项 | 说明 | 预估成本 |
|---|---|---|---|---|
| **P2** | `GAP-11` | **通用 OPDS 1.2/2.0 & Kavita 原生连接器**（基于既有 `SourceRegistry` 插件化接入） | 一举打通 Kavita / Calibre / LANraragi 等主流自建漫画库生态 | L |
| **P2** | `GAP-12` | **轻量级分格阅读（Guided View）**：优先基于图像空白缝隙（Gutter）的零模型启发式分格 + 可选按需下载端侧检测模型 | 对标 Panels 4 / Komelia / YACReader，大幅改善小屏手机读欧美大页漫体验 | L |
| **P2** | `GAP-13` | **阅读器内 OCR 划词 / 系统 Live Text 与离线词典查词（iOS 优先）** | 精准服务日文/英文生肉漫画读者（对标 Aidoku v0.9 / Panels） | M-L |
| **P2** | `GAP-14` | **外部追漫追踪器（Bangumi / AniList / MAL）** + **高级检索语法与多维分面浏览（作者/年份/出版社）** | 增强资深二次元用户粘性与大库可发现性 | M-L |
| **P2** | `GAP-15` | **多语言国际化（繁中 / 日语 / 西语 / 法语 / 韩语）** + **iPadOS 拖拽导入 / 游戏手柄支持 / 脱敏诊断日志 / TalkBack 真机无障碍修复** | 为正式上架 App Store / Google Play / F-Droid 铺路 | M-L |
| **P2** | `GAP-16` | **Wi-Fi 传书增强（反向打包下载 + 网页端管理）** & **Komga 服务端增强（阅读列表 CRUD + 触发库扫描）** | 补齐与可达、Komelia 的细颗粒度功能差距 | M |

---

## 6. 明确不做（战略克制边界）

竞品有的功能不代表我们要做。以下方向与 Yomu“**克制、纯净、专注漫画阅读与自建/本地库**”的产品定位冲突，建议继续明确排除：

| 方向 | 代表竞品 | 明确不做的理由 |
|---|---|---|
| **第三方盗版图源爬虫 / WASM 扩展商店** | Mihon / Aidoku / Tachimanga | 极高版权与商店审核风险，偏离本地与个人私有库定位 |
| **纯文字流式小说排版引擎（TXT / 轻小说 EPUB 重排）** | KOReader / Suwatte / Aidoku | 排版、注音、分页、字体体系完全是另一个重型品类，会稀释漫画阅读器打磨精力 |
| **国内商业网盘私有 SDK 直连（百度/阿里/115）** | 可达阅读器 | 私有接口频繁变更、风控与合规成本极高；通过标准 **WebDAV**（如 Alist / OpenList / NAS）即可优雅间接覆盖 |
| **内置付费漫画商城 / 订阅制功能锁墙** | Panels Store | 偏离工具产品定位，破坏纯粹阅读体验 |
| **端侧重型 AI 超分辨率常驻推理（Waifu2x 实机常开）** | 可达 / Komelia | 发热、耗电与包体膨胀显著，在现代高分辨率数字单行本上边际收益递减（优先做好锐化/对比度/白场滤镜） |
| **DRM 商业加密破解** | — | 法律红线 |

---

## 7. 证据与参考来源

### 外部竞品（2026 年公开资料核验）
- **[P1]** Panels 官网与功能全景：<https://www.panels.app/>
- **[P2]** Panels Blog — iPhone Duo 适配与 Panels 4（Panels View + Dual View）预告（2026-10-27）：<https://www.panels.app/blog/iphoneduo>
- **[P3]** Panels Premium 免费与付费功能边界：<https://guides.panels.app/premium/what-is-panels-premium>
- **[K1]** 可达阅读器 App Store 详情与 v2.1–v2.5.1 更新日志（2026-11）：<https://apps.apple.com/cn/app/%E5%8F%AF%E8%BE%BE%E9%98%85%E8%AF%BB%E5%99%A8-%E7%A6%BB%E7%BA%BF%E5%9B%BE%E7%89%87%E9%98%85%E8%AF%BB%E5%99%A8/id1545372338>
- **[K2]** 可达阅读器官网（WebDAV/SMB 流式、纹理背景、隐私模式）：<http://www.keda.fun/>
- **[TM1]** Tachimanga Changelogs（v4.14–v5.5，含 iOS 26 Liquid Glass、增强追踪，2026-11）：<https://tachimanga.app/docs/changelogs.html>
- **[TM2]** Tachimanga Sync / Tracking / Local Source 文档：<https://tachimanga.app/help/guides/sync.html>、<https://tachimanga.app/help/guides/tracking.html>、<https://tachimanga.app/help/guides/local-source.html>
- **[Y1]** YACReader 官网（v10.5.1 / iOS 3.41 / Android 1.12，Smart Lists、离线翻译、Guided Reading，2026-11）：<https://www.yacreader.com/>
- **[Y2]** YACReader iOS 功能页：<https://ios.yacreader.com/>
- **[M1]** Mihon Changelogs（v0.20.2–v0.21.3，高级搜索语法、断点续传、脱敏日志、长图直切，2026-10）：<https://mihon.app/changelogs/>
- **[KM1]** Komikku Changelogs（v1.13.5–v1.14.1，WebDAV/SyncYomi 同步、条漫缩放、宽图自动缩放、历史筛选、无限笔记，2026-07）：<https://komikku-app.github.io/changelogs/>
- **[A1]** Aidoku Release Notes（v0.8–v0.9，OCR + Yomitan 词典、Suwayomi/Kavita 镜像、自动滚动、带间隙条漫，2026-09）：<https://aidoku.app/release-notes/>
- **[S1]** Suwatte GitHub Releases（v7.1–v7.2，OPDS 1/2、Komga/Kavita、PDF/EPUB/小说、条漫缩放、自动备份）：<https://github.com/RipeStore/Suwatte/releases>
- **[KL1]** Komelia GitHub Releases（v0.17–v0.20.0，RF-DETR AI 分格、离线模式、Komf 刮削、自定义首页，2026-09）：<https://github.com/Snd-R/Komelia/releases>
- **[KL2]** Komga 官方 Komelia 指南：<https://komga.org/docs/guides/komelia/>
- **[CD1]** CDisplayEx Google Play 详情（2026-08，Komga/Kavita、SMB、S-Pen）：<https://play.google.com/store/apps/details?hl=en&id=com.progdigy.cdisplay>
- **[KR1]** Kuro Reader 官网与 2026 Android 竞品横评：<https://kurotoshiro.dev/>、<https://tritonpanels.tritonapps.com/guides/best-comic-reader-apps-android>
- **[PV1]** Perfect Viewer Google Play 详情（2026-03，Lanczos3、气泡放大镜、FTP/OPDS/Chromecast）：<https://play.google.com/store/apps/details?hl=en&id=com.rookiestudio.perfectviewer>
- **[R1]** KOReader 2026.07 漫画与墨水屏指南：<https://futurion.blog/koreader-settings-for-manga-and-comics-cbz-files-right-to-left-page-turns-and-contrast-on-e-ink/>
- **[R2]** KOReader 官方用户手册：<https://koreader.rocks/user_guide/>
- **[B1]** Boox NeoReader 2026 漫画模式与刷新控制：<https://www.bookbeam.tools/blog/best-reading-app-for-boox/>、<https://help.boox.com/hc/en-us/articles/8569340209684-Refresh-Settings>

### 本仓库源码核验路径
- 格式与解码：`apps/app/ios/Runner/SceneDelegate.swift`、`apps/app/android/app/src/main/kotlin/dev/komganative/komga_native/NativeArchiveHandler.kt`、`packages/yomu_local_archive/lib/src/zip_entry_extractor.dart`、`packages/yomu_local_archive/lib/src/zip_crypto.dart`、`packages/yomu_local_archive/lib/src/image_dimensions.dart`、`packages/yomu_local_archive/lib/src/comic_info_parser.dart`
- 阅读器与偏好：`apps/app/lib/src/data/reader_config.dart`、`apps/app/lib/src/data/reader_prefs.dart`、`apps/app/lib/src/widgets/reader_vertical_view.dart`、`apps/app/lib/src/widgets/reader_toc_sheet.dart`、`apps/app/lib/src/data/progress/bookmarks_dao.dart`
- 本地书库与备份：`apps/app/lib/src/data/local/local_catalog_query_dao.dart`、`apps/app/lib/src/data/local/local_tables.dart`、`apps/app/lib/src/data/prefs_backup.dart`、`apps/app/lib/src/screens/local_library_center_screen.dart`
- 历史调研与二期任务基线：`docs/competitor-research-2026-11.md`、`docs/local-comic-competitor-research-2026-11.md`、`docs/local-manga-phase2-backlog-2026-11.md`、`docs/requirements-progress-2026-11.md`、`docs/adr/0010-cbr-cb7-native-archive-and-solid-window.md`
