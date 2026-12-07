import 'dart:collection';
import 'dart:typed_data';

import 'package:yomu_local_archive/yomu_local_archive.dart';

/// 打开本地归档阅读器时补齐每页宽高的协作者。
///
/// 为什么需要它：宽幅合扫页切分、双页分组与"哪些页是跨页图"全都依赖页尺寸，而扫描期
/// 为了省 IO 不嗅探尺寸（`sniffDimensions: false`）、页表也不落盘，于是打开阅读器时
/// 每页 `width/height` 都是 null——宽页判定永远为假。
///
/// 策略（P1 分层嗅探）：
/// 1. 优先复用会话级 [cachedDimensions]（0 IO）；
/// 2. 本地支持仅读文件头的容器（文件夹 / TAR / 未压缩 Stored CBZ）走 [fastSniffPage]，
///    单页仅读 ≤32 KB 头部、不解压整图，可毫秒级覆盖全书（上限 [fastBudget] 页）；
/// 3. 其余需整页解码/解压或远程挂载的页，以当前续读页 [centerPage] 为中心按“前 2 后 1”
///    优先级补齐 [budget] 页，超出预算的页由阅读器预取与运行时 `ReaderMeasuredDimensions` 回流补全；
/// 4. 单页读取失败（缺页/损坏/加密未解）只让该页保持未知尺寸，不影响整本书打开。
final class ArchivePageDimensionSniffer {
  ArchivePageDimensionSniffer({
    required this.readPageBytes,
    this.fastSniffPage,
    this.budget = defaultBudget,
    this.fastBudget = defaultFastBudget,
    this.centerPage = 1,
    this.cachedDimensions,
  });

  /// 本地压缩包整页回退嗅探预算。
  static const int defaultBudget = 64;

  /// 本地轻量头部嗅探预算（仅读 ≤32 KB 头，可覆盖整本单行本/合集）。
  static const int defaultFastBudget = 1024;

  /// 远程网盘（WebDAV / SMB）开书即时窗口预算：覆盖当前页及紧邻页，避免阻塞开书。
  static const int remoteWindowBudget = 4;

  /// 按 1 基页码取整页字节（由仓库注入，天然走字节 LRU，不会重复落盘读取）。
  final Future<Uint8List> Function(int page) readPageBytes;

  /// 可选的轻量头部嗅探回调（免整页读取与解压）。
  final Future<ImageSize?> Function(int page)? fastSniffPage;

  final int budget;
  final int fastBudget;

  /// 1 基当前阅读锚点页码（续读时优先嗅探当前页附近，而非永远从第 1 页开始）。
  final int centerPage;

  /// 可选的会话级尺寸缓存（1 基页码 → 宽高）；命中即跳过 IO，新测结果同步写回。
  final Map<int, ImageSize>? cachedDimensions;

  /// 补齐页表里的未知尺寸；没有任何页需要补时原样返回 `entries`。
  Future<List<ArchivePageEntry>> fill(List<ArchivePageEntry> entries) async {
    if (entries.isEmpty) return entries;

    final resolved = <int, ImageSize>{};
    final cache = cachedDimensions;
    final missing = <int>[];
    for (var i = 0; i < entries.length; i++) {
      if (_hasSize(entries[i])) continue;
      final cached = cache?[i + 1];
      if (cached != null && cached.width > 0 && cached.height > 0) {
        resolved[i] = cached;
      } else {
        missing.add(i);
      }
    }

    if (missing.isEmpty) {
      return resolved.isEmpty ? entries : _applyResolved(entries, resolved);
    }

    final prioritized = orderMissingIndexes(
      missing,
      centerIndex: (centerPage - 1).clamp(0, entries.length - 1),
    );

    final stillMissing = <int>[];
    final fast = fastSniffPage;
    if (fast != null && fastBudget > 0) {
      var fastUsed = 0;
      for (final index in prioritized) {
        if (fastUsed >= fastBudget) {
          stillMissing.add(index);
          continue;
        }
        fastUsed++;
        final dims = await _tryFast(fast, index + 1);
        if (dims != null) {
          resolved[index] = dims;
          cache?[index + 1] = dims;
        } else {
          stillMissing.add(index);
        }
      }
    } else {
      stillMissing.addAll(prioritized);
    }

    if (budget > 0 && stillMissing.isNotEmpty) {
      for (final index in stillMissing.take(budget)) {
        final dims = await _sniffFull(index + 1);
        if (dims != null) {
          resolved[index] = dims;
          cache?[index + 1] = dims;
        }
      }
    }

    if (resolved.isEmpty) return entries;
    return _applyResolved(entries, resolved);
  }

