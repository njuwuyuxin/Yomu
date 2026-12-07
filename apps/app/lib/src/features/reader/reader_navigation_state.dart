import 'package:flutter/services.dart'
    show KeyDownEvent, KeyEvent, LogicalKeyboardKey;
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu/src/features/reader/reader_layout.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 阅读器键盘快捷键的语义动作（纯值类型，便于无 Widget 树单测）。
sealed class ReaderKeyAction {
  const ReaderKeyAction();
}

final class ReaderTurnAction extends ReaderKeyAction {
  const ReaderTurnAction(this.delta);

  final int delta;
}

final class ReaderExitAction extends ReaderKeyAction {
  const ReaderExitAction();
}

/// 将键盘事件映射为阅读器语义动作（无关按键返回 null）。
ReaderKeyAction? resolveReaderKeyAction(
  KeyEvent event, {
  required bool rightToLeft,
}) {
  if (event is! KeyDownEvent) return null;
  final key = event.logicalKey;
  if (key == LogicalKeyboardKey.arrowRight) {
    return ReaderTurnAction(rightToLeft ? -1 : 1);
  }
  if (key == LogicalKeyboardKey.arrowLeft) {
    return ReaderTurnAction(rightToLeft ? 1 : -1);
  }
  if (key == LogicalKeyboardKey.pageDown || key == LogicalKeyboardKey.space) {
    return const ReaderTurnAction(1);
  }
  if (key == LogicalKeyboardKey.pageUp) {
    return const ReaderTurnAction(-1);
  }
  if (key == LogicalKeyboardKey.escape) {
    return const ReaderExitAction();
  }
  return null;
}

/// 翻页指令的执行结果（供外层编排决定更新页码还是切换下一本）。
sealed class ReaderTurnOutcome {
  const ReaderTurnOutcome();
}

final class ReaderTurnNone extends ReaderTurnOutcome {
  const ReaderTurnNone();
}

final class ReaderTurnMoved extends ReaderTurnOutcome {
  const ReaderTurnMoved({required this.page, this.half});

  /// 1 基物理页码（进度落盘口径）。
  final int page;

  /// 落在该物理页的哪一半；非宽页或临时合页为 null。
  final PageHalf? half;
}

final class ReaderTurnOpenNextBook extends ReaderTurnOutcome {
  const ReaderTurnOpenNextBook();
}

/// 阅读器页码、视口形态、方向、虚拟页半幅、临时合页与 Chrome 可见性的内聚状态机（P3-1）。
///
/// 纯状态对象（无 `BuildContext` / `Widget` 依赖），便于直接单元测试翻页、模式推导与键盘映射。
///
/// 位置的唯一表示是「1 基物理页 + 半幅」：物理页决定对外语义（进度、书签、分享），
/// 半幅决定落在该页的第几个虚拟页。宽幅合扫页拆开与否只改变虚拟页数量，
/// 不改变这个表示，因此切换设置、转屏与重进阅读器都能稳定复原位置。
class ReaderNavigationState {
  /// 1 基当前物理页；0 表示尚未主动翻页，此时使用已保存的阅读进度恢复位置。
  int page = 0;

  /// 当前物理页内的半幅；null 表示该物理页只有一条虚拟页（普通页 / 临时合页）。
  PageHalf? pageHalf;

  /// 用户点击「合页查看」后临时合并展示整张宽图的 0 基物理页索引；翻离该页自动清空。
  int? mergedWidePageIndex;

  bool chromeVisible = true;
  bool landscape = false;
  bool tablet = false;
  ReadingDirection direction = ReadingDirection.unknown;
  int jumpToken = 0;
  int jumpPage = 1;

  /// 结合当前横竖屏、设备形态、阅读方向与页几何特征解析实际阅读模式。
  ReadingMode resolveMode({
    required ReaderPrefs prefs,
    required ReaderConfig config,
    List<PageInfo> pages = const <PageInfo>[],
  }) => resolveReaderMode(
    mode: config.mode,
    tabletLayout: prefs.tabletLayout,
    direction: _effectiveDirectionForPages(direction, pages),
    landscape: landscape,
    tablet: tablet,
    landscapeAutoDoublePage: prefs.landscapeAutoDoublePage,
  );

  static ReadingDirection _effectiveDirectionForPages(
    ReadingDirection raw,
    List<PageInfo> pages,
  ) {
    if (raw != ReadingDirection.unknown || pages.isEmpty) return raw;
    final tallStrip = isTallStripBookPages(
      pages.map(
        (PageInfo p) =>
            (width: p.width, height: p.height, fromTallStrip: p.fromTallStrip),
      ),
    );
    return tallStrip ? ReadingDirection.webtoon : raw;
  }

  /// 计算当前有效 1 基**物理**页码。
  int resolvePage({required int total, required int? resumedPage}) {
    if (total <= 0) return 1;
    if (page > 0) return page.clamp(1, total);
    return (resumedPage ?? 1).clamp(1, total);
  }

