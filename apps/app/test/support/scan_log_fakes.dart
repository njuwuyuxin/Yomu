import 'package:yomu/src/providers/local_library_scan_controller.dart';
import 'package:yomu/src/providers/local_library_scan_state.dart';
import 'package:yomu/src/providers/local_scan_log_provider.dart';

/// 固定返回给定状态的扫描日志控制器（页面/黄金图测试用）。
final class FixedScanLogController extends LocalScanLogController {
  FixedScanLogController(this._fixed);

  final LocalScanLogState _fixed;

  @override
  LocalScanLogState build() => _fixed;
}

/// 固定返回给定状态的本地书库扫描控制器（用于停留在"扫描中"横幅）。
final class FixedLocalLibraryScanController extends LocalLibraryScanController {
  FixedLocalLibraryScanController(this._fixed);

  final LocalLibraryScanState _fixed;

  @override
  LocalLibraryScanState build() => _fixed;
}

ExternalScanEvent sampleScanLogEvent({
  required ExternalScanEventKind kind,
  required String name,
  String relativePath = '',
  ImportFailureReason? reason,
  String rootName = 'SD Card · Comics',
}) => ExternalScanEvent(
  rootId: 'root_sd',
  rootName: rootName,
  name: name,
  relativePath: relativePath,
  kind: kind,
  reason: reason,
);

/// 一张有新增、更新、跳过、失败、移除的完整扫描日志（固定数据，无时钟）。
LocalScanLogState sampleScanLogState() {
  final events = <ExternalScanEvent>[
    sampleScanLogEvent(
      kind: ExternalScanEventKind.added,
      name: 'Vol.1.cbz',
      relativePath: 'Frieren/Vol.1.cbz',
    ),
    sampleScanLogEvent(
      kind: ExternalScanEventKind.updated,
      name: 'Vol.2.cbz',
      relativePath: 'Frieren/Vol.2.cbz',
    ),
    sampleScanLogEvent(
      kind: ExternalScanEventKind.skipped,
      name: 'Vol.3.cbz',
      relativePath: 'Frieren/Vol.3.cbz',
    ),
    sampleScanLogEvent(
      kind: ExternalScanEventKind.failed,
      name: 'Vol.4.cbz',
      relativePath: 'Frieren/Vol.4.cbz',
      reason: ImportFailureReason.encrypted,
    ),
    sampleScanLogEvent(
      kind: ExternalScanEventKind.added,
      name: 'Side Story',
      relativePath: 'Extras/Side Story',
    ),
    sampleScanLogEvent(
      kind: ExternalScanEventKind.failed,
      name: 'Old Volume.cbz',
      relativePath: 'Extras/Old Volume.cbz',
      reason: ImportFailureReason.permissionDenied,
    ),
    sampleScanLogEvent(
      kind: ExternalScanEventKind.removed,
      name: 'Deleted Volume',
      relativePath: 'Extras/Deleted Volume.cbz',
    ),
  ];
  return LocalScanLogState(
    status: LocalScanLogStatus.completed,
    currentRootName: 'SD Card · Comics',
    roots: const <String>['SD Card · Comics'],
    scanned: 7,
    total: 7,
    added: 2,
    updated: 1,
    skipped: 1,
    removed: 1,
    failed: 2,
    entries: events,
    failures: events.where((ExternalScanEvent e) => e.isFailure).toList(),
  );
}
