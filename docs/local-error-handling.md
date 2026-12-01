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
ExternalRootException(kind) ─┼→ ShelfFailure(kind) ─→ failureTitle/Hint(kind) → UI
FileSystemException(errno) ─┘         （数据层一次翻译，UI 只 switch）
```

- `ArchiveErrorKind`（`yomu_local_archive`）只描述容器/文件本身：`fileMissing`、
  `permissionDenied`、`mountUnavailable`、`cloudPlaceholderDownloading`、`corruptedArchive`、
  `unsupportedContainer`/`unsupportedCompression`、`noImages`、`emptyFile`、`textOnlyEpub`、
  `encryptedArchive`、`encryptedPdfUnsupported`、`pageOutOfRange`、`ioError`。
- `ShelfFailureKind` 是 UI 词表，本地失败与 Komga 失败共用；新增枚举值时
  `failure_text.dart` 的穷尽 switch 会强制补文案。
- `ioError` 的语义**取决于上下文**：网盘/远端挂载 → 「挂载目录连不上」，
  受管沙盒 → 「文件不在了」。`LocalReaderRepository` 按 `storage_kind` 传入 `ioKind`。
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
  Android SAF 目录枚举改为逐目录汇报不可读数量；SMB 递归深度上限同步为 64。
- Android 扫描（单线程）与页图/PDF/归档读取（独立线程池）分离，
  扫描 4400 个文件夹期间打开书不会一直排队。

## 相关单测

- `apps/app/test/data/local_error_accuracy_test.dart`（映射与打开路径）
- `apps/app/test/data/external_scan_safety_test.dart`（不完整枚举不删书）
- `apps/app/test/failure_l10n_test.dart`（中英文案与扫描/导入文案）
- `apps/app/test/reader_page_decode_error_test.dart`（页图解不出来）
- `packages/yomu_platform/test/external_roots_test.dart`（完整性解析与兼容旧返回）
