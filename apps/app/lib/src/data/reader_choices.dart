import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 用户在阅读设置里选的模式。
///
/// 多一个 `auto` 是必要的：系列元数据能表达"条漫/竖向"，但表达不了"双页"。
/// `auto` 让"没选过"的用户跟随服务端元数据，选过的用户才有稳定的个人偏好。
enum ReaderModeChoice { auto, single, double, vertical }

extension ReaderModeChoiceX on ReaderModeChoice {
  /// 解析成**竖屏**下的阅读模式。
  ///
  /// `auto` 跟随系列方向（条漫/竖向 → 纵向，其余单页）；横屏要不要改双页
  /// 不在这里判——那是 [resolveReaderMode] 的「横屏自动双页」规则（UI-P3-3）。
  ReadingMode resolve(ReadingDirection direction) => switch (this) {
    ReaderModeChoice.auto =>
      direction.isScroll ? ReadingMode.verticalScroll : ReadingMode.paged,
    ReaderModeChoice.single => ReadingMode.paged,
    ReaderModeChoice.double => ReadingMode.doublePage,
    ReaderModeChoice.vertical => ReadingMode.verticalScroll,
  };
}

/// 平板上的默认排版（PLT-02）。
///
/// `auto` = 横屏双页、竖屏单页（也就是现有行为）；`single`/`double` 强制一种。
/// **只在平板上生效**：手机上保持"跟随书籍方向 + 横屏自动双页"的老规矩，
/// 否则用户在设置里选过双页，回到手机就再也看不到单页了。
enum TabletLayoutChoice { auto, single, double }

/// 解析本次阅读真正用的模式（纯函数，单测直接钉住）。
///
/// [landscapeAutoDoublePage] 是设置里的「横屏自动双页」（默认开启）：
/// 开启时横屏一律双页（条漫/纵向仍纵向），收回竖屏后回到竖屏本来的模式
/// （竖屏选的是单页就回单页、选的是双页就保持双页）。
///
/// 优先级（从高到低）：
/// 1. 竖屏：用户显式选的阅读模式 → 平板默认排版 → `auto` 跟随书；
/// 2. 横屏且开启「横屏自动双页」：纵向/条漫仍纵向，其余一律双页；
/// 3. 否则与竖屏同一套推导。
ReadingMode resolveReaderMode({
  required ReaderModeChoice mode,
  required TabletLayoutChoice tabletLayout,
  required ReadingDirection direction,
  required bool landscape,
  required bool tablet,
  bool landscapeAutoDoublePage = true,
}) {
  final portrait = _resolvePortraitMode(
    mode: mode,
    tabletLayout: tabletLayout,
    direction: direction,
    tablet: tablet,
  );
  if (!landscape || !landscapeAutoDoublePage) return portrait;
  final isScrollMode =
      portrait == ReadingMode.verticalScroll || direction.isScroll;
  return isScrollMode ? ReadingMode.verticalScroll : ReadingMode.doublePage;
}

/// 竖屏（或不启用横屏自动双页时）的模式推导：显式模式 → 平板排版 → auto。
ReadingMode _resolvePortraitMode({
  required ReaderModeChoice mode,
  required TabletLayoutChoice tabletLayout,
  required ReadingDirection direction,
  required bool tablet,
}) {
  if (mode != ReaderModeChoice.auto) return mode.resolve(direction);
  if (tablet && tabletLayout != TabletLayoutChoice.auto) {
    return tabletLayout == TabletLayoutChoice.double
        ? ReadingMode.doublePage
        : ReadingMode.paged;
  }
  return mode.resolve(direction);
}

/// 适配方式（UI-P1-3）。
enum ReaderFitChoice { contain, cover, fitWidth, fitHeight }

extension ReaderFitChoiceX on ReaderFitChoice {
  FitMode get fit => switch (this) {
    ReaderFitChoice.contain => FitMode.contain,
    ReaderFitChoice.cover => FitMode.cover,
    ReaderFitChoice.fitWidth => FitMode.fitWidth,
    ReaderFitChoice.fitHeight => FitMode.fitHeight,
  };
}

/// 阅读方向（UI-P1-4）。
enum ReaderDirectionChoice { auto, leftToRight, rightToLeft }

extension ReaderDirectionChoiceX on ReaderDirectionChoice {
  /// 解析成"是否右到左"。系列方向未知（`unknown`）时按从左到右。
  bool resolveRightToLeft(ReadingDirection series) => switch (this) {
    ReaderDirectionChoice.auto => series.isRightToLeft,
    ReaderDirectionChoice.leftToRight => false,
    ReaderDirectionChoice.rightToLeft => true,
  };
}

/// 阅读区背景（UI-P1-5）。
enum ReaderBackgroundChoice { black, white, dynamic, immersive }

/// 翻页动画（RDR-05）。
enum ReaderPageTurnChoice { curl, slide, fade, none }

/// 阅读设置的分组（RDR-04）。
enum ReaderSettingsGroup { pages, layout, color, interaction }

/// 按名字解析枚举；不是已知名字（旧版本 / 手工改坏）就回默认值。
T parseReaderEnum<T extends Enum>(Object? raw, List<T> values, T fallback) {
  if (raw is! String) return fallback;
  for (final value in values) {
    if (value.name == raw) return value;
  }
  return fallback;
}
