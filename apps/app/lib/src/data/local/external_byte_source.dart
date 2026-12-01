import 'dart:io';
import 'dart:typed_data';

import 'package:yomu/src/data/local/cover_thumbnail_generator.dart';
import 'package:yomu/src/data/local/local_catalog_edit_dao.dart';
import 'package:yomu/src/data/local/local_comic_importer_models.dart';
import 'package:yomu/src/data/local/local_comics_storage.dart';
import 'package:yomu/src/data/local/local_storage_kind.dart';
import 'package:yomu/src/data/local/native_archive_reader.dart';
import 'package:yomu/src/data/local/native_pdf_reader.dart';
import 'package:yomu/src/data/progress/progress_database.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// iOS `Files.app`（App Documents 目录）自发现挂载根的固定 ID（LMB-09）。
const String kIosFilesRootId = 'root_ios_files_documents';

/// 外部目录扫描取消令牌（供用户手动中止慢速网络挂载目录扫描，保留已扫描入库的断点进度）。
final class ScanCancellationToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() {
    _cancelled = true;
  }
}

/// 单次增量扫描进度快照。
final class ExternalScanProgress {
  const ExternalScanProgress({
    required this.rootId,
    required this.scanned,
    required this.total,
    required this.currentName,
  });

  final String rootId;
  final int scanned;
  final int total;
  final String currentName;
}

/// 单次增量扫描统计结果。
final class ExternalScanSummary {
  const ExternalScanSummary({
    this.added = 0,
    this.updated = 0,
    this.skipped = 0,
    this.removed = 0,
    this.failed = 0,
    this.cloudPlaceholders = 0,
    this.cancelled = false,
  });

  final int added;
  final int updated;
  final int skipped;
  final int removed;
  final int failed;
  final int cloudPlaceholders;
  final bool cancelled;

  ExternalScanSummary operator +(ExternalScanSummary other) =>
      ExternalScanSummary(
        added: added + other.added,
        updated: updated + other.updated,
        skipped: skipped + other.skipped,
        removed: removed + other.removed,
        failed: failed + other.failed,
        cloudPlaceholders: cloudPlaceholders + other.cloudPlaceholders,
        cancelled: cancelled || other.cancelled,
      );
}

/// 基于 [ExternalRootsBridge] 的外部挂载文件随机访问字节源（LMB-08）。
///
/// 通过 Android SAF `ParcelFileDescriptor` 或 iOS Security-Scoped Bookmark
/// 直接原位区间读，实现外部 SD 卡 / 文件夹零全量拷贝直开 CBZ / EPUB / CBT。
final class ExternalRangeByteSource implements RandomAccessByteSource {
  ExternalRangeByteSource({
    required ExternalRootsBridge bridge,
    required String uri,
    MountedExternalRoot? root,
    int? knownLength,
  }) : _bridge = bridge,
       _uri = uri,
       _root = root,
       _cachedLength = knownLength;

  final ExternalRootsBridge _bridge;
  final String _uri;
  final MountedExternalRoot? _root;
  int? _cachedLength;

  @override
  Future<int> length() async {
    final cached = _cachedLength;
    if (cached != null) return cached;
    final len = await _bridge.fileLength(_uri, root: _root);
    if (len == null) {
      throw ArchiveException(
        ArchiveErrorKind.ioError,
        'Unable to query external file length: $_uri',
      );
    }
    _cachedLength = len;
    return len;
  }

  @override
  Future<Uint8List> readRange(int offset, int length) async {
    if (length <= 0) return Uint8List(0);
    final bytes = await _bridge.readFileRange(
      _uri,
      offset,
      length,
      root: _root,
    );
    if (bytes == null) {
      throw ArchiveException(
        ArchiveErrorKind.ioError,
        'Unable to read external range [$offset, +$length): $_uri',
      );
    }
    return bytes;
  }

  @override
  Future<void> close() async {}
}

const int _maxExternalSidecarCoverBytes = 20 * 1024 * 1024;

