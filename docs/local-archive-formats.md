# 本地漫画容器格式与 MOBI 支持

本文记录 `packages/yomu_local_archive` 支持的本地/远程容器、MOBI 的解析约定与已知边界。
新增格式时先改这里，再改 `LocalStorageKind` 与 `ComicArchiveReader` 的穷尽 `switch`。

## 格式总览

| 扩展名 / 真实容器 | 读取器 | 定位方式 | 页表持久化 |
|---|---|---|---|
| `.cbz` / `.zip`（含 ZIP64） | `ZipComicReader` | ZIP 中央目录偏移，Deflate 按需解压 | 不落盘，打开时重扫 |
| 漫画型 `.epub`（固定版式/纯图） | `EpubComicReader` | `container.xml → content.opf → spine` | 不落盘 |
| `.mobi` / `.azw` / `.prc`（`BOOKMOBI`） | `MobiComicReader` | PalmDB 记录表 + MOBI 头 + EXTH | 不落盘 |
| `.cbt` / `.tar`（ustar/GNU） | `TarComicReader` | 顺序扫描 512B 头，记录载荷偏移 | 不落盘 |
| `.pdf` | `NativePdfComicReader` | 平台 PDF 引擎按页光栅化 | 仅超长条 PDF 切页后落盘 |
| `.cbr` / `.rar`（RAR4 / RAR5） / `.cb7` / `.7z` | `NativeArchiveComicReader` | Android 原生桥（junrar 8.x / commons-compress） | 不落盘 |
| 散图文件夹 | `FolderComicReader` / `ExternalFolderComicReader` | 目录枚举或外部页表 | 仅 SAF/远程散图目录落盘 |

统一入口是 `openComicArchive`：先按真实魔数嗅探容器（`sniffContainerMagic`），再分派具体读取器，
所以伪后缀（`.cbr` 实为 ZIP、`.cbz` 实为 MOBI）不会被扩展名误导。

## CBR / CB7 原生桥约定（Android）

实现位置：`apps/app/android/.../NativeArchiveHandler.kt`，桥协议见 `packages/yomu_platform/lib/src/native_archive.dart`。

1. **RAR4 / RAR5**：junrar `8.1.2`（ADR 0016）。RAR5 与 RAR4 共用同一套 `Archive` / `extractFile` API；
   junrar 8 的 `extractFile` 内部会按序 `skipFile` 并回放固实流，因此窗口批量解压（第 N 页窗口）仍正确。
2. **密码**：头部加密（`-hp`）在 `Archive(...)` 构造期就抛 `WrongPasswordException`；
   数据加密（`-p`）在 `extractFile` 时抛。两者都映射为 `INVALID_PASSWORD` → Dart 侧密码弹窗，
   `listEntries` 成功但加密的包会在读页时才要求解锁（与 RAR4 行为一致）。
3. **格式回传**：`listEntries` 回传 `format: rar4 | rar5 | sevenZip`；RAR5 的主头是 `Rar5MainHeader`，
   `mainHeader` 为 null，固实判定只依赖 per-file `isSolid` 标志。
4. **不支持的 RAR 变体**：junrar 明确抛 `UnsupportedRarVersionException` /
   `UnsupportedRarMethodException` / `UnsupportedDictionarySizeException`，统一映射为 `UNSUPPORTED`。
5. **Android 版本**：junrar 8 的 `FileHeader` 使用 `java.nio.file.attribute.FileTime`（API 26+），
   因此 Android `minSdk = 26`（Android 8.0）。iOS 端 `yomu/native_archive` 通道仍返回 `UNSUPPORTED`。

### iOS 端（未接入）

- `SceneDelegate.swift` 里的 `NativeArchiveBridgePlugin` 仍是占位实现，`.cbr` / `.cb7` 在 iOS 上导入即失败；
- 方案对比与分阶段实施步骤见 [ADR 0017](adr/0017-ios-native-archive-strategy.md)：推荐自建静态
  `libarchive.xcframework`（BSD-2，libarchive 3.4.0 起支持 RAR5 读取），需 macOS 构建与验证；
- 在补齐之前，iOS 的「格式不支持」文案已单独改为「iOS 版暂不支持 CBR / CB7，请转成 CBZ」，
  不再照抄 Android 的支持列表（`failureUnsupportedFormatIosHint` / `importFailedUnsupportedIos`）。

## MOBI / AZW 解析约定

实现位置：`packages/yomu_local_archive/lib/src/mobi_page_reader.dart`。

### 容器与页表

1. **PalmDB 头**（78 字节）给出记录数（偏移 76）与紧随其后的 8 字节记录信息表；
   每条记录信息给出该记录的文件偏移，最后一条记录以文件长度收尾。
