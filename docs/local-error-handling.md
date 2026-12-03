# 本地/挂载失败语义与错误文案（ERR-01）

> 适用范围：本机受管书库、Android SAF / iOS Bookmark、WebDAV / SMB 原位挂载。
> 相关代码：`apps/app/lib/src/data/shelf_failure.dart`、`apps/app/lib/src/l10n/failure_text.dart`、
> `apps/app/lib/src/l10n/import_failure_text.dart`、`packages/yomu_local_archive/lib/src/archive_errors.dart`。

## 为什么要有这份文档

历史上本地失败被压成两三个笼统结果：损坏、格式不支持、没有图片页、授权失效全部显示
「加载失败，下拉刷新」，导入失败统一显示「不支持或已加密的压缩包」，读者看到 JPG
打不开却提示「文件已加密」，只能误以为文件加密或应用坏了。ERR-01 起：

- 每个失败原因都有**独立**的类型与中英文文案；
- 「加密」只在**确实检测到密码保护**时出现（ZIP GP bit 0 / PDF SecurityException /
  RAR 加密异常 / 7z PasswordRequiredException）；
- 兜底文案只用于真正未知的异常，且不再给出"下拉刷新"这种对本地文件无效的建议。

## 分层职责

```
ArchiveException(kind) ─┐
ExternalRootException(kind) ─┼→ ShelfFailure ─→ failureTitle/Hint(failure) → UI
FileSystemException(errno) ─┘     （数据层一次翻译，密封类即唯一真相源，UI 只 switch）
```

- `ArchiveErrorKind`（`yomu_local_archive`）只描述容器/文件本身：`fileMissing`、
  `permissionDenied`、`mountUnavailable`、`cloudPlaceholderDownloading`、`corruptedArchive`、
  `unsupportedContainer`/`unsupportedCompression`、`noImages`、`emptyFile`、`textOnlyEpub`、
  `encryptedArchive`、`encryptedPdfUnsupported`、`pageOutOfRange`、`ioError`。
- `ShelfFailure`（`sealed class`）是唯一 UI 失败词表，本地失败与 Komga 失败共用；新增子类时
  `failure_text.dart` 中的单一穷尽 switch 会强制补齐标题与提示文案，不再维护平行枚举。
- `ioError` 的语义**取决于上下文**：网盘/远端挂载 → 「挂载目录连不上」，
  受管沙盒 → 「文件不在了」。`LocalReaderRepository` 按 `storage_kind` 传入 `ioFailure`。
- `ImportFailureReason` 是导入/扫描词表，逐项映射到 `importFailed*` 文案。

## 关键规则

1. **不猜**：禁止按异常文案 `contains("password"/"encrypted")` 判断加密。
   Android `NativeArchiveHandler` 只认类型化异常（`PasswordRequiredException`、
   `UnsupportedRarEncryptedException`、`InitDeciphererFailedException`）；CRC 错误归为损坏。
2. **不吞**：`PlatformException(code: PERMISSION_DENIED)` 必须转成
   `ExternalRootErrorKind.permissionRevoked`，不能返回 `null` 变成"内容不存在"。
3. **不冒充**：「已加密」不能用于损坏、格式不支持、没有图片页、磁盘满、授权失效。
4. **页图解码失败**单独提示「这一页显示不出来（图片数据已损坏或格式不受支持）」，
   `Image.memory` 必须带 `errorBuilder`，不能留白页或红屏。
5. **本地路径必须是绝对路径**：`ChannelExternalRootsBridge` 拒绝相对路径，防止把
   `Books/Vol1` 这类相对目录误解析到进程 CWD。
6. **禁止原始异常字符串进入 UI 状态**：`LocalLibraryScanState` 与 `WifiTransferState` 等控制器状态不得存储 `error.toString()` / `error.message`，统一映射为 `ExternalRootErrorKind` / `ShelfFailure` 并在 UI 层按 Locale 渲染；调试日志与 `UnexpectedFailure` 须经 `LogSanitizer.sanitize` 脱敏，防止本地绝对路径、SMB/WebDAV 主机与 SQL 片段外泄。

