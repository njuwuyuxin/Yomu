import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/l10n/import_failure_text.dart';
import 'package:yomu/src/providers/local_import_provider.dart';
import 'package:yomu/src/widgets/archive_password_dialog.dart';

/// 本机导入动作：系统文件 / 目录选择器、压缩包密码回调与结果提示的唯一入口。
///
/// 书架空态、顶栏「+」菜单与本地书库管理中心共用这里，避免三处各写一份
/// 选择器与提示逻辑后行为漂移。
Future<void> runLocalArchiveImport(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l10n = AppLocalizations.of(context);
  final result = await ref
      .read(localImportProvider.notifier)
      .pickAndImportArchives(
        onPasswordPrompt: (String fileName, {bool wrongAttempt = false}) async {
          if (!context.mounted) return null;
          final sub = await showArchivePasswordDialog(
            context,
            fileName: fileName,
            wrongAttempt: wrongAttempt,
          );
          if (sub == null) return null;
          return (
            password: sub.password,
            saveToDictionary: sub.saveToDictionary,
          );
        },
      );
  if (result == null) return;
  showImportOutcome(messenger, l10n, result);
}

Future<void> runLocalFolderImport(BuildContext context, WidgetRef ref) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final l10n = AppLocalizations.of(context);
  final result = await ref
      .read(localImportProvider.notifier)
      .pickAndImportDirectory(
        onPasswordPrompt: (String fileName, {bool wrongAttempt = false}) async {
          if (!context.mounted) return null;
          final sub = await showArchivePasswordDialog(
            context,
            fileName: fileName,
            wrongAttempt: wrongAttempt,
          );
          if (sub == null) return null;
          return (
            password: sub.password,
            saveToDictionary: sub.saveToDictionary,
          );
        },
      );
  if (result == null) return;
  showImportOutcome(messenger, l10n, result);
}

/// 导入结束后的结果提示：成功、部分成功或仅失败三种，失败只报第一本的真实原因。
void showImportOutcome(
  ScaffoldMessengerState? messenger,
  AppLocalizations l10n,
  LocalImportBatchResult result,
) {
  if (messenger == null) return;
  final String text;
  if (result.importedCount > 0 && !result.hasFailures) {
    text = l10n.importSucceeded(result.importedCount);
  } else if (result.importedCount > 0 && result.hasFailures) {
    text = l10n.importPartialResult(
      result.importedCount,
      result.failures.length,
    );
  } else if (result.hasFailures) {
    // 只说**第一本**的真实原因，再补一句还有几个，绝不把多种原因混成一句。
    final first = result.failures.first;
    final more = result.failures.length - 1;
    final head = l10n.importFailureItemText(first);
    text = more > 0 ? '$head ${l10n.importFailedMore(more)}' : head;
  } else {
    return;
  }
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(text)));
}