2. **记录 0** 是 PalmDOC 头（16 字节）+ MOBI 头 + EXTH + 全名。读取以下字段：
   - PalmDOC 加密标志（偏移 12）：非 0 即 DRM，明确抛 `unsupportedContainer`，**不进入密码弹窗流程**；
   - MOBI 标识（偏移 16）与头长度（偏移 20）；
   - 文本编码（偏移 28）、文本记录数（偏移 8）；
   - 全名偏移/长度（偏移 0x54 / 0x58）；
   - 首个图片记录号（偏移 0x6C）；
   - EXTH 标志（偏移 0x80，bit 0x40）。
3. **图片记录**从首个图片记录号开始顺序扫描；每条记录按文件头魔数识别 JPEG / PNG / GIF / BMP / WebP，
   非图片记录（`FLIS`、`FCIS`、`SRCS`、`CMET`、`INDX` 等）自动跳过。
   MOBI 的图片记录不参与 PalmDOC/HUFF 压缩，因此 `readPage` 直接按记录偏移读取原图字节。
4. **缩略图排除**：EXTH 202 是相对首个图片记录的缩略图偏移；当它与 EXTH 201 封面偏移不同时，
   该记录不计入页表，避免封面缩略图变成第 2 页。
5. 首个图片记录号缺失或非法时，回退为“文本记录之后开始扫描”，兼容未写该字段的旧工具产物。

### 元数据映射

| EXTH / 字段 | 映射 |
|---|---|
| 503（更新标题）→ 否则 PalmDB 全名 | `ComicInfoMetadata.title` |
| 100（作者，可多条） | `authors` |
| 101（出版社） | `publisher` |
| 103（简介） | `summary` |
| 105（主题，逗号/分号分隔） | `tags` |
| 106（`YYYY-MM-DD`） | `releaseDate` |
| 527（`rtl` / `ltr`） | `readingDirection`；缺失时回退 525 的 `*-rl` / `*-lr` |
| 201（封面偏移） | `frontCoverPageIndex`（0 基；封面仍在页表内） |
| 202（缩略图偏移） | 仅用于从页表中排除缩略图 |

`commitComicReaderToDatabase` 会把 `title` 继续交给 `inferTitlesFromFileName` 做系列名/卷号推断，
因此“文件名 + EXTH 标题 + 父目录”三层规则与 EPUB / CBZ 完全一致；封面优先使用
`frontCoverPageIndex`（没有则第 1 页），所以 MOBI 封面不是额外资源而就是第 1 个图片页。

### 已知边界

- **DRM**：MOBI/AZW 的 DRM 无法用用户密码解开，直接按不支持格式拒绝；
  UI 会提示转成无 DRM 的 CBZ / EPUB。
- **纯文字 MOBI**：没有图片记录时抛 `noImages`，与“漫画优先”的产品边界一致，不做文字重排。
- **KF8 / AZW3**：只保证 `BOOKMOBI` + MOBI6/KF7 图片记录结构；AZW3/KF8 不在扩展名清单内。
  若文件碰巧共享同一图片记录区可以读出图片，但章节/字体/CSS 不解析，不能宣称完整支持。
- **书内目录**：MOBI 的 NCX/INDX 目录结构复杂，当前 `chapters` 返回空列表；
  系列/卷跳转仍由书库层完成，页级书签不受影响。

## 接入点

新增/调整格式时必须同步覆盖：

- `LocalStorageKind`（受管 / `ext_` / `saf_` / `remote_` 四类 wire value）与 `forManagedReader` / `forExternalReader`；
- `ComicReaderFactory` 的阅读与封面统一分派；
- `local_archive_import_stream.dart`（扩展名、魔数 peek 长度）与 `LocalComicImporter`；
- 外部目录扫描：`isNestedComicArchivePath` / `isExternalScannableComicFile` / `lazyStorageKindForExternalEntry`；
- 文件选择器、Wi-Fi 传书接受列表、Android `VIEW/SEND` MIME；
- 失败原因文案（`ImportFailureReason` / `ShelfFailure`）与导入/扫描测试。

## 测试

- `packages/yomu_local_archive/test/mobi_page_reader_test.dart`：页序、缩略图排除、EXTH 元数据、RTL、
  首图索引回退、纯文字、DRM、截断记录表。
- `packages/yomu_local_archive/test/support/mobi_builder.dart`：纯内存构造 `BOOKMOBI` 夹具。
- `apps/app/test/data/local_comic_importer_test.dart`：MOBI 入库、`storage_kind = mobi`、不落盘页表、随机读页。
- `apps/app/test/local/comic_reader_factory_test.dart`：封面与阅读共用同一分派、外部扫描格式清单。