/// 将外部挂载目录中的同级侧车封面（`cover.*` / `folder.*` / `poster.*`）绑定到对应单一本地系列。
Future<void> applyExternalSidecarCovers({
  required ProgressDatabase db,
  required LocalComicsStorage storage,
  required ExternalRootsBridge bridge,
  required CoverThumbnailEncoder coverEncoder,
  required MountedExternalRoot root,
  required List<ExternalTreeEntry> allEntries,
  required Map<String, Set<String>> dirToSeriesIds,
}) async {
  final sidecars = <String, ({ExternalTreeEntry entry, int prio})>{};
  for (final e in allEntries) {
    if (e.isDirectory || e.isCloudPlaceholder) continue;
    final prio = sidecarCoverPriority(e.name);
    if (prio == null) continue;
    final dirKey = externalParentDirKey(e.relativePath);
    if (dirKey.isEmpty) continue;
    final prev = sidecars[dirKey];
    if (prev == null || prio < prev.prio) {
      sidecars[dirKey] = (entry: e, prio: prio);
    }
  }
  for (final pair in sidecars.entries) {
    final seriesIds = dirToSeriesIds[pair.key];
    if (seriesIds == null || seriesIds.length != 1) continue;
    final seriesId = seriesIds.single;
    final target = await db.findLocalSeriesForSidecarCover(seriesId: seriesId);
    if (target == null) continue;
    final bytes = await _readExternalSmallFile(bridge, root, pair.value.entry);
    if (bytes == null || bytes.isEmpty) continue;
    await applySidecarSeriesCover(
      db: db,
      storage: storage,
      coverEncoder: coverEncoder,
      imageBytes: bytes,
      seriesId: seriesId,
    );
  }
}

