import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'package:yomu_local_archive/src/archive_errors.dart';
import 'package:yomu_local_archive/src/byte_source.dart';

/// 面向高延迟介质（WebDAV HTTP Range / SMB Offset Read）的块对齐 LRU 缓冲字节源。
///
/// 特性：
/// - 将小区间读（如 ZIP 30B 局部文件头 + 紧邻载荷）对齐到固定块（默认 128 KiB），
///   把单页读取的 2 次网络往返收敛为 1 次；
/// - 跨多个未命中连续块的区间读自动合并为**单次底层 `readRange` 请求**，避免请求放大；
/// - 内置有界块 LRU（默认 24 块 ≈ 3 MiB），控制单本打开归档的内存上限。
final class BufferedRangeByteSource implements RandomAccessByteSource {
  BufferedRangeByteSource(
    this._inner, {
    this.chunkSize = defaultChunkSize,
    this.maxCachedChunks = defaultMaxCachedChunks,
    int? knownLength,
  }) : assert(chunkSize > 0, 'chunkSize must be positive'),
       assert(maxCachedChunks > 0, 'maxCachedChunks must be positive'),
       _cachedLength = knownLength;

  static const int defaultChunkSize = 128 * 1024;
  static const int defaultMaxCachedChunks = 24;

  final RandomAccessByteSource _inner;
  final int chunkSize;
  final int maxCachedChunks;

  final LinkedHashMap<int, Uint8List> _chunks = LinkedHashMap<int, Uint8List>();
  final Map<int, Future<Uint8List>> _inFlight = <int, Future<Uint8List>>{};
  int? _cachedLength;
  bool _closed = false;

  @override
  Future<int> length() async {
    _ensureOpen();
    final cached = _cachedLength;
    if (cached != null) return cached;
    final len = await _inner.length();
    _cachedLength = len;
    return len;
  }

  @override
  Future<Uint8List> readRange(int offset, int count) async {
    _ensureOpen();
    if (offset < 0 || count < 0) {
      throw ArgumentError('Invalid range: offset=$offset, count=$count');
    }
    if (count == 0) return Uint8List(0);

    final totalLen = await length();
    if (offset >= totalLen) return Uint8List(0);
    final effectiveCount = (offset + count > totalLen)
        ? (totalLen - offset)
        : count;
    if (effectiveCount <= 0) return Uint8List(0);

    final firstChunk = offset ~/ chunkSize;
    final lastChunk = (offset + effectiveCount - 1) ~/ chunkSize;

    // 针对尚未缓存且无在途请求的连续块，合并为单次底层区间读。
    await _prefetchMissingSpans(firstChunk, lastChunk, totalLen);

    if (firstChunk == lastChunk) {
      final chunk = await _getChunk(firstChunk, totalLen);
      final localStart = offset - firstChunk * chunkSize;
      if (localStart >= chunk.length) return Uint8List(0);
      final localEnd = (localStart + effectiveCount).clamp(
        localStart,
        chunk.length,
      );
      return Uint8List.fromList(
        Uint8List.sublistView(chunk, localStart, localEnd),
      );
    }

    final builder = BytesBuilder(copy: false);
    var remaining = effectiveCount;
    var cursor = offset;
    for (var idx = firstChunk; idx <= lastChunk && remaining > 0; idx++) {
      final chunk = await _getChunk(idx, totalLen);
      final localStart = cursor - idx * chunkSize;
      if (localStart >= chunk.length) break;
      final available = chunk.length - localStart;
      final take = available < remaining ? available : remaining;
      builder.add(Uint8List.sublistView(chunk, localStart, localStart + take));
      cursor += take;
      remaining -= take;
      if (chunk.length < chunkSize && idx < lastChunk) {
        // 底层提前返回短读（EOF），停止继续拼接。
        break;
      }
    }
    return builder.takeBytes();
  }

  Future<void> _prefetchMissingSpans(
    int firstChunk,
    int lastChunk,
    int totalLen,
  ) async {
    var cursor = firstChunk;
    while (cursor <= lastChunk) {
      while (cursor <= lastChunk &&
          (_chunks.containsKey(cursor) || _inFlight.containsKey(cursor))) {
        cursor++;
      }
      if (cursor > lastChunk) break;
      final spanStart = cursor;
      while (cursor <= lastChunk &&
          !_chunks.containsKey(cursor) &&
          !_inFlight.containsKey(cursor)) {
        cursor++;
      }
      final spanEnd = cursor - 1;
      await _fetchSpan(spanStart, spanEnd, totalLen);
    }
  }

  Future<void> _fetchSpan(int startChunk, int endChunk, int totalLen) async {
    final byteStart = startChunk * chunkSize;
    final rawByteEnd = (endChunk + 1) * chunkSize;
    final byteEnd = rawByteEnd > totalLen ? totalLen : rawByteEnd;
    final readLen = byteEnd - byteStart;
    if (readLen <= 0) return;

    final completers = <int, Completer<Uint8List>>{};
    for (var idx = startChunk; idx <= endChunk; idx++) {
      final c = Completer<Uint8List>();
      completers[idx] = c;
      _inFlight[idx] = c.future;
    }

    try {
      final data = await _inner.readRange(byteStart, readLen);
      for (var idx = startChunk; idx <= endChunk; idx++) {
        final relStart = (idx - startChunk) * chunkSize;
        final Uint8List slice;
        if (relStart >= data.length) {
          slice = Uint8List(0);
        } else {
          final relEnd = (relStart + chunkSize).clamp(relStart, data.length);
          slice = Uint8List.fromList(
            Uint8List.sublistView(data, relStart, relEnd),
          );
        }
        if (!_closed && slice.isNotEmpty) {
          _putChunk(idx, slice);
        }
        _inFlight.remove(idx)?.ignore();
        completers[idx]!.complete(slice);
      }
    } on Object catch (error, stackTrace) {
      for (var idx = startChunk; idx <= endChunk; idx++) {
        _inFlight.remove(idx)?.ignore();
        completers[idx]!.completeError(error, stackTrace);
      }
      rethrow;
    }
  }

  Future<Uint8List> _getChunk(int index, int totalLen) async {
    final cached = _chunks.remove(index);
    if (cached != null) {
      _chunks[index] = cached;
      return cached;
    }
    final pending = _inFlight[index];
    if (pending != null) return pending;
    await _fetchSpan(index, index, totalLen);
    return _chunks[index] ?? Uint8List(0);
  }

  void _putChunk(int index, Uint8List bytes) {
    _chunks.remove(index);
    _chunks[index] = bytes;
    while (_chunks.length > maxCachedChunks) {
      _chunks.remove(_chunks.keys.first);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _chunks.clear();
    await _inner.close();
  }

  void _ensureOpen() {
    if (_closed) {
      throw const ArchiveException(
        ArchiveErrorKind.ioError,
        'Buffered byte source is closed',
      );
    }
  }
}
