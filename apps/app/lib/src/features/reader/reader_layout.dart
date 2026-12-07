import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/features/reader/reader_page_sequence.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 阅读器"这一屏"的派生状态：分屏、相邻屏、能否翻页、是否读完、页码文案。
///
/// 从 `ReaderScreen` 拆出来的纯计算（只依赖页列表、模式和当前页），
/// 编排层每次 build 现算一份，不持有任何可变状态。
///
/// 两种口径必须分清：
/// - **虚拟页**是翻页与进度条的粒度（宽幅合扫页拆成左右两半后各算一页）；
/// - **物理页**是对外语义（进度落盘、书签、分享、Komga 同步），永远不越界。
class ReaderLayout {
  factory ReaderLayout({
    required List<PageInfo> pages,
    required ReadingMode mode,
    required int page,
    int? groupFrom,
    bool splitWidePages = false,
    bool forceSplitWidePages = false,
    bool rightToLeft = false,
    PageHalf? currentHalf,
    int? mergedWidePageIndex,
  }) {
    final sequence = ReaderPageSequence.build(
      pages: pages,
      mode: mode,
      splitEnabled: splitWidePages,
      forceSplit: forceSplitWidePages,
      rightToLeft: rightToLeft,
      groupFrom: groupFrom,
      mergedPhysicalIndex: mergedWidePageIndex,
    );
    final physicalIndex = (page - 1).clamp(
      0,
      pages.isEmpty ? 0 : pages.length - 1,
    );
    // 当前虚拟页：优先匹配当前半幅；调用方没给半幅时回到该物理页的首个虚拟页。
    final virtualIndex = sequence.map.isEmpty
        ? -1
        : sequence.map.resolveVirtualIndex(
            physicalIndex: physicalIndex,
            preferredHalf: currentHalf,
          );
    final spreadIndex = virtualIndex < 0
        ? -1
        : sequence.screenIndexOf(virtualIndex);
    return ReaderLayout._(
      mode: mode,
      sequence: sequence,
      virtualIndex: virtualIndex,
      spreadIndex: spreadIndex,
      physicalIndex: physicalIndex,
      currentHalf: currentHalf,
      mergedWidePageIndex: mergedWidePageIndex,
    );
  }

  const ReaderLayout._({
    required this.mode,
    required this.sequence,
    required this.virtualIndex,
    required this.spreadIndex,
    required this.physicalIndex,
    required this.currentHalf,
    required this.mergedWidePageIndex,
  });

  final ReadingMode mode;
  final ReaderPageSequence sequence;

  /// 当前虚拟页下标（0 基）；空书为 -1。
  final int virtualIndex;

  /// 当前屏在 [sequence] 里的下标；空书为 -1。
  final int spreadIndex;

  /// 当前物理页下标（0 基）。
  final int physicalIndex;

  /// 调用方偏好的半幅（未指定则按该物理页首个虚拟页）。
  final PageHalf? currentHalf;

  /// 用户临时合页的物理页下标（0 基）。
  final int? mergedWidePageIndex;

  VirtualPageMap get map => sequence.map;

  /// 1 基**物理**页码：进度落盘/书签/分享/同步都用它。
  int get page => physicalIndex + 1;

  /// 物理页总数。
  int get total => sequence.physicalCount;

  /// 虚拟页总数（= 进度条刻度数）。
  int get virtualTotal => sequence.virtualCount;

  /// 1 基**虚拟**页码：顶栏与滑杆显示它，和翻页粒度一致。
  int get virtualPage => virtualIndex < 0 ? 1 : virtualIndex + 1;

  /// 是否处于"宽页被拆开"的阅读形态（决定是否显示合页按钮与半页提示）。
  bool get isWideSplitActive => sequence.hasSplits;

  /// 当前虚拟页的半幅；未拆分时为 [PageHalf.full]。
  PageHalf get currentFrameHalf => sequence.halfAt(virtualIndex);

  /// 当前物理页是否可临时合页查看整幅（被判为宽页即可，含已合页状态）。
  bool get canToggleTempMerge =>
      virtualIndex >= 0 && sequence.isWidePhysicalAt(virtualIndex);

  /// 当前物理页是否正处于"临时合页"状态。
  bool get isTempMerged =>
      mergedWidePageIndex != null && mergedWidePageIndex == physicalIndex;

  /// 双页模式的分屏（元素是 0 基虚拟页下标）；单页/纵向模式返回空，表示"每页各自一屏"。
  ///
  /// 缩略图滑条与跳页面板按屏分组，所以这里统一成同一组接口。
  List<List<int>> get spreads =>
      mode == ReadingMode.doublePage ? sequence.spreads : const <List<int>>[];

  /// 当前屏包含的 0 基虚拟页下标。
  List<int> get spread => screenAt(screenIndex);

  /// 当前屏包含的 0 基**物理**页下标（去重保序，供保存/分享/取边色）。
  List<int> get physicalSpread {
    final seen = <int>{};
    return <int>[
      for (final virtualPage in spread)
        if (seen.add(map.physicalIndexOf(virtualPage)))
          map.physicalIndexOf(virtualPage),
    ];
  }

  int get screenCount => spreads.isEmpty ? virtualTotal : spreads.length;

  List<int> screenAt(int index) {
    if (spreads.isEmpty) return <int>[index];
    return sequence.screenAt(index);
  }