String externalParentDirKey(String relPath) {
  final norm = relPath.replaceAll(r'\', '/');
  final parts = norm.split('/').where((s) => s.isNotEmpty).toList();
  if (parts.length < 2) return '';
  return parts.sublist(0, parts.length - 1).join('/');
}

/// 从相对路径提取直接父目录名；位于挂载根目录（第 1 层）时返回 `null`。
String? parentFolderFromRelativePath(String relPath) {
  final norm = relPath.replaceAll(r'\', '/');
  final parts = norm.split('/').where((s) => s.isNotEmpty).toList();
  if (parts.length < 2) return null;
  return parts[parts.length - 2];
}

/// 判断路径是否为外部原位挂载扫描支持的 PDF 文件（排除隐藏文件与 `__MACOSX`）。
bool isExternalPdfPath(String rawPath) {
  final norm = rawPath.replaceAll(r'\', '/');
  if (norm.isEmpty || norm.endsWith('/')) return false;
  final segments = norm.split('/');
  for (final seg in segments) {
    if (seg.isEmpty) continue;
    if (seg == '__MACOSX' || seg.startsWith('.')) return false;
  }
  return segments.last.toLowerCase().endsWith('.pdf');
}

/// 判断路径是否为外部原位挂载扫描支持的原生归档（CBR / RAR / CB7 / 7Z）。
bool isExternalNativeArchivePath(String rawPath) {
  final norm = rawPath.replaceAll(r'\', '/');
  if (norm.isEmpty || norm.endsWith('/')) return false;
  final segments = norm.split('/');
  for (final seg in segments) {
    if (seg.isEmpty) continue;
    if (seg == '__MACOSX' || seg.startsWith('.')) return false;
  }
  final lower = segments.last.toLowerCase();
  return lower.endsWith('.cbr') ||
      lower.endsWith('.rar') ||
      lower.endsWith('.cb7') ||
      lower.endsWith('.7z');
}

/// 判断路径是否为外部原位挂载扫描支持的漫画文件（CBZ / ZIP / EPUB / CBT / TAR / PDF / CBR / CB7）。
bool isExternalScannableComicFile(String rawPath) =>
    isNestedComicArchivePath(rawPath) ||
    isExternalPdfPath(rawPath) ||
    isExternalNativeArchivePath(rawPath);

/// 为远程惰性索引、云端占位或尚待解锁的加密外部条目推导存储类型。
LocalStorageKind lazyStorageKindForExternalEntry(
  ExternalTreeEntry entry, {
  required MountedExternalRoot root,
}) {
  final lower = entry.name.toLowerCase();
  final useBridge = root.kind != ExternalRootKind.localDirectory;
  if (root.kind.isRemote) {
    if (lower.endsWith('.pdf')) return LocalStorageKind.remotePdf;
    if (lower.endsWith('.cb7') || lower.endsWith('.7z')) {
      return LocalStorageKind.remoteCb7;
    }
    if (lower.endsWith('.cbr') || lower.endsWith('.rar')) {
      return LocalStorageKind.remoteCbr;
    }
    if (lower.endsWith('.epub')) return LocalStorageKind.remoteEpub;
    if (lower.endsWith('.cbt') || lower.endsWith('.tar')) {
      return LocalStorageKind.remoteTar;
    }
    return LocalStorageKind.remoteZip;
  }
  if (lower.endsWith('.pdf')) {
    return useBridge ? LocalStorageKind.safPdf : LocalStorageKind.extPdf;
  }
  if (lower.endsWith('.cb7') || lower.endsWith('.7z')) {
    return LocalStorageKind.extCb7;
  }
  if (lower.endsWith('.cbr') || lower.endsWith('.rar')) {
    return LocalStorageKind.extCbr;
  }
  if (lower.endsWith('.epub')) {
    return useBridge ? LocalStorageKind.safEpub : LocalStorageKind.extEpub;
  }
  if (lower.endsWith('.cbt') || lower.endsWith('.tar')) {
    return useBridge ? LocalStorageKind.safTar : LocalStorageKind.extTar;
  }
  return useBridge ? LocalStorageKind.safZip : LocalStorageKind.extZip;
}

/// 为外部挂载条目打开原位读取器（扫描阶段关闭全页宽高嗅探，避免 Deflate 全量解压与海量 SAF IPC）。
Future<ComicArchiveReader> openExternalEntryReaderForScan({
  required ExternalRootsBridge bridge,
  required NativePdfBridge pdfBridge,
  NativeArchiveBridge? archiveBridge,
  required MountedExternalRoot root,
  required ExternalTreeEntry entry,
  String? password,
}) async {
  if (isExternalPdfPath(entry.name)) {
    return NativePdfComicReader.open(pdfBridge, entry.uri, password: password);
  }
  if (isExternalNativeArchivePath(entry.name) &&
      root.kind == ExternalRootKind.localDirectory) {
    return NativeArchiveComicReader.open(
      archiveBridge ?? ChannelNativeArchiveBridge(),
      entry.uri,
      password: password,
      sniffFirstCoverDimensions: false,
    );
  }
  final useBridge = root.kind != ExternalRootKind.localDirectory;
  final RandomAccessByteSource rawSource = useBridge
      ? ExternalRangeByteSource(
          bridge: bridge,
          uri: entry.uri,
          root: root,
          knownLength: entry.sizeBytes > 0 ? entry.sizeBytes : null,
        )
      : await FileByteSource.open(File(entry.uri));
  final RandomAccessByteSource source = root.kind.isRemote
      ? BufferedRangeByteSource(
          rawSource,
          knownLength: entry.sizeBytes > 0 ? entry.sizeBytes : null,
        )
      : rawSource;
  return openComicArchive(source, sniffDimensions: false, password: password);
}

Future<Uint8List?> _readExternalSmallFile(
  ExternalRootsBridge bridge,
  MountedExternalRoot root,
  ExternalTreeEntry entry,
) async {
  try {
    if (root.kind == ExternalRootKind.localDirectory) {
      final file = File(entry.uri);
      final len = await file.length();
      if (len <= 0 || len > _maxExternalSidecarCoverBytes) return null;
      return await file.readAsBytes();
    }
    final len = entry.sizeBytes > 0
        ? entry.sizeBytes
        : await bridge.fileLength(entry.uri, root: root);
    if (len == null || len <= 0 || len > _maxExternalSidecarCoverBytes) {
      return null;
    }
    return await bridge.readFileRange(entry.uri, 0, len, root: root);
  } on FileSystemException {
    return null;
  }
}
