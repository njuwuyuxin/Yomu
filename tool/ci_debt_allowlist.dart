/// 架构治理棘轮清单（只减不增）：记录存量历史债务以便分阶段清零，
/// 同时从即日起严格阻断任何新增的假拆分、Provider 直连 DB 或 UI 捕获裸异常。
///
/// 每次重构清掉一项后，必须同步删除对应条目；禁止为新代码往这里加白名单。
library;

/// 永久合法的非生成 `part`：受 Dart 语法约束必须同库的 `sealed class` 子类家族。
const Set<String> kSealedPartAllowed = <String>{
  'apps/app/lib/src/data/shelf_failure.dart',
};

/// 存量非生成 `part` 宿主文件（将在阶段 3–4 逐步重构清零）。
const Set<String> kLegacyNonGeneratedPartAllowlist = <String>{
  'apps/app/lib/src/data/cache/http_cache_database.dart',
  'apps/app/lib/src/data/local/external_directory_scanner.dart',
  'apps/app/lib/src/data/progress/progress_database.dart',
  'apps/app/lib/src/providers/local_library_scan_controller.dart',
  'apps/app/lib/src/screens/library_screen.dart',
  'apps/app/lib/src/screens/series_detail_screen.dart',
  'apps/app/lib/src/widgets/reader_paged_view.dart',
  'apps/app/lib/src/widgets/reader_thumbnail_strip.dart',
  'apps/app/lib/src/widgets/shelf_header_bar.dart',
  'packages/komga_api/lib/src/session.dart',
  'packages/yomu_design_system/lib/src/components/glass_menu_button.dart',
  'packages/yomu_design_system/lib/src/components/series_tile.dart',
};

/// 存量 `mixin ... on State / ConsumerState / Notifier` 切块文件（阶段 3 清零）。
const Set<String> kLegacyStateMixinAllowlist = <String>{
  'apps/app/lib/src/providers/local_library_scan_controller_scan.dart',
  'apps/app/lib/src/screens/library_screen_batch.dart',
  'apps/app/lib/src/screens/library_screen_shelf.dart',
  'apps/app/lib/src/screens/series_detail_screen_batch.dart',
  'apps/app/lib/src/widgets/reader_page_turn.dart',
};

/// 存量逻辑单元聚合体量（主文件 + 非生成 part + 同包自我 extension）超限棘轮表：
/// 键为宿主规范化路径，值为当前允许的最大聚合行数（只减不增）。
const Map<String, int> kLegacyLogicalUnitLineCaps = <String, int>{
  'apps/app/lib/src/data/cache/http_cache_database.dart': 620,
  'apps/app/lib/src/data/local/external_directory_scanner.dart': 600,
  'apps/app/lib/src/data/progress/progress_database.dart': 3100,
  'apps/app/lib/src/screens/library_screen.dart': 720,
  'apps/app/lib/src/screens/series_detail_screen.dart': 520,
  'apps/app/lib/src/widgets/reader_paged_view.dart': 1525,
  'apps/app/lib/src/widgets/reader_thumbnail_strip.dart': 515,
  'apps/app/lib/src/widgets/shelf_header_bar.dart': 575,
  'packages/komga_api/lib/src/session.dart': 750,
};

/// 永久放行直接装配 Database / Drift 的组合根（Composition Root）。
const Set<String> kProviderCompositionRootAllowlist = <String>{
  'apps/app/lib/src/providers/cache_providers.dart',
  'apps/app/lib/src/providers/progress_providers.dart',
  'apps/app/lib/src/providers/source_registry_provider.dart',
};

/// 存量 `providers/` 中直接 import `*_database.dart` / `*_dao.dart` / `package:drift/` 的文件
/// （阶段 3–4 逐步收口到 Repository 层，只减不增）。
const Set<String> kLegacyProviderDbAccessAllowlist = <String>{
  'apps/app/lib/src/providers/download_providers.dart',
  'apps/app/lib/src/providers/downloads_controller.dart',
  'apps/app/lib/src/providers/external_roots_providers.dart',
  'apps/app/lib/src/providers/local_folder_tree_provider.dart',
  'apps/app/lib/src/providers/local_import_provider.dart',
  'apps/app/lib/src/providers/local_library_center_provider.dart',
  'apps/app/lib/src/providers/local_library_scan_controller.dart',
  'apps/app/lib/src/providers/local_storage_provider.dart',
  'apps/app/lib/src/providers/reader_toc_providers.dart',
  'apps/app/lib/src/providers/reading_history_provider.dart',
};

/// 永久放行 `providers/` 中因导航/主题需要引用 `material_ui` 的文件。
const Set<String> kProviderMaterialAllowlist = <String>{
  'apps/app/lib/src/providers/router_provider.dart',
  'apps/app/lib/src/providers/settings_provider.dart',
};

/// 存量 `providers/` 中误引 `material_ui` 的文件（已全部清零）。
const Set<String> kLegacyProviderMaterialAllowlist = <String>{};

/// 存量 `screens/` 与 `widgets/` 中捕获底层 `on Exception` / `on FileSystemException` 的文件。
/// 业务编排点（`series_book_row.dart`、`reader_top_bar.dart`）已清零；
/// 剩余多为 Skia 着色器/图片解码底层降级与零星待收口页面。
const Set<String> kLegacyUiRawExceptionAllowlist = <String>{
  'apps/app/lib/src/screens/settings_screen.dart',
  'apps/app/lib/src/widgets/curl_sheets.dart',
  'apps/app/lib/src/widgets/page_curl.dart',
  'apps/app/lib/src/widgets/reader_curl_plan.dart',
  'apps/app/lib/src/widgets/reader_tall_page_tile.dart',
  'apps/app/lib/src/widgets/remote_directory_picker_sheet.dart',
};
