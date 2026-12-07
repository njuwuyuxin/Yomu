import 'package:yomu/l10n/app_localizations.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// 阅读模式的界面文案（数据层只保留枚举，文案全在 ARB）。
String readerModeLabel(AppLocalizations l10n, ReaderModeChoice choice) =>
    switch (choice) {
      ReaderModeChoice.auto => l10n.readerModeAuto,
      ReaderModeChoice.single => l10n.readerModeSingle,
      ReaderModeChoice.double => l10n.readerModeDouble,
      ReaderModeChoice.vertical => l10n.readerModeVertical,
    };

String readerModeHint(AppLocalizations l10n, ReaderModeChoice choice) =>
    switch (choice) {
      ReaderModeChoice.auto => l10n.readerModeAutoHint,
      ReaderModeChoice.single => l10n.readerModeSingleHint,
      ReaderModeChoice.double => l10n.readerModeDoubleHint,
      ReaderModeChoice.vertical => l10n.readerModeVerticalHint,
    };

/// 宽幅合扫页切分的界面文案。
///
/// 开启后的说明会追加一句"切分后页数变多、保存的进度仍按文件页数"：
/// 这是用户唯一会困惑的点（顶栏从 `3 / 200` 变成 `4 / 240`）。
String readerSplitWideLabel(AppLocalizations l10n, WidePageSplitMode mode) =>
    switch (mode) {
      WidePageSplitMode.off => l10n.readerSplitWideOff,
      WidePageSplitMode.autoPortrait => l10n.readerSplitWideAuto,
      WidePageSplitMode.always => l10n.readerSplitWideAlways,
      WidePageSplitMode.force => l10n.readerSplitWideForce,
    };

String readerSplitWideHint(AppLocalizations l10n, WidePageSplitMode mode) =>
    switch (mode) {
      WidePageSplitMode.off => l10n.readerSplitWideOffHint,
      WidePageSplitMode.autoPortrait =>
        '${l10n.readerSplitWideAutoHint} ${l10n.readerSplitWideSheetHint}',
      WidePageSplitMode.always =>
        '${l10n.readerSplitWideAlwaysHint} ${l10n.readerSplitWideSheetHint}',
      WidePageSplitMode.force =>
        '${l10n.readerSplitWideForceHint} ${l10n.readerSplitWideSheetHint}',
    };

/// 画面增强滤镜预设的界面文案（LMB-03）。
String readerFilterPresetLabel(
  AppLocalizations l10n,
  ReaderImageFilterPreset preset,
) => switch (preset) {
  ReaderImageFilterPreset.none => l10n.readerFilterNone,
  ReaderImageFilterPreset.einkCrisp => l10n.readerFilterEinkCrisp,
  ReaderImageFilterPreset.vintageDeYellow => l10n.readerFilterVintage,
  ReaderImageFilterPreset.grayscale => l10n.readerFilterGrayscale,
  ReaderImageFilterPreset.custom => l10n.readerFilterCustom,
};

String readerFilterPresetHint(
  AppLocalizations l10n,
  ReaderImageFilterPreset preset,
) => switch (preset) {
  ReaderImageFilterPreset.none => l10n.readerFilterNoneHint,
  ReaderImageFilterPreset.einkCrisp => l10n.readerFilterEinkCrispHint,
  ReaderImageFilterPreset.vintageDeYellow => l10n.readerFilterVintageHint,
  ReaderImageFilterPreset.grayscale => l10n.readerFilterGrayscaleHint,
  ReaderImageFilterPreset.custom => l10n.readerFilterCustomHint,
};
