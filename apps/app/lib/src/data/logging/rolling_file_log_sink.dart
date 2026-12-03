import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:yomu/src/data/logging/log_entry.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';

/// 环形滚动文件日志存储 + 内存最近记录缓冲。
///
/// - 默认保留 4 个文件（`yomu.log` + `.1` ~ `.3`），单文件上限 256 KB，总磁盘上限 ~1 MB；
/// - 全部落盘 I/O 通过串行队列排空，避免并发写入交错或滚动重命名竞态；
/// - 落盘前自动经过 [LogSanitizer.sanitize]，保证磁盘与内存均不留存明文敏感信息；
/// - 内部发生 I/O 异常时**绝不**调用 `debugPrint`（避免递归日志风暴），而是降级保留内存缓冲。
class RollingFileLogSink {
  RollingFileLogSink({
    Future<Directory> Function()? directoryProvider,
    Iterable<String> Function()? extraSecretsProvider,
    this.filePrefix = 'yomu.log',
    this.maxFileBytes = 256 * 1024,
    this.maxFileCount = 4,
    this.maxMemoryEntries = 200,
  }) : assert(maxFileBytes > 0),
       assert(maxFileCount >= 1),
       assert(maxMemoryEntries >= 1),
       _directoryProvider = directoryProvider,
       _extraSecretsProvider = extraSecretsProvider;

  final Future<Directory> Function()? _directoryProvider;
  final Iterable<String> Function()? _extraSecretsProvider;
  final String filePrefix;
  final int maxFileBytes;
  final int maxFileCount;
  final int maxMemoryEntries;

  final ListQueue<AppLogEntry> _recent = ListQueue<AppLogEntry>();
  Future<void> _writeChain = Future<void>.value();
  Directory? _resolvedDir;
  int _activeBytes = -1;
  List<String> _extraSecrets = const <String>[];

  /// 更新落盘前实时生效的敏感词列表（如已保存服务器主机名、挂载目录名），避免明文落盘。
  void setExtraSecrets(Iterable<String> secrets) {
    _extraSecrets = secrets
        .map((String s) => s.trim())
        .where((String s) => s.length >= 3)
        .toSet()
        .toList(growable: false);
  }

  /// 当前生效的实时脱敏敏感词快照。
  List<String> get extraSecrets {
    final dynamicProvider = _extraSecretsProvider;
    if (dynamicProvider == null) return _extraSecrets;
    return <String>[..._extraSecrets, ...dynamicProvider()];
  }

  /// 只读快照：最近内存日志（按时间从旧到新）。
  List<AppLogEntry> get recentEntries =>
      List<AppLogEntry>.unmodifiable(_recent);

  /// 追加一条日志（同步写入内存缓冲，异步串行追加至滚动文件）。
  void append(AppLogEntry entry) {
    final secrets = extraSecrets;
    final sanitized = AppLogEntry(
      timestamp: entry.timestamp,
      level: entry.level,
      tag: entry.tag,
      message: LogSanitizer.sanitize(entry.message, extraSecrets: secrets),
      error: entry.error == null
          ? null
          : LogSanitizer.sanitize(entry.error!, extraSecrets: secrets),
      stackTrace: entry.stackTrace == null
          ? null
          : LogSanitizer.sanitize(entry.stackTrace!, extraSecrets: secrets),
    );

    _recent.addLast(sanitized);
    while (_recent.length > maxMemoryEntries) {
      _recent.removeFirst();
    }

    if (_directoryProvider == null) return;
    final formatted = '${sanitized.formatLine()}\n';
    _writeChain = _writeChain.then((_) => _writeLine(formatted));
  }

  /// 等待所有挂起的异步文件写入与滚动完成。
  Future<void> flush() => _writeChain;

  /// 按时间从旧到新合并读取全部滚动文件；若无文件则回退内存缓冲。
  ///
  /// 超出 [maxBytes] 时保留尾部最新日志，并在开头附带截断标记。
  Future<String> readCombinedLogs({int maxBytes = 512 * 1024}) async {
    await flush();
    final dir = await _ensureDirectory();
    if (dir == null) {
      return _formatRecentMemory();
    }

    try {
      final buf = StringBuffer();
      var foundFile = false;
      for (var i = maxFileCount - 1; i >= 0; i--) {
        final file = _fileForIndex(dir, i);
        if (!file.existsSync()) continue;
        foundFile = true;
        final content = await file.readAsString();
        if (content.isNotEmpty) {
          buf.write(content);
          if (!content.endsWith('\n')) buf.writeln();
        }
      }
      if (!foundFile) {
        return _formatRecentMemory();
      }
      return _truncateTail(buf.toString(), maxBytes: maxBytes);
    } on FileSystemException {
      return _formatRecentMemory();
    }
  }