  /// 按当前锚点 [centerIndex] 向两侧扩展排序（前进 2 页、回退 1 页交替），保证续读页与后续页最先就绪。
  static List<int> orderMissingIndexes(
    List<int> missing, {
    required int centerIndex,
  }) {
    if (missing.length <= 1 || centerIndex <= 0) return missing;
    final ahead = <int>[];
    final behind = <int>[];
    for (final idx in missing) {
      if (idx >= centerIndex) {
        ahead.add(idx);
      } else {
        behind.add(idx);
      }
    }
    if (behind.isEmpty) return ahead;

    final ordered = <int>[];
    var a = 0;
    var b = behind.length - 1;
    while (a < ahead.length || b >= 0) {
      for (var step = 0; step < 2 && a < ahead.length; step++) {
        ordered.add(ahead[a++]);
      }
      if (b >= 0) {
        ordered.add(behind[b--]);
      }
    }
    return ordered;
  }

  Future<ImageSize?> _tryFast(
    Future<ImageSize?> Function(int page) fast,
    int page,
  ) async {
    try {
      final dims = await fast(page);
      if (dims != null && dims.width > 0 && dims.height > 0) return dims;
      return null;
    } on Object {
      return null;
    }
  }

  Future<ImageSize?> _sniffFull(int page) async {
    try {
      return sniffImageDimensions(await readPageBytes(page));
    } on Object {
      // 尺寸嗅探是锦上添花：缺页/损坏/加密都只是让该页保持"尺寸未知"，
      // 阅读该页时仍会走正常的错误提示与重试路径。
      return null;
    }
  }

  static bool _hasSize(ArchivePageEntry entry) =>
      (entry.width ?? 0) > 0 && (entry.height ?? 0) > 0;

  static List<ArchivePageEntry> _applyResolved(
    List<ArchivePageEntry> entries,
    Map<int, ImageSize> resolved,
  ) => <ArchivePageEntry>[
    for (var i = 0; i < entries.length; i++)
      _withDimensions(entries[i], resolved[i]),
  ];

  static ArchivePageEntry _withDimensions(
    ArchivePageEntry entry,
    ImageSize? dims,
  ) {
    if (dims == null) return entry;
    return ArchivePageEntry(
      number: entry.number,
      entryName: entry.entryName,
      uncompressedSize: entry.uncompressedSize,
      compressedSize: entry.compressedSize,
      localHeaderOffset: entry.localHeaderOffset,
      compressionMethod: entry.compressionMethod,
      width: dims.width,
      height: dims.height,
      mediaType: entry.mediaType,
    );
  }
}

/// 会话级书籍页尺寸缓存（按 bookId LRU 保留最近打开的 32 本书，重进阅读器零 IO 复原）。
final class BookPageDimensionCache {
  BookPageDimensionCache({this.maxBooks = 32});

  final int maxBooks;
  final LinkedHashMap<String, _CachedBookDimensions> _books =
      LinkedHashMap<String, _CachedBookDimensions>();

  Map<int, ImageSize> cacheFor(
    String bookId, {
    required int? modifiedMs,
    required int pageCount,
  }) {
    final existing = _books.remove(bookId);
    if (existing != null &&
        existing.modifiedMs == modifiedMs &&
        existing.pageCount == pageCount) {
      _books[bookId] = existing;
      return existing.sizes;
    }
    while (_books.length >= maxBooks) {
      _books.remove(_books.keys.first);
    }
    final created = _CachedBookDimensions(
      modifiedMs: modifiedMs,
      pageCount: pageCount,
    );
    _books[bookId] = created;
    return created.sizes;
  }

  /// 在读页流程中顺手缓存已读取页图的头部尺寸（零额外 IO）。
  void recordFromBytes(String bookId, int page, Uint8List bytes) {
    final existing = _books[bookId];
    if (existing == null || existing.sizes.containsKey(page)) return;
    final dims = sniffImageDimensions(bytes);
    if (dims != null && dims.width > 0 && dims.height > 0) {
      existing.sizes[page] = dims;
    }
  }

  void invalidate(String bookId) => _books.remove(bookId);
}

final class _CachedBookDimensions {
  _CachedBookDimensions({required this.modifiedMs, required this.pageCount});

  final int? modifiedMs;
  final int pageCount;
  final Map<int, ImageSize> sizes = <int, ImageSize>{};
}
