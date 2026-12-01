import 'package:yomu_platform/yomu_platform.dart';

/// 已挂载外部漫画根目录的展示快照（与 Drift `LocalMountedRootsRow` 解耦，供 UI 层消费）。
final class MountedRootSummary {
  const MountedRootSummary({
    required this.id,
    required this.displayName,
    required this.uriOrBookmark,
    required this.kind,
    required this.enabled,
    required this.hasNomedia,
    required this.booksCount,
    required this.createdAt,
    this.configJson,
  });

  final String id;
  final String displayName;
  final String uriOrBookmark;
  final ExternalRootKind kind;
  final bool enabled;
  final bool hasNomedia;
  final int booksCount;
  final DateTime createdAt;
  final String? configJson;

  MountedExternalRoot toExternalRoot() => MountedExternalRoot(
    id: id,
    displayName: displayName,
    uriOrBookmark: uriOrBookmark,
    kind: kind,
    hasNomedia: hasNomedia,
    configJson: configJson,
  );
}

/// 按「协议 + 外部 URI/路径」收敛重复的挂载根，只保留最早创建的一项。
///
/// 挂载根的身份是外部目录本身，而不是每次选择目录时新生成的 id：旧版本重复挂载
/// 同一目录会写入多行，列表若原样渲染就会出现两个同名目录，卸载其中一行后另一行
/// 仍以「幽灵行」形式残留。输入需按 `createdAt` 升序（`allMountedRoots` 的排序）。
List<MountedRootSummary> dedupeMountedRoots(
  Iterable<MountedRootSummary> roots,
) {
  final seen = <String>{};
  final unique = <MountedRootSummary>[];
  for (final root in roots) {
    if (seen.add('${root.kind.name}\u0000${root.uriOrBookmark}')) {
      unique.add(root);
    }
  }
  return unique;
}
