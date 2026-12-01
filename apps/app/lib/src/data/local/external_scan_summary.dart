import 'package:yomu/src/data/local/local_comic_importer_models.dart';

/// 单次扫描中一本书失败的结构化原因（供横幅给出"为什么没导入"）。
final class ExternalScanFailure {
  const ExternalScanFailure({required this.name, required this.reason});

  final String name;
  final ImportFailureReason reason;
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
    this.incomplete = false,
    this.unreadableDirs = 0,
    this.failures = const <ExternalScanFailure>[],
  });

  final int added;
  final int updated;
  final int skipped;
  final int removed;
  final int failed;
  final int cloudPlaceholders;
  final bool cancelled;

  /// 目录树没有被完整枚举（子目录读不到 / 超出深度上限），本次**没有**清理索引。
  final bool incomplete;
  final int unreadableDirs;

  /// 失败明细（最多保留前若干条，用于给出准确原因而不是只有一个数字）。
  final List<ExternalScanFailure> failures;

  ExternalScanSummary operator +(ExternalScanSummary other) =>
      ExternalScanSummary(
        added: added + other.added,
        updated: updated + other.updated,
        skipped: skipped + other.skipped,
        removed: removed + other.removed,
        failed: failed + other.failed,
        cloudPlaceholders: cloudPlaceholders + other.cloudPlaceholders,
        cancelled: cancelled || other.cancelled,
        incomplete: incomplete || other.incomplete,
        unreadableDirs: unreadableDirs + other.unreadableDirs,
        failures: <ExternalScanFailure>[
          ...failures,
          ...other.failures,
        ].take(maxScanFailureDetails).toList(growable: false),
      );
}

/// 单次扫描最多保留的失败明细条数（避免巨型目录把内存与横幅撑爆）。
const int maxScanFailureDetails = 20;