  /// 查询当前日志文件数与总体积。
  Future<LogStorageSummary> inspectStorage() async {
    await flush();
    final dir = await _ensureDirectory();
    if (dir == null) {
      return LogStorageSummary(
        fileCount: 0,
        totalBytes: 0,
        recentEntryCount: _recent.length,
      );
    }

    var fileCount = 0;
    var totalBytes = 0;
    try {
      for (var i = 0; i < maxFileCount; i++) {
        final file = _fileForIndex(dir, i);
        if (!file.existsSync()) continue;
        final size = await file.length();
        if (size <= 0) continue;
        fileCount += 1;
        totalBytes += size;
      }
    } on FileSystemException {
      return LogStorageSummary(
        fileCount: fileCount,
        totalBytes: totalBytes,
        recentEntryCount: _recent.length,
      );
    }
    return LogStorageSummary(
      fileCount: fileCount,
      totalBytes: totalBytes,
      recentEntryCount: _recent.length,
    );
  }

  /// 清空内存缓冲并删除全部滚动日志文件。
  Future<void> clear() async {
    _recent.clear();
    _writeChain = _writeChain.then((_) => _deleteAllFiles());
    await _writeChain;
  }

  Future<void> _writeLine(String line) async {
    final dir = await _ensureDirectory();
    if (dir == null) return;
    final bytes = utf8.encode(line);
    try {
      final active = _fileForIndex(dir, 0);
      if (_activeBytes < 0) {
        _activeBytes = active.existsSync() ? await active.length() : 0;
      }
      if (_activeBytes > 0 && _activeBytes + bytes.length > maxFileBytes) {
        await _rotateFiles(dir);
        _activeBytes = 0;
      }
      await active.writeAsBytes(bytes, mode: FileMode.append, flush: true);
      _activeBytes += bytes.length;
    } on FileSystemException {
      // 磁盘不可写/空间不足时静默退化到内存缓冲，禁止反向调用 debugPrint 触发递归。
      _activeBytes = -1;
    }
  }

  Future<void> _rotateFiles(Directory dir) async {
    final oldest = _fileForIndex(dir, maxFileCount - 1);
    if (oldest.existsSync()) {
      await oldest.delete();
    }
    for (var i = maxFileCount - 2; i >= 0; i--) {
      final src = _fileForIndex(dir, i);
      if (!src.existsSync()) continue;
      final dst = _fileForIndex(dir, i + 1);
      if (dst.existsSync()) {
        await dst.delete();
      }
      await src.rename(dst.path);
    }
  }

  Future<void> _deleteAllFiles() async {
    _activeBytes = 0;
    final dir = await _ensureDirectory();
    if (dir == null) return;
    try {
      for (var i = 0; i < maxFileCount; i++) {
        final file = _fileForIndex(dir, i);
        if (file.existsSync()) {
          await file.delete();
        }
      }
    } on FileSystemException {
      _activeBytes = -1;
    }
  }

  Future<Directory?> _ensureDirectory() async {
    if (_resolvedDir != null) return _resolvedDir;
    final provider = _directoryProvider;
    if (provider == null) return null;
    try {
      final dir = await provider();
      if (!dir.existsSync()) {
        await dir.create(recursive: true);
      }
      _resolvedDir = dir;
      return dir;
    } on Exception {
      return null;
    }
  }

  File _fileForIndex(Directory dir, int index) {
    final name = index == 0 ? filePrefix : '$filePrefix.$index';
    return File('${dir.path}${Platform.pathSeparator}$name');
  }

  String _formatRecentMemory() {
    if (_recent.isEmpty) return '';
    return '${_recent.map((AppLogEntry e) => e.formatLine()).join('\n')}\n';
  }

  String _truncateTail(String text, {required int maxBytes}) {
    final encoded = utf8.encode(text);
    if (encoded.length <= maxBytes) return text;
    final slice = encoded.sublist(encoded.length - maxBytes);
    final decoded = utf8.decode(slice, allowMalformed: true);
    final firstNewline = decoded.indexOf('\n');
    final body = firstNewline >= 0
        ? decoded.substring(firstNewline + 1)
        : decoded;
    return '... [earlier logs truncated] ...\n$body';
  }
}
