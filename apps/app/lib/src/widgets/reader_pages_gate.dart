import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu/src/providers/active_source_provider.dart';
import 'package:yomu/src/providers/archive_password_provider.dart';
import 'package:yomu/src/providers/library_providers.dart';
import 'package:yomu/src/providers/reader_providers.dart';
import 'package:yomu/src/providers/source_scoped_providers.dart';
import 'package:yomu/src/widgets/archive_password_dialog.dart';
import 'package:yomu/src/widgets/reader_auto_unlock_bubble.dart';
import 'package:yomu/src/widgets/reader_chrome.dart';
import 'package:yomu/src/widgets/reader_palette.dart';
import 'package:yomu_domain/yomu_domain.dart';

/// 弹出加密漫画密码输入框并先校验密码：
/// - 校验失败时重弹并显示「密码错误，请重试」，**绝不**将错误密码写入单书存储或常用词典；
/// - 校验通过后持久化密码、刷新页表/封面并返回 `true`，用户取消或失败返回 `false`。
Future<bool> unlockEncryptedReaderBook({
  required BuildContext context,
  required WidgetRef ref,
  required ReaderBookQuery bookQuery,
  required String bookName,
}) async {
  final unlock = ref.read(unlockEncryptedBookProvider);
  var wrongAttempt = false;
  while (context.mounted) {
    final submission = await showArchivePasswordDialog(
      context,
      fileName: bookName,
      wrongAttempt: wrongAttempt,
    );
    if (submission == null || submission.password.isEmpty) return false;

    try {
      final ok = await unlock(
        sourceKey: bookQuery.sourceKey,
        bookId: bookQuery.bookId,
        password: submission.password,
        saveToDictionary: submission.saveToDictionary,
      );
      if (!ok) {
        wrongAttempt = true;
        continue;
      }
    } on ShelfFailure {
      ref.invalidate(readerPagesProvider(bookQuery));
      return false;
    }

    ref
      ..invalidate(readerPagesProvider(bookQuery))
      ..invalidate(readerBookProvider(bookQuery))
      ..invalidate(
        bookCoverProvider((
          sourceKey: bookQuery.sourceKey,
          id: bookQuery.bookId,
        )),
      );
    if (submission.saveToDictionary) {
      ref.invalidate(commonPasswordsProvider);
    }
    final caps = ref.read(
      sourceCapabilitiesForItemProvider((
        scopedSourceKey: bookQuery.sourceKey,
        entitySourceKey: ref.read(activeSourceProvider).sourceKey,
      )),
    );
    if (caps.canMutateCatalog) {
      ref.invalidate(seriesBooksProvider);
    }
    return true;
  }
  return false;
}

/// 页列表的三种"还不能读"：加载中 / 失败 / 空书。都过了才调用 [builder]。
///
/// 首次遇到 [EncryptedArchiveFailure] 且提供 [onUnlock] 时自动弹出一次密码输入框；
/// 若未触发手动解锁而直接进入正文且该书为自动解锁加密漫画，则在底部轻提示「已智能解锁加密漫画」。
class ReaderPagesGate extends StatefulWidget {
  const ReaderPagesGate({
    required this.pages,
    required this.palette,
    required this.onRetry,
    required this.builder,
    this.onUnlock,
    this.autoUnlockBookQuery,
    this.chromeVisible = true,
    super.key,
  });

  final AsyncValue<List<PageInfo>> pages;
  final ReaderPalette palette;
  final VoidCallback onRetry;
  final Future<bool> Function()? onUnlock;
  final ReaderBookQuery? autoUnlockBookQuery;
  final bool chromeVisible;
  final Widget Function(List<PageInfo> pages) builder;

  @override
  State<ReaderPagesGate> createState() => _ReaderPagesGateState();
}

class _ReaderPagesGateState extends State<ReaderPagesGate> {
  bool _autoPrompted = false;
  bool _unlockInFlight = false;
  bool _manuallyUnlocked = false;

  void _maybeAutoPrompt(Object? error) {
    if (error is! EncryptedArchiveFailure) {
      if (error == null) _autoPrompted = false;
      return;
    }
    if (_autoPrompted || _unlockInFlight || widget.onUnlock == null) return;
    _autoPrompted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_runUnlock());
    });
  }

  Future<void> _runUnlock() async {
    final onUnlock = widget.onUnlock;
    if (_unlockInFlight || onUnlock == null) return;
    _unlockInFlight = true;
    try {
      final unlocked = await onUnlock();
      if (unlocked && mounted) {
        setState(() => _manuallyUnlocked = true);
      }
    } finally {
      _unlockInFlight = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.pages.error;
    final value = widget.pages.value;
    _maybeAutoPrompt(error);
    if (error != null) {
      return ReaderFailure(
        failure: error,
        palette: widget.palette,
        onRetry: widget.onRetry,
        onUnlock: widget.onUnlock == null
            ? null
            : () => unawaited(_runUnlock()),
      );
    }
    if (value == null) {
      return Scaffold(
        backgroundColor: widget.palette.background,
        body: Center(
          child: CircularProgressIndicator(
            color: widget.palette.onBackgroundMuted,
          ),
        ),
      );
    }
    if (value.isEmpty) {
      return ReaderFailure(
        failure: const ProtocolFailure(),
        palette: widget.palette,
        title: AppLocalizations.of(context).readerNoPages,
        onRetry: widget.onRetry,
      );
    }
    final content = widget.builder(value);
    final query = widget.autoUnlockBookQuery;
    if (query == null || _manuallyUnlocked) return content;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        content,
        ReaderAutoUnlockBubble(
          bookQuery: query,
          palette: widget.palette,
          chromeVisible: widget.chromeVisible,
        ),
      ],
    );
  }
}
