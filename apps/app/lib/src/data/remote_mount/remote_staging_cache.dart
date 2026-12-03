import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 远程非 Range 友好格式（`PDF / CBR / CB7`）的本地按需暂存缓存（ADR 0012）。
///
/// 扫描期绝不下载大文件；用户首次翻开时流式下载至可再生缓存目录并按 LRU 上限自动回收。
final class RemoteStagingCache {
  RemoteStagingCache({
    Future<Directory> Function()? directoryResolver,
    this.maxTotalBytes = defaultMaxTotalBytes,
    this.chunkBytes = defaultChunkBytes,
  }) : _dirResolver = directoryResolver ?? _defaultStagingDir;

  static const int defaultMaxTotalBytes = 512 * 1024 * 1024;
  static const int defaultChunkBytes = 256 * 1024;

  final Future<Directory> Function() _dirResolver;
  final int maxTotalBytes;
  final int chunkBytes;
  final Map<String, Future<File>> _inFlight = <String, Future<File>>{};
  final Map<String, Set<String>> _inFlightPaths = <String, Set<String>>{};
  final Map<String, int> _pinnedCounts = <String, int>{};
  final Set<String> _pendingDeletePaths = <String>{};
  int _clearAllEpoch = 0;
  final Map<String, int> _rootClearEpochs = <String, int>{};

  static Future<Directory> _defaultStagingDir() async {
    final cacheRoot = await getApplicationCacheDirectory();
    final dir = Directory('${cacheRoot.path}/remote_staging');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<Directory> _stagingDir() async {
    final dir = await _dirResolver();
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 为当前正在打开/阅读的暂存文件增加引用计数，防止 LRU 淘汰或清理误删正在使用的文件。
  void pin(String filePath) {
    final norm = _normStagingPath(filePath);
    _pendingDeletePaths.remove(norm);
    _pinnedCounts[norm] = (_pinnedCounts[norm] ?? 0) + 1;
  }

  /// 释放阅读器持有的暂存文件租约；若期间触发过清理且已无其他引用，立即回收磁盘文件。
  Future<void> unpin(String filePath) async {
    final norm = _normStagingPath(filePath);
    final current = _pinnedCounts[norm];
    if (current == null || current <= 1) {
      _pinnedCounts.remove(norm);
      if (_pendingDeletePaths.remove(norm) && !_isInFlightPath(norm)) {
        await _tryDeleteStagingFile(File(filePath));
      }
      return;
    }
    _pinnedCounts[norm] = current - 1;
  }

  /// 查询指定暂存文件路径当前是否正被阅读器持有。
  bool isPinned(String filePath) =>
      (_pinnedCounts[_normStagingPath(filePath)] ?? 0) > 0;

  /// 确保远程文件已暂存到本地磁盘并返回本地 [File]（并发请求自动去重，命中缓存零网络）。
  ///
  /// 传入 [pin] 为 `true` 时，在文件就绪且未释放 `_inFlight` 保护前即原子加租约，
  /// 消除「暂存刚完成、阅读器尚未打开」窗口内被并发 LRU 淘汰的竞态；调用方须在关闭时调用 [unpin]。
  Future<File> ensureStaged({
    required ExternalRootsBridge bridge,
    required MountedExternalRoot root,
    required String bookId,
    required String remoteUri,
    required String extension,
    int? knownSizeBytes,
    bool pin = false,
  }) async {
    final safeExt = extension.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final key = '${root.id}::$bookId';
    var task = _inFlight[key];
    if (task == null) {
      late final Future<File> created;
      created = _stageImpl(
        key: key,
        bridge: bridge,
        root: root,
        bookId: bookId,
        remoteUri: remoteUri,
        ext: safeExt.isEmpty ? 'bin' : safeExt.toLowerCase(),
        knownSizeBytes: knownSizeBytes,
      );
      _inFlight[key] = created;
      task = created;
      created.whenComplete(() {
        if (identical(_inFlight[key], created)) _inFlight.remove(key);
        _inFlightPaths.remove(key);
      }).ignore();
    }
    final file = await task;
    if (pin) this.pin(file.path);
    return file;
  }

  Future<File> _stageImpl({
    required String key,
    required ExternalRootsBridge bridge,
    required MountedExternalRoot root,
    required String bookId,
    required String remoteUri,
    required String ext,
    required int? knownSizeBytes,
  }) async {
    final startAllEpoch = _clearAllEpoch;
    final startRootEpoch = _rootClearEpochs[root.id] ?? 0;
    final dir = await _stagingDir();
    final safeRoot = _sanitizeStagingSegment(root.id);
    final safeBook = _sanitizeStagingSegment(bookId);
    final target = File('${dir.path}/${safeRoot}__$safeBook.$ext');
    final part = File('${target.path}.part');
    _inFlightPaths[key] = <String>{
      _normStagingPath(target.path),
      _normStagingPath(part.path),
    };

    if (await target.exists()) {
      final stat = await target.stat();
      final sizeOk =
          stat.size > 0 &&
          (knownSizeBytes == null ||
              knownSizeBytes <= 0 ||
              stat.size == knownSizeBytes);
      if (sizeOk) {
        if (_isCleared(root.id, startAllEpoch, startRootEpoch)) {
          throw ArchiveException(
            ArchiveErrorKind.ioError,
            'Remote staging cancelled by cache clear: $remoteUri',
          );
        }
        try {
          await target.setLastModified(DateTime.now());
        } on FileSystemException {
          // 忽略 touch 失败。
        }
        return target;
      }
    }

    final totalLen = (knownSizeBytes != null && knownSizeBytes > 0)
        ? knownSizeBytes
        : await bridge.fileLength(remoteUri, root: root);
    if (totalLen == null || totalLen <= 0) {
      throw ArchiveException(
        ArchiveErrorKind.ioError,
        'Unable to determine remote file length: $remoteUri',
      );
    }

    final sink = part.openWrite();
    var sinkClosed = false;
    try {
      var offset = 0;
      while (offset < totalLen) {
        if (_isCleared(root.id, startAllEpoch, startRootEpoch)) {
          throw ArchiveException(
            ArchiveErrorKind.ioError,
            'Remote staging cancelled by cache clear: $remoteUri',
          );
        }
        final remaining = totalLen - offset;
        final toRead = remaining < chunkBytes ? remaining : chunkBytes;
        final chunk = await bridge.readFileRange(
          remoteUri,
          offset,
          toRead,
          root: root,
        );
        if (_isCleared(root.id, startAllEpoch, startRootEpoch)) {
          throw ArchiveException(
            ArchiveErrorKind.ioError,
            'Remote staging cancelled by cache clear: $remoteUri',
          );
        }
        if (chunk == null || chunk.isEmpty) {
          throw ArchiveException(
            ArchiveErrorKind.ioError,
            'Incomplete remote staging ($offset/$totalLen bytes): $remoteUri',
          );
        }
        if (offset + chunk.length > totalLen) {
          throw ArchiveException(
            ArchiveErrorKind.ioError,
            'Remote staging exceeded expected length ($totalLen bytes): $remoteUri',
          );
        }
        sink.add(chunk);
        offset += chunk.length;
      }
      await sink.flush();
      await sink.close();
      sinkClosed = true;

      if (_isCleared(root.id, startAllEpoch, startRootEpoch)) {
        throw ArchiveException(
          ArchiveErrorKind.ioError,
          'Remote staging cancelled by cache clear: $remoteUri',
        );
      }

      final partLength = await part.length();
      if (partLength != totalLen) {
        throw ArchiveException(
          ArchiveErrorKind.ioError,
          'Staged file size mismatch ($partLength != $totalLen): $remoteUri',
        );
      }
      if (await target.exists()) await target.delete();
      await part.rename(target.path);
    } on Object {
      if (!sinkClosed) {
        await sink.close();
      }
      if (await part.exists()) {
        try {
          await part.delete();
        } on FileSystemException {
          // 忽略残留分片清理失败。
        }
      }
      rethrow;
    }

    await _evictIfOverBudget(dir, keepPath: target.path);
    return target;
  }

  /// 统计当前远程暂存区的文件数与实际磁盘字节数。
  Future<({int fileCount, int totalBytes})> inspectUsage() async {
    final dir = await _stagingDir();
    var count = 0;
    var total = 0;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      try {
        final stat = await entity.stat();
        count++;
        total += stat.size;
      } on FileSystemException {
        // 忽略并发删除中的文件。
      }
    }
    return (fileCount: count, totalBytes: total);
  }

  /// 清空全部远程暂存文件（供设置页「清空离线内容」统一释放）。
  ///
  /// 正在写入的 `_inFlight` 任务会被取消并由其自行清理分片；
  /// 正在被阅读器持有的文件会标记待删并在阅读器关闭 `unpin` 后自动回收，避免损坏打开中的句柄。
  Future<int> clearAll() {
    _clearAllEpoch++;
    return _clearMatching((_) => true);
  }

  /// 卸载指定挂载根时清理其名下全部暂存文件（同时中止该根的在途下载并延后清理活跃阅读租约）。
  Future<void> clearRoot(String rootId) async {
    _rootClearEpochs[rootId] = (_rootClearEpochs[rootId] ?? 0) + 1;
    final prefix = '${_sanitizeStagingSegment(rootId)}__';
    await _clearMatching((String name) => name.startsWith(prefix));
  }

  Future<int> _clearMatching(bool Function(String fileName) matches) async {
    final dir = await _stagingDir();
    var removed = 0;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final norm = _normStagingPath(entity.path);
      if (!matches(norm.split('/').last)) continue;
      if (_isInFlightPath(norm)) continue;
      if (isPinned(norm)) {
        _pendingDeletePaths.add(norm);
        continue;
      }
      if (await _tryDeleteStagingFile(entity)) removed++;
    }
    return removed;
  }

