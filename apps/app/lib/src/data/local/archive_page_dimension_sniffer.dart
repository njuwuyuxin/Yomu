import 'dart:typed_data';

import 'package:yomu_local_archive/yomu_local_archive.dart';

/// 打开本地归档阅读器时补齐每页宽高的协作者。
///
/// 为什么需要它：宽幅合扫页切分、双页分组与"哪些页是跨页图"全都依赖页尺寸，而扫描期
/// 为了省 IO 不嗅探尺寸（`sniffDimensions: false`）、页表也不落盘，于是打开阅读器时
/// 每页 `width/height` 都是 null——宽页判定永远为假。
///
/// 策略：
/// - 只补**宽高任一未知**的页，已有尺寸的不重复读；
/// - 最多补 [budget] 页（见 [defaultBudget]），超出的页由 `ReaderPageMetricsCache`
///   在真正显示该页时逐页嗅探兜底；
/// - 单页读取失败（缺页/损坏/加密未解）只让该页保持未知尺寸，不影响整本书打开。
final class ArchivePageDimensionSniffer {
  ArchivePageDimensionSniffer({
    required this.readPageBytes,
    this.budget = defaultBudget,
  });

  /// 单本最多补多少页：真实单行本里合扫宽图散落全书，但为嗅探把整本读一遍不划算。
  static const int defaultBudget = 64;

  /// 按 1 基页码取整页字节（由仓库注入，天然走字节 LRU，不会重复落盘读取）。
  final Future<Uint8List> Function(int page) readPageBytes;

  final int budget;

  /// 补齐页表里的未知尺寸；没有任何页需要补时原样返回 `entries`。
  Future<List<ArchivePageEntry>> fill(List<ArchivePageEntry> entries) async {
    if (entries.isEmpty) return entries;
    final missing = <int>[
      for (var i = 0; i < entries.length; i++)
        if (!_hasSize(entries[i])) i,
    ];
    if (missing.isEmpty || budget <= 0) return entries;

    final resolved = <int, ImageSize>{};
    for (final index in missing.take(budget)) {
      final dims = await _sniff(index + 1);
      if (dims != null) resolved[index] = dims;
    }
    if (resolved.isEmpty) return entries;
    return <ArchivePageEntry>[
      for (var i = 0; i < entries.length; i++)
        _withDimensions(entries[i], resolved[i]),
    ];
  }

  Future<ImageSize?> _sniff(int page) async {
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
