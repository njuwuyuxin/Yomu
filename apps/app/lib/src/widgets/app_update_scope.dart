import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/providers/app_update_provider.dart';
import 'package:yomu/src/providers/router_provider.dart';
import 'package:yomu/src/session/session_controller.dart';
import 'package:yomu/src/widgets/app_update_dialog.dart';

/// 启动后异步静默检查更新并在发现新版本时弹出提示。
///
/// - 当 `selfUpdateEnabledProvider == false`（Google Play 分发版）时完全不做事；
/// - 等待 `sessionProvider` 退出 `SessionLoading` 后再发请求，绝不阻塞冷启动。
class AppUpdateScope extends ConsumerStatefulWidget {
  const AppUpdateScope({required this.child, super.key});

  final Widget child;

  @override
  ConsumerState<AppUpdateScope> createState() => _AppUpdateScopeState();
}

class _AppUpdateScopeState extends ConsumerState<AppUpdateScope> {
  bool _autoCheckScheduled = false;
  bool _dialogOpen = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ref.read(sessionProvider) is! SessionLoading) {
        _scheduleAutoCheck();
      }
    });
  }

  void _scheduleAutoCheck() {
    if (_autoCheckScheduled || !ref.read(selfUpdateEnabledProvider)) return;
    _autoCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        ref.read(appUpdateProvider.notifier).checkForUpdates(manual: false),
      );
    });
  }

  Future<void> _presentUpdateDialog() async {
    if (_dialogOpen || !mounted) return;
    final navContext = ref
        .read(routerProvider)
        .routerDelegate
        .navigatorKey
        .currentContext;
    if (navContext == null || !navContext.mounted) return;
    _dialogOpen = true;
    ref.read(appUpdateProvider.notifier).consumeDialogPrompt();
    try {
      await showAppUpdateDialog(navContext, showSnoozeOption: true);
    } finally {
      _dialogOpen = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(selfUpdateEnabledProvider);
    if (!enabled) return widget.child;

    ref.listen<SessionState>(sessionProvider, (
      SessionState? prev,
      SessionState next,
    ) {
      if (prev is SessionLoading && next is! SessionLoading) {
        _scheduleAutoCheck();
      }
    });

    ref.listen<bool>(
      appUpdateProvider.select((AppUpdateState s) => s.shouldPresentDialog),
      (bool? prev, bool next) {
        if (next && prev != true) {
          unawaited(_presentUpdateDialog());
        }
      },
    );

    return widget.child;
  }
}