  Future<void> _evictIfOverBudget(
    Directory dir, {
    required String keepPath,
  }) async {
    final files = <({File file, int size, DateTime modified})>[];
    var total = 0;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File || entity.path.endsWith('.part')) continue;
      final stat = await entity.stat();
      total += stat.size;
      files.add((file: entity, size: stat.size, modified: stat.modified));
    }
    if (total <= maxTotalBytes) return;
    final normKeep = _normStagingPath(keepPath);
    files.sort((a, b) => a.modified.compareTo(b.modified));
    for (final item in files) {
      if (total <= maxTotalBytes) break;
      final normItem = _normStagingPath(item.file.path);
      if (normItem == normKeep ||
          isPinned(normItem) ||
          _isInFlightPath(normItem)) {
        continue;
      }
      if (await _tryDeleteStagingFile(item.file)) {
        total -= item.size;
      }
    }
  }

  bool _isCleared(String rootId, int startAllEpoch, int startRootEpoch) =>
      _clearAllEpoch != startAllEpoch ||
      (_rootClearEpochs[rootId] ?? 0) != startRootEpoch;

  bool _isInFlightPath(String normPath) {
    for (final paths in _inFlightPaths.values) {
      if (paths.contains(normPath)) return true;
    }
    return false;
  }
}

Future<bool> _tryDeleteStagingFile(File file) async {
  try {
    if (await file.exists()) {
      await file.delete();
      return true;
    }
    return false;
  } on FileSystemException {
    return false;
  }
}

String _normStagingPath(String path) => path.replaceAll(r'\', '/');

String _sanitizeStagingSegment(String raw) =>
    raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