  /// 基于当前导航状态构造这一屏的 [ReaderLayout]。
  ///
  /// 允许显式传入 [direction] / [landscape] / [tablet] 以便 `build()` 保持纯读取，
  /// 不在渲染阶段修改状态字段（P3）。
  ReaderLayout buildLayout({
    required List<PageInfo> pages,
    required TabletLayoutChoice tabletLayout,
    required ReaderConfig config,
    required int? resumedPage,
    required int? groupFrom,
    bool landscapeAutoDoublePage = true,
    ReadingDirection? direction,
    bool? landscape,
    bool? tablet,
  }) {
    final effectiveDirection = _effectiveDirectionForPages(
      direction ?? this.direction,
      pages,
    );
    final effectiveLandscape = landscape ?? this.landscape;
    final effectiveTablet = tablet ?? this.tablet;
    final mode = resolveReaderMode(
      mode: config.mode,
      tabletLayout: tabletLayout,
      direction: effectiveDirection,
      landscape: effectiveLandscape,
      tablet: effectiveTablet,
      landscapeAutoDoublePage: landscapeAutoDoublePage,
    );
    return ReaderLayout(
      pages: pages,
      mode: mode,
      page: resolvePage(total: pages.length, resumedPage: resumedPage),
      groupFrom: groupFrom,
      splitWidePages: config.splitWidePages.isActive(
        mode: mode,
        landscape: effectiveLandscape,
      ),
      forceSplitWidePages: config.splitWidePages.forceAll,
      rightToLeft: config.direction.resolveRightToLeft(effectiveDirection),
      currentHalf: pageHalf,
      mergedWidePageIndex: mergedWidePageIndex,
    );
  }

  /// 将键盘事件按当前阅读方向映射为语义动作。
  ReaderKeyAction? resolveKeyEvent(KeyEvent event, ReaderConfig config) =>
      resolveReaderKeyAction(
        event,
        rightToLeft: config.direction.resolveRightToLeft(direction),
      );

  /// 切换当前物理页码与半幅；返回是否真正发生变化。
  ///
  /// 离开原物理页时自动清空临时合页状态，翻回来是正常切分视图。
  bool setPage(int nextPage, {PageHalf? half}) {
    if (nextPage == page && half == pageHalf) return false;
    if (nextPage != page) mergedWidePageIndex = null;
    page = nextPage;
    pageHalf = half;
    return true;
  }

  /// 跳到指定 1 基物理页（目录章节 / 书签 / 恢复进度都走这里），落在该页首个虚拟页。
  int jumpTo(int targetPage, int total) {
    final target = targetPage.clamp(1, total);
    page = target;
    pageHalf = null;
    mergedWidePageIndex = null;
    jumpPage = target;
    jumpToken++;
    return target;
  }

  /// 跳到指定 0 基虚拟页（滑杆 / 缩略图 / 页码跳转都走这里）。
  ///
  /// 同步递增纵向滚动用的 [jumpToken]；返回落点对应的 1 基物理页码。
  int jumpToVirtual(int virtualIndex, ReaderLayout layout) {
    if (layout.sequence.isEmpty) return page;
    final index = virtualIndex.clamp(0, layout.virtualTotal - 1);
    final targetPage = layout.sequence.physicalPageAt(index);
    page = targetPage;
    final half = layout.sequence.halfAt(index);
    pageHalf = half.isSplit ? half : null;
    mergedWidePageIndex = null;
    jumpPage = targetPage;
    jumpToken++;
    return targetPage;
  }

  /// 切换指定物理页（0 基）的临时合页状态。
  void toggleTempMerge(int pageIndex) {
    mergedWidePageIndex = mergedWidePageIndex == pageIndex ? null : pageIndex;
    pageHalf = null;
  }

  /// 切换上下工具栏显示/隐藏。
  void toggleChrome() {
    chromeVisible = !chromeVisible;
  }

  /// 计算单页/双页/宽幅切分模式下翻页 [delta] 后的结果并就地更新导航状态。
  ///
  /// 翻页粒度恒为**一个虚拟页**：普通页即一整页，宽幅合扫页拆开后是半页。
  ReaderTurnOutcome handlePagedTurn({
    required ReaderLayout layout,
    required int delta,
    required bool hasNextBook,
  }) {
    final target = layout.turnVirtualTarget(delta);
    if (target != null) {
      final targetPage = layout.sequence.physicalPageAt(target);
      final half = layout.sequence.halfAt(target);
      final resolvedHalf = half.isSplit ? half : null;
      final changed = setPage(targetPage, half: resolvedHalf);
      return changed
          ? ReaderTurnMoved(page: targetPage, half: resolvedHalf)
          : const ReaderTurnNone();
    }
    return delta > 0 && hasNextBook
        ? const ReaderTurnOpenNextBook()
        : const ReaderTurnNone();
  }
}
