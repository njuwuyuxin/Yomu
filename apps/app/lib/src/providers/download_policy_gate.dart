import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:yomu/src/data/logging/app_logger.dart';
import 'package:yomu/src/providers/download_providers.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 下载前的网络检查（DLD-01）。
///
/// 返回 `true` 表示被「仅 Wi-Fi」策略拦截；**判断不出网络类型时一律放行**（见 `NetworkKind.unknown`）：
/// 拿不到信息就把用户拦住，是最难排查的那种问题。
/// 标记已读之后，按策略删掉这一本的下载（DLD-01"读完自动删除"）。
///
/// 现在的触发点是**用户标记已读**（单本菜单 / 批量标记），不是"阅读进度自然读完"——
/// 那条路径在同步层，暂时没有回调点。这点写在 docs 里，不假装是全自动。
Future<void> maybeDeleteReadDownload(Ref ref, Book book) async {
  try {
    final policy = ref.read(downloadPolicyProvider).value;
    if (policy == null || !policy.autoDeleteRead) return;
    final sourceKey = book.isCloud ? book.sourceKey : null;
    final record = await ref.read(
      downloadedForSourceProvider((sourceKey: sourceKey, bookId: book.id))
          .future,
    );
    if (record == null) return;
    await ref.read(downloadsProvider.notifier).delete(book);
  } on Exception catch (error) {
    // 自动删除是"锦上添花"：失败不影响标记已读本身。
    AppLogger.instance.warning(
      'DownloadPolicyGate',
      'auto-delete after mark read failed',
      error: error,
    );
  }
}

/// 供 UI 在发起下载前检查是否被「仅 Wi-Fi」策略拦截（不耦合本地化文案）。
Future<bool> isDownloadBlockedByWifi(WidgetRef ref) async {
  try {
    // 用 `value` 而不是 `future`：策略还没读到时**放行**，
    // 也让"点下载"不必等一次设置读取。
    final policy = ref.read(downloadPolicyProvider).value;
    if (policy == null || !policy.wifiOnly) return false;
    final kind = await ref.read(networkProbeProvider).current();
    return kind == NetworkKind.cellular;
  } on Exception catch (error) {
    // 设置读不出来就放行：下载不该因为"读不到设置"而不可用。
    AppLogger.instance.warning(
      'DownloadPolicyGate',
      'network probe failed',
      error: error,
    );
    return false;
  }
}

/// 供下载队列调度器复用：仅当开启"仅 Wi-Fi"且探测到蜂窝网络时返回 true。
Future<bool> isBlockedByWifiPolicy(Ref ref) async {
  final policy = ref.read(downloadPolicyProvider).value;
  if (!(policy?.wifiOnly ?? false)) return false;
  try {
    return await ref.read(networkProbeProvider).current() ==
        NetworkKind.cellular;
  } on Exception catch (error) {
    AppLogger.instance.warning(
      'DownloadsController',
      'network probe failed',
      error: error,
    );
    return false;
  }
}
