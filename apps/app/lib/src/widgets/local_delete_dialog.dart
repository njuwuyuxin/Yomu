import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';

/// 弹出「从本机删除？」二次确认对话框（归位至 widgets 层，不再混入 providers/）。
Future<bool> confirmDeleteLocalItems(
  BuildContext context, {
  required int count,
}) async {
  final l10n = AppLocalizations.of(context);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      key: const Key('confirm-delete-local-dialog'),
      title: Text(l10n.deleteLocalSeriesTitle),
      content: Text(l10n.deleteLocalSeriesBody(count)),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.cancel),
        ),
        FilledButton(
          key: const Key('confirm-delete-local-ok'),
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.delete),
        ),
      ],
    ),
  );
  return confirmed ?? false;
}
