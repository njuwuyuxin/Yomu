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

  /// 确保远程文件已暂存到本地磁盘并返回本地 [File]（并发请求自动去重，命中缓存零网络）。
  Future<File> ensureStaged({
    required ExternalRootsBridge bridge,
    required MountedExternalRoot root,
    required String bookId,
    required String remoteUri,
    required String extension,
    int? knownSizeBytes,
  }) {
    final safeExt = extension.replaceAll(RegExp(r'[^a-zA-Z0-9]'), '');
    final key = '${root.id}::$bookId';
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final task = _stageImpl(
      bridge: bridge,
      root: root,
      bookId: bookId,
      remoteUri: remoteUri,
      ext: safeExt.isEmpty ? 'bin' : safeExt.toLowerCase(),
      knownSizeBytes: knownSizeBytes,
    );
    _inFlight[key] = task;
    return task.whenComplete(() => _inFlight.remove(key)?.ignore());
  }

  Future<File> _stageImpl({
    required ExternalRootsBridge bridge,
    required MountedExternalRoot root,
    required String bookId,
    required String remoteUri,
    required String ext,
    required int? knownSizeBytes,
  }) async {
    final dir = await _stagingDir();
    final safeRoot = _sanitizeSegment(root.id);
    final safeBook = _sanitizeSegment(bookId);
    final target = File('${dir.path}/${safeRoot}__$safeBook.$ext');

    if (await target.exists()) {
      final stat = await target.stat();
      final sizeOk =
          stat.size > 0 &&
          (knownSizeBytes == null ||
              knownSizeBytes <= 0 ||
              stat.size == knownSizeBytes);
      if (sizeOk) {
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

    final part = File('${target.path}.part');
    final sink = part.openWrite();
    var sinkClosed = false;
    try {
      var offset = 0;
      while (offset < totalLen) {
        final remaining = totalLen - offset;
        final toRead = remaining < chunkBytes ? remaining : chunkBytes;
        final chunk = await bridge.readFileRange(
          remoteUri,
          offset,
          toRead,
          root: root,
        );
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
  Future<int> clearAll() async {
    final dir = await _stagingDir();
    var removed = 0;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      try {
        await entity.delete();
        removed++;
      } on FileSystemException {
        // 忽略正在读取中的暂存文件。
      }
    }
    return removed;
  }

  /// 卸载指定挂载根时清理其名下全部暂存文件。
  Future<void> clearRoot(String rootId) async {
    final dir = await _stagingDir();
    final prefix = '${_sanitizeSegment(rootId)}__';
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.path.replaceAll(r'\', '/').split('/').last;
      if (name.startsWith(prefix)) {
        try {
          await entity.delete();
        } on FileSystemException {
          // 忽略占用文件清理失败。
        }
      }
    }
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
    final normKeep = keepPath.replaceAll(r'\', '/');
    files.sort((a, b) => a.modified.compareTo(b.modified));
    for (final item in files) {
      if (total <= maxTotalBytes) break;
      if (item.file.path.replaceAll(r'\', '/') == normKeep) continue;
      try {
        await item.file.delete();
        total -= item.size;
      } on FileSystemException {
        // 忽略单文件删除失败。
      }
    }
  }

  static String _sanitizeSegment(String raw) =>
      raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
}
