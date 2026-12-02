import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/l10n/failure_text.dart';

/// 在当前 [ScaffoldMessengerState] 上以统一方式提示一条操作消息。
void showActionSnackBar(ScaffoldMessengerState? messenger, String message) {
  if (messenger == null) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// 将 [ShelfFailure] 翻译为本地化标题并弹出 SnackBar 反馈。
void showFailureSnackBar(
  ScaffoldMessengerState? messenger,
  AppLocalizations l10n,
  ShelfFailure failure,
) {
  showActionSnackBar(messenger, l10n.failureTitle(failure.kind));
}
