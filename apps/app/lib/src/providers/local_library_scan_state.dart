import 'package:yomu/src/data/local/external_byte_source.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 本地书库扫描控制器状态（扫描进度、最后一次统计与可操作的失败语义）。
final class LocalLibraryScanState {
  const LocalLibraryScanState({
    this.scanning = false,
    this.cancelling = false,
    this.currentRootName = '',
    this.scanned = 0,
    this.total = 0,
    this.lastSummary,
    this.lastError,
    this.lastErrorKind,
  });

  final bool scanning;
  final bool cancelling;
  final String currentRootName;
  final int scanned;
  final int total;
  final ExternalScanSummary? lastSummary;
  final String? lastError;
  final ExternalRootErrorKind? lastErrorKind;

  LocalLibraryScanState copyWith({
    bool? scanning,
    bool? cancelling,
    String? currentRootName,
    int? scanned,
    int? total,
    ExternalScanSummary? lastSummary,
    String? lastError,
    ExternalRootErrorKind? lastErrorKind,
    bool clearLastError = false,
  }) => LocalLibraryScanState(
    scanning: scanning ?? this.scanning,
    cancelling: cancelling ?? this.cancelling,
    currentRootName: currentRootName ?? this.currentRootName,
    scanned: scanned ?? this.scanned,
    total: total ?? this.total,
    lastSummary: lastSummary ?? this.lastSummary,
    lastError: clearLastError ? null : (lastError ?? this.lastError),
    lastErrorKind: clearLastError
        ? null
        : (lastErrorKind ?? this.lastErrorKind),
  );
}
