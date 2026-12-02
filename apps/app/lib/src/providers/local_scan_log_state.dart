import 'package:yomu/src/data/local/external_scan_log.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 一次扫描日志的生命周期状态。
enum LocalScanLogStatus { idle, running, completed, cancelled, failed }

/// 实时日志最多保留的条目数（巨型目录不把内存撑爆；汇总计数仍然精确）。
const int maxScanLogEntries = 500;

/// 失败明细最多保留的条数（失败是用户最需要的信息，单独留一份不被普通日志挤掉）。
const int maxScanLogFailures = 200;

/// 扫描详情页的数据源：最近一次扫描的实时明细、计数与状态。
final class LocalScanLogState {
  const LocalScanLogState({
    this.status = LocalScanLogStatus.idle,
    this.currentRootName = '',
    this.roots = const <String>[],
    this.scanned = 0,
    this.total = 0,
    this.added = 0,
    this.updated = 0,
    this.skipped = 0,
    this.removed = 0,
    this.failed = 0,
    this.entries = const <ExternalScanEvent>[],
    this.failures = const <ExternalScanEvent>[],
    this.omittedEntries = 0,
    this.incomplete = false,
    this.errorKind,
  });

  final LocalScanLogStatus status;

  /// 当前正在扫描的挂载根展示名。
  final String currentRootName;

  /// 本次运行涉及的挂载根（去重，供多根扫描时区分同名文件）。
  final List<String> roots;

  final int scanned;
  final int total;
  final int added;
  final int updated;
  final int skipped;
  final int removed;
  final int failed;

  /// 最近 [maxScanLogEntries] 条明细（含失败；更早的计入 [omittedEntries]）。
  final List<ExternalScanEvent> entries;

  /// 前 [maxScanLogFailures] 条失败明细（不被普通日志挤掉）。
  final List<ExternalScanEvent> failures;

  final int omittedEntries;

  /// 目录树没有完整枚举，本次没有清理失效索引。
  final bool incomplete;

  /// 扫描整体中断时的可操作原因（对应「扫描中断」横幅）。
  final ExternalRootErrorKind? errorKind;

  bool get hasRun => status != LocalScanLogStatus.idle;
  bool get isRunning => status == LocalScanLogStatus.running;

  LocalScanLogState copyWith({
    LocalScanLogStatus? status,
    String? currentRootName,
    List<String>? roots,
    int? scanned,
    int? total,
    int? added,
    int? updated,
    int? skipped,
    int? removed,
    int? failed,
    List<ExternalScanEvent>? entries,
    List<ExternalScanEvent>? failures,
    int? omittedEntries,
    bool? incomplete,
    ExternalRootErrorKind? errorKind,
    bool clearErrorKind = false,
  }) => LocalScanLogState(
    status: status ?? this.status,
    currentRootName: currentRootName ?? this.currentRootName,
    roots: roots ?? this.roots,
    scanned: scanned ?? this.scanned,
    total: total ?? this.total,
    added: added ?? this.added,
    updated: updated ?? this.updated,
    skipped: skipped ?? this.skipped,
    removed: removed ?? this.removed,
    failed: failed ?? this.failed,
    entries: entries ?? this.entries,
    failures: failures ?? this.failures,
    omittedEntries: omittedEntries ?? this.omittedEntries,
    incomplete: incomplete ?? this.incomplete,
    errorKind: clearErrorKind ? null : (errorKind ?? this.errorKind),
  );
}
