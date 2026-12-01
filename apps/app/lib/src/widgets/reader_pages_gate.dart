import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/archive_password_provider.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/widgets/archive_password_dialog.dart';
import 'package:yomu/src/widgets/reader_chrome.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 弹出加密漫画密码输入框，保存密码并刷新阅读器页表与书架封面缓存。
Future<void> unlockEncryptedReaderBook({
  required BuildContext context,
  required WidgetRef ref,
  required ReaderBookQuery bookQuery,
  required String bookName,
}) async {
  final submission = await showArchivePasswordDialog(
    context,
    fileName: bookName,
  );
  if (submission == null || submission.password.isEmpty) return;
  final store = ref.read(archivePasswordStoreProvider);
  await store.saveBookPassword(bookQuery.bookId, submission.password);
  if (submission.saveToDictionary) {
    await ref.read(commonPasswordsProvider.notifier).add(submission.password);
  }
  ref
    ..invalidate(readerPagesProvider(bookQuery))
    ..invalidate(readerBookProvider(bookQuery))
    ..invalidate(
      bookCoverProvider((sourceKey: bookQuery.sourceKey, id: bookQuery.bookId)),
    );
  if (bookQuery.sourceKey == kLocalSourceKey) {
    ref.invalidate(seriesBooksProvider);
  }
}

/// 页列表的三种"还不能读"：加载中 / 失败 / 空书。都过了才调用 [builder]。
///
/// 从 `ReaderScreen` 拆出来，页面只处理"有页可读"的情况。
/// 按 `hasError` / `value` 判断，不用 `switch` 匹配 `AsyncError`
/// （Riverpod 3 首次失败给的是 `AsyncLoading` + `hasError`，见 AGENTS.md）。
class ReaderPagesGate extends StatelessWidget {
  const ReaderPagesGate({
    required this.pages,
    required this.palette,
    required this.onRetry,
    required this.builder,
    this.onUnlock,
    super.key,
  });

  final AsyncValue<List<PageInfo>> pages;
  final ReaderPalette palette;
  final VoidCallback onRetry;
  final VoidCallback? onUnlock;
  final Widget Function(List<PageInfo> pages) builder;

  @override
  Widget build(BuildContext context) {
    final error = pages.error;
    final value = pages.value;
    if (error != null) {
      return ReaderFailure(
        failure: error,
        palette: palette,
        onRetry: onRetry,
        onUnlock: onUnlock,
      );
    }
    if (value == null) {
      return Scaffold(
        backgroundColor: palette.background,
        body: Center(
          child: CircularProgressIndicator(color: palette.onBackgroundMuted),
        ),
      );
    }
    if (value.isEmpty) {
      return ReaderFailure(
        failure: const ProtocolFailure(),
        palette: palette,
        title: AppLocalizations.of(context).readerNoPages,
        onRetry: onRetry,
      );
    }
    return builder(value);
  }
}
