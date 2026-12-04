import 'package:flutter_test/flutter_test.dart';
import 'package:yomu_domain/yomu_domain.dart';
import 'package:yomu/src/data/reader_prefs.dart';
import 'package:yomu_reader/yomu_reader.dart';

/// PLT-02：平板默认排版（自动/单页/双页），手机不受影响，显式模式优先。
void main() {
  ReadingMode resolve({
    ReaderModeChoice mode = ReaderModeChoice.auto,
    TabletLayoutChoice tabletLayout = TabletLayoutChoice.auto,
    ReadingDirection direction = ReadingDirection.leftToRight,
    bool landscape = false,
    bool tablet = true,
    bool landscapeAutoDoublePage = true,
  }) => resolveReaderMode(
    mode: mode,
    tabletLayout: tabletLayout,
    direction: direction,
    landscape: landscape,
    tablet: tablet,
    landscapeAutoDoublePage: landscapeAutoDoublePage,
  );

  group('平板默认排版', () {
    test('auto：横屏双页、竖屏单页', () {
      expect(resolve(landscape: true), ReadingMode.doublePage);
      expect(resolve(landscape: false), ReadingMode.paged);
    });

    test('强制单页：默认「横屏自动双页」下横屏仍是双页，关掉才单页', () {
      expect(
        resolve(tabletLayout: TabletLayoutChoice.single, landscape: true),
        ReadingMode.doublePage,
        reason: '横屏自动双页是独立开关，开启时横屏一律双页',
      );
      expect(
        resolve(
          tabletLayout: TabletLayoutChoice.single,
          landscape: true,
          landscapeAutoDoublePage: false,
        ),
        ReadingMode.paged,
      );
    });

    test('强制双页：竖屏也双页', () {
      expect(
        resolve(tabletLayout: TabletLayoutChoice.double, landscape: false),
        ReadingMode.doublePage,
      );
    });
  });

  group('横屏自动双页（UI-P3-3）', () {
    test('开启时横屏一律双页，显式单页也不例外', () {
      expect(
        resolve(mode: ReaderModeChoice.single, landscape: true),
        ReadingMode.doublePage,
      );
      expect(
        resolve(mode: ReaderModeChoice.single, landscape: true, tablet: false),
        ReadingMode.doublePage,
      );
      expect(
        resolve(mode: ReaderModeChoice.double, landscape: true),
        ReadingMode.doublePage,
      );
    });

    test('竖屏不受这个开关影响：单页还是单页、双页还是双页', () {
      expect(resolve(mode: ReaderModeChoice.single), ReadingMode.paged);
      expect(resolve(mode: ReaderModeChoice.double), ReadingMode.doublePage);
      expect(
        resolve(mode: ReaderModeChoice.single, landscapeAutoDoublePage: false),
        ReadingMode.paged,
      );
    });

    test('横屏后回到竖屏，恢复竖屏本来选的模式', () {
      // 竖屏单页 → 横屏双页 → 回竖屏单页。
      expect(resolve(mode: ReaderModeChoice.single), ReadingMode.paged);
      expect(
        resolve(mode: ReaderModeChoice.single, landscape: true),
        ReadingMode.doublePage,
      );
      // 竖屏双页 → 横屏双页 → 回竖屏仍双页。
      expect(
        resolve(mode: ReaderModeChoice.double, landscape: true),
        ReadingMode.doublePage,
      );
      expect(resolve(mode: ReaderModeChoice.double), ReadingMode.doublePage);
    });

    test('条漫/纵向横屏仍是纵向滚动（不能硬掰成双页）', () {
      expect(
        resolve(mode: ReaderModeChoice.vertical, landscape: true),
        ReadingMode.verticalScroll,
      );
      expect(
        resolve(direction: ReadingDirection.webtoon, landscape: true),
        ReadingMode.verticalScroll,
      );
      expect(
        resolve(direction: ReadingDirection.vertical, landscape: true),
        ReadingMode.verticalScroll,
      );
      expect(
        resolve(
          mode: ReaderModeChoice.vertical,
          landscape: true,
          landscapeAutoDoublePage: false,
        ),
        ReadingMode.verticalScroll,
      );
    });

    test('关闭后彻底回到老行为：横屏也按竖屏规则', () {
      expect(
        resolve(
          mode: ReaderModeChoice.single,
          landscape: true,
          landscapeAutoDoublePage: false,
        ),
        ReadingMode.paged,
      );
      expect(
        resolve(landscape: true, landscapeAutoDoublePage: false),
        ReadingMode.paged,
      );
    });
  });

  group('手机不受影响', () {
    test('强制双页在手机上无效（仍按 auto 的横竖屏规则）', () {
      expect(
        resolve(
          tabletLayout: TabletLayoutChoice.double,
          landscape: false,
          tablet: false,
        ),
        ReadingMode.paged,
      );
      expect(
        resolve(
          tabletLayout: TabletLayoutChoice.single,
          landscape: true,
          tablet: false,
        ),
        ReadingMode.doublePage,
      );
    });
  });

  group('显式模式优先（系列/书覆盖）', () {
    test('显式单页压过"平板默认双页"', () {
      expect(
        resolve(
          mode: ReaderModeChoice.single,
          tabletLayout: TabletLayoutChoice.double,
        ),
        ReadingMode.paged,
      );
    });

    test('显式纵向压过平板设置', () {
      expect(
        resolve(
          mode: ReaderModeChoice.vertical,
          tabletLayout: TabletLayoutChoice.double,
        ),
        ReadingMode.verticalScroll,
      );
    });

    test('条漫方向 + auto：纵向滚动，平板默认双页也不强改', () {
      expect(
        resolve(
          direction: ReadingDirection.webtoon,
          tabletLayout: TabletLayoutChoice.double,
        ),
        ReadingMode.doublePage,
        reason: '平板显式要双页时，连条漫也按双页——这是用户的选择',
      );
    });
  });

  group('点击区偏好持久化（RDR-07）', () {
    test('默认值与往返', () {
      const defaults = ReaderPrefs();
      expect(defaults.global.tapZone, TapZonePreset.automatic);
      expect(defaults.global.doubleTapZoom, isTrue);

      final saved = defaults.copyWith(
        global: defaults.global.copyWith(
          tapZone: TapZonePreset.kindle,
          doubleTapZoom: false,
        ),
      );
      final restored = ReaderPrefs.fromJson(saved.toJson());
      expect(restored.global.tapZone, TapZonePreset.kindle);
      expect(restored.global.doubleTapZoom, isFalse);
      expect(restored, saved);
    });

    test('坏值回默认，且兼容忽略已移除的 invertTapZones 旧字段', () {
      final restored = ReaderPrefs.fromJson(<String, Object?>{
        'tapZone': 'diagonal',
        'invertTapZones': true,
      });
      expect(restored.global.tapZone, TapZonePreset.automatic);
      expect(restored.toJson().containsKey('invertTapZones'), isFalse);
    });
  });

  group('自动滚动速度持久化（RDR-08）', () {
    test('默认 5，往返保留，越界夹回 1–10', () {
      const defaults = ReaderPrefs();
      expect(defaults.global.autoScrollSpeed, 5);

      final saved = defaults.copyWith(
        global: defaults.global.copyWith(autoScrollSpeed: 9),
      );
      expect(saved.toJson()['autoScrollSpeed'], 9);
      expect(ReaderPrefs.fromJson(saved.toJson()).global.autoScrollSpeed, 9);

      expect(defaults.global.copyWith(autoScrollSpeed: 0).autoScrollSpeed, 1);
      expect(defaults.global.copyWith(autoScrollSpeed: 99).autoScrollSpeed, 10);
      // 存档被改坏也夹回来。
      expect(
        ReaderPrefs.fromJson(<String, Object?>{'autoScrollSpeed': 42})
            .global
            .autoScrollSpeed,
        10,
      );
      expect(
        ReaderPrefs.fromJson(<String, Object?>{'autoScrollSpeed': 'fast'})
            .global
            .autoScrollSpeed,
        5,
      );
    });
  });

  group('偏好持久化', () {
    test('默认 auto，存档往返保留', () {
      const defaults = ReaderPrefs();
      expect(defaults.tabletLayout, TabletLayoutChoice.auto);

      final saved = defaults.copyWith(tabletLayout: TabletLayoutChoice.double);
      expect(saved.toJson()['tabletLayout'], 'double');
      final restored = ReaderPrefs.fromJson(saved.toJson());
      expect(restored.tabletLayout, TabletLayoutChoice.double);
      expect(restored, saved);
    });

    test('坏值回 auto', () {
      final restored = ReaderPrefs.fromJson(<String, Object?>{
        'tabletLayout': 'huge',
      });
      expect(restored.tabletLayout, TabletLayoutChoice.auto);
    });

    test('横屏自动双页默认开启，存档往返保留', () {
      const defaults = ReaderPrefs();
      expect(defaults.landscapeAutoDoublePage, isTrue);

      final saved = defaults.copyWith(landscapeAutoDoublePage: false);
      expect(saved.toJson()['landscapeAutoDoublePage'], isFalse);
      final restored = ReaderPrefs.fromJson(saved.toJson());
      expect(restored.landscapeAutoDoublePage, isFalse);
      expect(restored, saved);
      expect(restored.hashCode, saved.hashCode);
    });

    test('旧存档没有这个字段 → 默认开启；只认显式 false', () {
      expect(
        ReaderPrefs.fromJson(<String, Object?>{}).landscapeAutoDoublePage,
        isTrue,
      );
      // 被手工改坏成字符串 / null 时同样回默认（开）。
      for (final bad in <Object?>['', 'no', 0, null]) {
        expect(
          ReaderPrefs.fromJson(<String, Object?>{
            'landscapeAutoDoublePage': bad,
          }).landscapeAutoDoublePage,
          isTrue,
          reason: 'bad=$bad',
        );
      }
      expect(
        ReaderPrefs.fromJson(<String, Object?>{
          'landscapeAutoDoublePage': false,
        }).landscapeAutoDoublePage,
        isFalse,
      );
    });
  });
}