## 扫描完整性（与错误文案一起生效）

增量扫描靠"没出现在列表里"判定书籍被删除，因此：

- 桥接在 `listTree` 之后必须能给出 `ExternalTreeListingStatus`（`complete` /
  `unreadableDirs` / `depthLimited`）；SAF 原生返回
  `Map{entries, complete, unreadableDirs, depthLimited}`，旧版数组按完整处理。
- `complete == false` 时**禁止**执行 `_removeMissingMountedBooks`，横幅显示
  「目录树没能完整枚举…已有索引已保留，本次没有清理任何书」。
- 列表为空但已有索引时：先探测授权；授权失效 → `permissionRevoked`，枚举不完整 →
  `treeIncomplete`，两种情况都保留索引；只有"授权有效 + 枚举完整 + 目录确实为空"
  才允许把书清理掉。
- WebDAV 深度上限 64 层，超过上限抛 `treeIncomplete` 而不是静默截断；
  Android SAF 目录枚举改为逐目录汇报不可读数量；SMB 递归深度上限同步为 64，触发上限时经 `ExternalTreeListingBridge` 显式汇报 `complete = false, depthLimited = true`，增量扫描保留已有索引、阅读进度与置顶。
- Android 扫描（单线程）与页图/PDF/归档读取（独立线程池）分离，
  扫描 4400 个文件夹期间打开书不会一直排队。

## 扫描明细与实时日志

汇总横幅只适合说"这次新增/失败了多少"，无法回答"到底哪几个文件失败、为什么"。
因此扫描器（`ExternalDirectoryScanner.scanRoot`）在原有 `ExternalScanSummary` 之外，
逐条发出 `ExternalScanEvent`（`added` / `updated` / `skipped` / `failed` / `removed`）：

- 事件由 `LocalScanLogController` 追加到 `localScanLogProvider`，页面只 `watch`
  这一份状态；扫描进行中打开详情页，新记录会继续追加；
- 普通日志最多保留最近 500 条（更早的计入 `omittedEntries`），失败明细单独保留前
  200 条，不会被普通记录挤掉；
- 汇总计数由事件累加，即使日志被截断也仍然准确；
- 挂载根整体不可访问（断网 / 授权被回收）也会记一条失败明细，名称为根展示名；
- `ExternalScanSummary.failures` 仍只保留前 20 条给横幅做"第一本的真实原因"，
  详情页不受这个上限影响。

入口：本地书库管理中心的扫描进度 / 结果 / 错误横幅右侧「详细信息」
（`localCenterScanDetails`），路由 `/local-library/scan-details`。
详情页可筛选「全部 / 已导入 / 失败」，失败行展示文件名、相对路径与
`ImportFailureReason` 对应的本地化原因。

## 相关单测

- `apps/app/test/data/local_error_accuracy_test.dart`（映射与打开路径）
- `apps/app/test/data/external_scan_safety_test.dart`（不完整枚举不删书）
- `apps/app/test/data/external_directory_scanner_test.dart`（逐条扫描事件与失败原因）
- `apps/app/test/providers/local_scan_log_provider_test.dart`（日志截断 / 计数 / 根级失败）
- `apps/app/test/providers/scan_and_wifi_error_sanitization_test.dart`（扫描/Wi-Fi 控制器结构化错误状态与脱敏日志）
- `apps/app/test/local_scan_detail_screen_test.dart`（详情页筛选与入口）
- `apps/app/test/failure_l10n_test.dart`（中英文案与扫描/导入文案）
- `apps/app/test/reader_page_decode_error_test.dart`（页图解不出来）
- `packages/yomu_platform/test/external_roots_test.dart`（完整性解析与兼容旧返回）
