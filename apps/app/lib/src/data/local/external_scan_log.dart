import 'package:yomu/src/data/local/local_comic_importer_models.dart';

/// 外部挂载目录扫描中单个条目的处理结果。
enum ExternalScanEventKind { added, updated, skipped, failed, removed }

/// 扫描明细事件：一条对应一个文件 / 文件夹（或一个无法访问的挂载根）。
///
/// 扫描器逐条发事件，控制器把它追加到实时日志；[ExternalScanSummary] 仍然
/// 负责聚合统计，两者互不替代：汇总给横幅，明细给「扫描详情」页。
final class ExternalScanEvent {
  const ExternalScanEvent({
    required this.rootId,
    required this.rootName,
    required this.name,
    required this.relativePath,
    required this.kind,
    this.reason,
  });

  /// 挂载根 ID（只用于日志去重/诊断，不展示）。
  final String rootId;

  /// 挂载根展示名（多根扫描时用于区分同名文件）。
  final String rootName;

  /// 文件名或文件夹名。
  final String name;

  /// 挂载根内的相对路径；无法访问的根为空串。
  final String relativePath;

  final ExternalScanEventKind kind;

  /// 仅 [ExternalScanEventKind.failed] 有值。
  final ImportFailureReason? reason;

  bool get isFailure => kind == ExternalScanEventKind.failed;

  bool get isImported =>
      kind == ExternalScanEventKind.added ||
      kind == ExternalScanEventKind.updated;
}
