import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 本地书库扫描控制器状态（扫描进度、最后一次统计与可操作的失败语义）。
///
/// 失败态只暴露结构化错误枚举（[lastErrorKind] / [lastFailureKind]），
/// 严禁把原始 `error.toString()`、绝对路径、远程 URL/主机名或 SQL 片段带进 UI 状态。
final class LocalLibraryScanState {
  const LocalLibraryScanState({
    this.scanning = false,
    this.cancelling = false,
    this.currentRootName = '',
    this.scanned = 0,
    this.total = 0,
    this.lastSummary,
    this.hasError = false,
    this.lastErrorKind,
    this.lastFailureKind,
  });

  final bool scanning;
  final bool cancelling;
  final String currentRootName;
  final int scanned;
  final int total;
  final ExternalScanSummary? lastSummary;
  final bool hasError;
  final ExternalRootErrorKind? lastErrorKind;
  final ShelfFailureKind? lastFailureKind;

  LocalLibraryScanState copyWith({
    bool? scanning,
    bool? cancelling,
    String? currentRootName,
    int? scanned,
    int? total,
    ExternalScanSummary? lastSummary,
    bool? hasError,
    ExternalRootErrorKind? lastErrorKind,
    ShelfFailureKind? lastFailureKind,
    bool clearLastError = false,
  }) => LocalLibraryScanState(
    scanning: scanning ?? this.scanning,
    cancelling: cancelling ?? this.cancelling,
    currentRootName: currentRootName ?? this.currentRootName,
    scanned: scanned ?? this.scanned,
    total: total ?? this.total,
    lastSummary: lastSummary ?? this.lastSummary,
    hasError: clearLastError ? false : (hasError ?? this.hasError),
    lastErrorKind: clearLastError
        ? null
        : (lastErrorKind ?? this.lastErrorKind),
    lastFailureKind: clearLastError
        ? null
        : (lastFailureKind ?? this.lastFailureKind),
  );
}
