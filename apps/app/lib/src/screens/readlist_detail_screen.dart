import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/providers/curation_detail_actions_provider.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/widgets/action_feedback.dart';
import 'package:yomu/src/widgets/curation_detail_rows.dart';
import 'package:yomu/src/widgets/curation_dialogs.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 阅读列表里的书（UI-P3-8 / ARC-12 增量分页 + 完整移出/编辑/删除管理）。
class ReadListDetailScreen extends ConsumerStatefulWidget {
  const ReadListDetailScreen({required this.readListId, this.title, super.key});

  final String readListId;
  final String? title;

  @override
  ConsumerState<ReadListDetailScreen> createState() =>
      _ReadListDetailScreenState();
}

class _ReadListDetailScreenState extends ConsumerState<ReadListDetailScreen> {
  final Set<String> _hiddenIds = <String>{};

  String _displayTitle(AppLocalizations l10n, ReadList? detail) =>
      detail?.name ?? widget.title ?? l10n.readListFallback;

  Future<void> _editReadList(ReadList? detail, String currentName) async {
    final l10n = AppLocalizations.of(context);
    final form = await promptReadListForm(
      context,
      title: l10n.readListEdit,
      initialName: detail?.name ?? currentName,
      initialSummary: detail?.summary ?? '',
    );
    if (form == null || !mounted) return;

    final messenger = ScaffoldMessenger.maybeOf(context);
    final result = await ref
        .read(curationDetailActionsProvider)
        .updateReadListInfo(
          widget.readListId,
          name: form.name,
          summary: form.summary,
        );
    if (!mounted) return;
    switch (result) {
      case ActionSuccess<void>():
        showActionSnackBar(messenger, l10n.readListSaved);
      case ActionCancelled<void>():
        break;
      case ActionFailure<void>(:final failure):
        showFailureSnackBar(messenger, l10n, failure);
    }
  }

  Future<void> _deleteReadList(String currentName) async {
    final confirmed = await confirmReadListDelete(context, currentName);
    if (!confirmed || !mounted) return;

    final l10n = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final result = await ref
        .read(curationDetailActionsProvider)
        .deleteReadList(widget.readListId);
    if (!mounted) return;
    switch (result) {
      case ActionSuccess<void>():
        showActionSnackBar(messenger, l10n.readListSaved);
        if (GoRouter.maybeOf(context)?.canPop() ?? false) context.pop();
      case ActionCancelled<void>():
        break;
      case ActionFailure<void>(:final failure):
        showFailureSnackBar(messenger, l10n, failure);
    }
  }

  Future<bool> _removeBook(
    Book book, {
    required String displayName,
    required ReadList? detail,
    required PageResult<Book>? page,
    bool fromSwipe = false,
  }) async {
    final l10n = AppLocalizations.of(context);
    final actions = ref.read(curationDetailActionsProvider);
    final currentIds = actions.currentReadListBookIds(detail, page);
    final messenger = ScaffoldMessenger.maybeOf(context);

    if (actions.wouldRemovingBookEmptyReadList(currentIds, book.id)) {
      final confirmed = await confirmDestructiveCuration(
        context,
        title: l10n.readListRemoveLastTitle,
        body: l10n.readListRemoveLastBody(displayName),
        confirmLabel: l10n.delete,
        dialogKey: const Key('readlist-remove-last-confirm'),
        okKey: const Key('readlist-remove-last-ok'),
      );
      if (!confirmed || !mounted) return false;
    }

    final result = await actions.removeBookFromReadList(
      readListId: widget.readListId,
      currentIds: currentIds,
      bookId: book.id,
    );
    if (!mounted) return result.isSuccess;
    switch (result) {
      case ActionSuccess<CurationRemovalOutcome>(
        value: CurationContainerDeleted(),
      ):
        showActionSnackBar(messenger, l10n.readListSaved);
        if (GoRouter.maybeOf(context)?.canPop() ?? false) context.pop();
        return true;
      case ActionSuccess<CurationRemovalOutcome>(
        value: CurationMemberRemoved(:final previousIds),
      ):
        if (fromSwipe) setState(() => _hiddenIds.add(book.id));
        messenger?.clearSnackBars();
        messenger?.showSnackBar(
          SnackBar(
            content: Text(l10n.readListRemoved(displayName)),
            action: SnackBarAction(
              label: l10n.undo,
              onPressed: () => unawaited(_restoreBook(previousIds, book.id)),
            ),
          ),
        );
        return true;
      case ActionCancelled<CurationRemovalOutcome>():
        return false;
      case ActionFailure<CurationRemovalOutcome>(:final failure):
        showFailureSnackBar(messenger, l10n, failure);
        return false;
    }
  }

  Future<void> _restoreBook(List<String> previousIds, String restoredId) async {
    final result = await ref
        .read(curationDetailActionsProvider)
        .restoreReadListBooks(widget.readListId, previousIds);
    if (!mounted) return;
    switch (result) {
      case ActionSuccess<void>():
        setState(() => _hiddenIds.remove(restoredId));
      case ActionCancelled<void>():
        break;
      case ActionFailure<void>(:final failure):
        showFailureSnackBar(
          ScaffoldMessenger.maybeOf(context),
          AppLocalizations.of(context),
          failure,
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final provider = readListBooksProvider(widget.readListId);
    final async = ref.watch(provider);
    final detail = ref.watch(readListDetailProvider(widget.readListId)).value;
    final displayName = _displayTitle(l10n, detail);

    return Scaffold(
      body: GlassPageBackground(
        child: CustomScrollView(
          slivers: <Widget>[
            GlassHeaderSliver(
              header: GlassHeader(
                leading: GlassIconButton(
                  icon: Icons.chevron_left,
                  label: MaterialLocalizations.of(context).backButtonTooltip,
                  onPressed: () => context.pop(),
                ),
                title: Text(displayName),
                trailing: GlassMenuButton(
                  key: const Key('readlist-detail-menu'),
                  orb: true,
                  icon: Icons.more_horiz,
                  label: l10n.moreActions,
                  menuChildren: <Widget>[
                    GlassMenuItemButton(
                      key: const Key('readlist-detail-edit'),
                      label: l10n.readListEdit,
                      onPressed: () =>
                          unawaited(_editReadList(detail, displayName)),
                    ),
                    GlassMenuItemButton(
                      key: const Key('readlist-detail-delete'),
                      label: l10n.readListDelete,
                      onPressed: () => unawaited(_deleteReadList(displayName)),
                    ),
                  ],
                ),
              ),
            ),
            ReadListBooksSliver(
              async: async,
              hiddenIds: _hiddenIds,
              onRetry: () => ref.invalidate(provider),
              onLoadMore: () =>
                  unawaited(ref.read(provider.notifier).loadMore()),
              onAfterRead: () => ref.invalidate(provider),
              onRemove: (Book book, {bool fromSwipe = false}) => _removeBook(
                book,
                displayName: displayName,
                detail: detail,
                page: async.value,
                fromSwipe: fromSwipe,
              ),
            ),
            const SliverToBoxAdapter(
              child: SizedBox(height: AppSizes.navBarClearance),
            ),
          ],
        ),
      ),
    );
  }
}