  /// 当前屏在 [screenCount] 里的下标。
  int get screenIndex {
    if (virtualTotal <= 0 || virtualIndex < 0) return 0;
    if (spreads.isEmpty) return virtualIndex;
    return spreadIndex < 0 ? 0 : spreadIndex;
  }

  bool get canGoBack => switch (mode) {
    ReadingMode.paged => virtualIndex > 0,
    ReadingMode.doublePage => spreadIndex > 0,
    ReadingMode.verticalScroll => false,
  };

  bool get canGoForward => switch (mode) {
    ReadingMode.paged => virtualIndex >= 0 && virtualIndex < virtualTotal - 1,
    ReadingMode.doublePage =>
      spreadIndex >= 0 && spreadIndex < spreads.length - 1,
    ReadingMode.verticalScroll => false,
  };

  /// 是否已经读到结尾。
  ///
  /// 双页模式下"最后一屏可能包含倒数两页"，此时当前物理页到不了 `total`，
  /// 只看页码会漏掉读完状态。
  bool get completed {
    if (virtualTotal <= 0 || virtualIndex < 0) return false;
    if (virtualIndex >= virtualTotal - 1) return true;
    return spread.contains(virtualTotal - 1);
  }

  /// 翻到 1 基**物理**页 [targetPhysicalPage] 时，这本书是否已算读完。
  ///
  /// 用于进度落盘时判定 `completed`：双页模式下最后一屏可能包含倒数两页，
  /// 只看"页码 == 总页数"会让系列进度永远差一页；宽幅合扫页拆开后，
  /// 停在最后一张图的右半也算法读完。
  bool isCompletedAt(int targetPhysicalPage) {
    if (virtualTotal <= 0 || virtualIndex < 0) return false;
    if (targetPhysicalPage >= total) return true;
    final virtualIndexes = map.virtualIndexesOf(targetPhysicalPage - 1);
    if (virtualIndexes.isEmpty) return false;
    if (mode != ReadingMode.doublePage || spreads.isEmpty) {
      // 单页模式：停在最后一个虚拟页才算读完。
      return virtualIndex >= virtualTotal - 1;
    }
    final screen = screenIndexOf(virtualIndexes.first);
    return screen >= 0 && spreads[screen].contains(virtualTotal - 1);
  }

  /// 虚拟页所在屏的下标；未找到返回 -1。
  int screenIndexOf(int targetVirtualIndex) {
    if (spreads.isEmpty) return targetVirtualIndex;
    for (var i = 0; i < spreads.length; i++) {
      if (spreads[i].contains(targetVirtualIndex)) return i;
    }
    return -1;
  }

  /// 相邻那一屏的虚拟页下标；到书头/书尾返回 null。
  ///
  /// 翻页动画需要它：拖动时先把相邻那一屏画在下面，翻过去才真正换页。
  List<int>? neighbour(int delta) {
    final index = screenIndex + delta;
    if (index < 0 || index >= screenCount) return null;
    return screenAt(index);
  }

  /// 翻 [delta] 屏之后应当落在的 0 基虚拟页下标；翻不动返回 null。
  ///
  /// 粒度按模式区分：单页模式翻一个虚拟页（宽页拆开后即半页），
  /// 双页模式翻一整屏（一屏 1–2 个虚拟页，和视觉上的"翻一页纸"一致）。
  int? turnVirtualTarget(int delta) {
    if (mode == ReadingMode.verticalScroll || virtualIndex < 0) return null;
    if (mode == ReadingMode.doublePage && spreads.isNotEmpty) {
      final next = spreadIndex + delta;
      if (next < 0 || next >= spreads.length) return null;
      final target = spreads[next].first;
      return target == virtualIndex ? null : target;
    }
    final next = (virtualIndex + delta).clamp(0, virtualTotal - 1);
    return next == virtualIndex ? null : next;
  }

  /// 顶栏页码文案。
  ///
  /// 拆分生效时显示虚拟页码与虚拟总数（`4 / 240`），并附上物理页码上下文，
  /// 避免用户以为书变厚了；双页模式仍是 `3–4 / 12` 的区间写法。
  String pageLabel(AppLocalizations l10n) {
    final current = spread;
    if (current.length > 1) {
      final first = current.first + 1;
      final last = current.last + 1;
      if (virtualTotal != total) {
        return l10n.readerVirtualSpreadOf(first, last, virtualTotal);
      }
      return l10n.readerSpreadOf(first, last, total);
    }
    if (virtualTotal != total) {
      return l10n.readerVirtualPageOf(virtualPage, virtualTotal);
    }
    return l10n.readerPageOf(virtualPage, total);
  }

  /// 底栏的页码：只报"当前在第几页"。
  ///
  /// 总数已经在顶栏的 `3 / 12` 里，底栏再说一遍只会让人误以为页码没跟上。
  String positionLabel(AppLocalizations l10n) {
    final current = spread;
    if (current.length > 1) {
      return l10n.currentSpread(current.first + 1, current.last + 1);
    }
    return l10n.currentPage(virtualPage);
  }

  /// 当前这一屏之后还剩多少**虚拟页**（双页跨页按跨页的最后一页算）。
  ///
  /// 底栏滑杆旁边用它报"还剩多少"——比"第几页"更能回答"还要读多久"。
  int get remaining {
    final current = spread;
    final lastOnScreen = current.isEmpty ? virtualPage : current.last + 1;
    return (virtualTotal - lastOnScreen).clamp(0, virtualTotal);
  }
}
