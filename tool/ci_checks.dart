import 'dart:io';

import 'ci_dart_scanner.dart';
import 'ci_debt_allowlist.dart';

/// 单文件硬上限：允许高内聚模块自然生长，避免 350 行一刀切逼出无意义切文件。
const int kMaxFileLines = 500;

/// 单类型（class / mixin / enum / extension / extension type）硬上限。
const int kMaxClassLines = 350;

/// 单逻辑单元（主文件 + 非生成 part + 同包针对宿主的自我 extension）聚合硬上限。
/// 堵死用 `part` / `extension on X` 规避规模检查的通道。
const int kMaxLogicalUnitLines = 450;

/// 存量逻辑单元棘轮上限允许的最大富余行数；超过该值时强制收紧，防止历史债务偷偷反弹。
const int kMaxLogicalUnitRatchetSlack = 10;

const List<String> _productionRoots = <String>[
  'packages/yomu_domain/lib',
  'packages/yomu_reader/lib',
  'packages/yomu_sync/lib',
  'packages/yomu_local_archive/lib',
  'packages/komga_api/lib',
  'packages/yomu_platform/lib',
  'packages/yomu_design_system/lib',
  'apps/app/lib',
];

const Set<String> _forbiddenStateMixinTargets = <String>{
  'State',
  'ConsumerState',
  'Notifier',
  'AutoDisposeNotifier',
  'AsyncNotifier',
  'AutoDisposeAsyncNotifier',
};

/// 分层与代码规范规则（ADR-0001 + ARC-12 + P2-5 + 逻辑拆分治理门禁）：
/// - 纯逻辑包不得 import / export Flutter、HTTP、数据库、路由；
/// - UI 层（screens/widgets）不得 import / export `komga_api` 与数据库/DAO，不得捕获底层裸异常；
/// - Provider 层不得直连 `*_database.dart` / `*_dao.dart` / `package:drift/`（装配根除外），不得引入 UI 控件库；
/// - 禁止新增非生成 `part`（`sealed class` 子类家族除外）与 `mixin on State/ConsumerState/Notifier`；
/// - 逻辑单元聚合体量（主文件 + 非生成 part + 同包自我 extension）受 `kMaxLogicalUnitLines` 约束；
/// - 禁止裸 `catch (_)`、静默空 `on Object` / `.catchError`、`local:` 前缀泄漏。
Future<int> layerCheck() async {
  final violations = <String>[];

  violations.addAll(_checkPackageLayerDirectives());
  violations.addAll(_checkUiLayerRules());
  violations.addAll(_checkProviderLayerRules());

  for (final root in _productionRoots) {
    violations.addAll(_scanRootStructureAndHygiene(root));
    violations.addAll(_scanDirectDebugPrint(root));
  }

  violations.addAll(_scanLocalPrefixLeak('apps/app/lib/src'));
  violations.addAll(_scanSilentObjectCatch('apps/app/lib/src'));

  if (violations.isEmpty) {
    stdout.writeln(
      '分层与逻辑拆分规范通过（含单文件 ≤$kMaxFileLines / 单类型 ≤$kMaxClassLines / '
      '逻辑单元 ≤$kMaxLogicalUnitLines / 棘轮松弛 ≤$kMaxLogicalUnitRatchetSlack / '
      '非生成 part 与 State mixin 禁令 / Provider 边界 / UI 零裸异常捕获 / '
      'UI 零硬编码中文与设计魔法数 / 零裸 catch / 零 local: 泄漏 / '
      '全仓统一 AppLogger 日志入口）',
    );
    return 0;
  }
  for (final v in violations) {
    stderr.writeln('VIOLATION: $v');
  }
  return 1;
}

/// 黄金图里不得读系统时钟。
Future<int> goldenDeterminismCheck() async {
  const reason = '黄金图会随运行日期/时区漂移；把"今天"注入进页面，测试里传固定值';
  final violations = _scanCode('apps/app/test/golden', <String>[
    'DateTime.now(',
  ], reason: reason);

  if (violations.isEmpty) {
    stdout.writeln('黄金图确定性检查通过');
    return 0;
  }
  for (final v in violations) {
    stderr.writeln('VIOLATION: $v');
  }
  return 1;
}

List<String> _checkPackageLayerDirectives() {
  final violations = <String>[];
  const pureForbidden = <String>[
    'package:flutter/',
    'package:dio/',
    'package:drift/',
    'package:go_router/',
  ];
  for (final pkg in const <String>[
    'packages/yomu_domain',
    'packages/yomu_reader',
    'packages/yomu_sync',
    'packages/yomu_local_archive',
  ]) {
    violations.addAll(
      _scanDirectives(pkg, pureForbidden, reason: '纯逻辑包不得依赖或转出 UI / 网络 / 数据库'),
    );
  }
  return violations;
}

List<String> _checkUiLayerRules() {
  final violations = <String>[];
  for (final dir in const <String>[
    'apps/app/lib/src/screens',
    'apps/app/lib/src/widgets',
  ]) {
    violations.addAll(
      _scanDirectives(dir, const <String>[
        'package:komga_api/',
      ], reason: 'UI 不得直接访问或转出 API 层'),
    );
    violations.addAll(
      _scanDirectives(
        dir,
        const <String>[
          'package:drift/',
          'package:yomu/src/data/cache/',
          'package:yomu/src/data/progress/',
          'package:yomu/src/data/local/',
          'package:yomu/src/data/remote_mount/',
        ],
        allowed: const <String>[
          // 仅放行不含数据库/DAO/IO 副作用的纯视图模型文件；严禁放行 *_tables.dart / *_dao.dart / *_database.dart / *_repository.dart / remote_mount 传输与存储层。
          'package:yomu/src/data/local/mounted_root_summary.dart',
        ],
        reason: 'UI 不得直接依赖或转出 Drift、缓存/进度/本地编目/网盘挂载数据层或 DAO，请经由 Provider 暴露纯领域/视图模型',
      ),
    );
    violations.addAll(
      _scanCode(dir, const <String>[
        'BackdropFilter(',
        'HapticFeedback.',
      ], reason: '用 FrostedSurface / AppHaptics，保证墨水屏退化与设置开关生效'),
    );
    violations.addAll(_scanUiRawExceptionCatch(dir));
    violations.addAll(_scanUiSourceTypeLeak(dir));
    violations.addAll(_scanUiHardcodedCjk(dir));
    violations.addAll(_scanUiMagicNumbers(dir));
  }
  return violations;
}

const Set<String> _providerExportableRemoteMountFiles = <String>{
  // 仅放行纯配置值对象（无安全存储/网络/磁盘 IO），禁止转出凭据存储、缓存、传输或离线保存器。
  'package:yomu/src/data/remote_mount/remote_mount_config.dart',
};

/// 检查单个 Provider 文件的 import/export 指令边界（供门禁与单测共用）。
List<String> scanProviderDirectiveViolations(String source, String norm) {
  final violations = <String>[];
  final directives = scanDartDirectives(source);

  final dbAllowed =
      kProviderCompositionRootAllowlist.contains(norm) ||
      kLegacyProviderDbAccessAllowlist.contains(norm);
  final materialAllowed =
      kProviderMaterialAllowlist.contains(norm) ||
      kLegacyProviderMaterialAllowlist.contains(norm);

  for (final d in directives) {
    if (d.keyword == 'part') continue;
    final isDbOrDao =
        d.uri.contains('package:drift/') ||
        d.uri.endsWith('_database.dart') ||
        d.uri.endsWith('_dao.dart');
    if (isDbOrDao && (d.keyword == 'export' || !dbAllowed)) {
      final detail = d.keyword == 'export'
          ? '（即使是组合根也禁止通过 export 将数据库/DAO/Drift 泄漏给上层）'
          : '（请通过 Repository 访问数据，不要绕过仓储层直连数据库/DAO）';
      violations.add(
        '$norm:${d.line} 禁止 Provider ${d.keyword} ${d.uri}$detail',
      );
    }

    if (d.keyword == 'export') {
      if (d.uri.contains('package:yomu/src/data/cache/')) {
        violations.add(
          '$norm:${d.line} 禁止 Provider export ${d.uri}（不要把缓存数据层转出给 UI）',
        );
      }
      if (d.uri.contains('package:yomu/src/data/remote_mount/') &&
          !_providerExportableRemoteMountFiles.contains(d.uri)) {
        violations.add(
          '$norm:${d.line} 禁止 Provider export ${d.uri}'
          '（禁止把网盘凭据存储/缓存/传输层转出给 UI，仅允许按需暴露纯配置值对象）',
        );
      }
    }

    final isUiOrL10n =
        d.uri.contains('package:material_ui/') ||
        d.uri.contains('package:flutter/material.dart') ||
        d.uri.contains('package:flutter/widgets.dart') ||
        d.uri.contains('package:flutter/cupertino.dart') ||
        d.uri.endsWith('app_localizations.dart');
    if (isUiOrL10n && !materialAllowed) {
      violations.add(
        '$norm:${d.line} 禁止 Provider ${d.keyword} ${d.uri}'
        '（对话框、UI 组件与本地化文案请放在 screens/ 或 widgets/，不要混入 providers/）',
      );
    }
  }
  return violations;
}

List<String> _checkProviderLayerRules() {
  const dir = 'apps/app/lib/src/providers';
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];

  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (_isGeneratedDart(entity.path)) continue;
    final norm = _normPath(entity.path);
    violations.addAll(
      scanProviderDirectiveViolations(entity.readAsStringSync(), norm),
    );
  }
  return violations;
}

final RegExp _uiRawExceptionPattern = RegExp(
  r'\bon\s+(Object|FileSystemException|Exception|SqliteException|DriftWrappedException|PlatformException|MissingPluginException|IOException)\b',
);

final RegExp _extensionDeclarationOnPattern = RegExp(
  r'\bextension\b[^\{]*\bon\s+',
);

/// 检查单个 UI 文件源码是否包含禁止的裸异常/宽泛捕获（供门禁与单测共用）。
List<String> scanUiRawExceptionSource(String source, String normPath) {
  final violations = <String>[];
  final stripped = stripDartCommentsAndStrings(source);
  final lines = stripped.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    if (_extensionDeclarationOnPattern.hasMatch(line)) continue;
    final match = _uiRawExceptionPattern.firstMatch(line);
    if (match != null) {
      violations.add(
        '$normPath:${i + 1} UI 层禁止捕获裸异常 on ${match.group(1)}'
        '（请在数据层/Action 边界映射为 ShelfFailure / ActionResult，UI 只做密封 switch）',
      );
    }
  }
  return violations;
}

/// 按文件存量计数棘轮校验单个 UI 文件的裸异常捕获（禁止借豁免新增，清零后强制删表项）。
List<String> checkUiRawExceptionWithCap(
  String source,
  String normPath, {
  Map<String, int> caps = kLegacyUiRawExceptionCaps,
}) {
  final rawViolations = scanUiRawExceptionSource(source, normPath);
  final cap = caps[normPath];
  if (cap == null) return rawViolations;
  if (rawViolations.isEmpty) {
    return <String>['$normPath 已无裸异常捕获，请同步从 kLegacyUiRawExceptionCaps 删除过期条目'];
  }
  if (rawViolations.length > cap) {
    return <String>[
      '$normPath 裸异常捕获共 ${rawViolations.length} 处，超过存量棘轮上限 $cap 处'
          '（禁止借存量豁免新增 on Exception / on Object）',
      ...rawViolations,
    ];
  }
  return const <String>[];
}

List<String> _scanUiRawExceptionCatch(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (_isGeneratedDart(entity.path)) continue;
    final norm = _normPath(entity.path);
    violations.addAll(
      checkUiRawExceptionWithCap(entity.readAsStringSync(), norm),
    );
  }
  return violations;
}

final RegExp _uiSourceTypeLeakPattern = RegExp(
  r'\bisLocalSourceKey\s*\(|[!=]=\s*kLocalSourceKey\b|\bkLocalSourceKey\s*[!=]=|\.isLocal\b',
);

/// 检查单个 UI 文件源码是否包含禁止的来源类型探测（供门禁与单测共用）。
List<String> scanUiSourceTypeLeakSource(String source, String normPath) {
  final violations = <String>[];
  final stripped = stripDartCommentsAndStrings(source);
  final lines = stripped.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final match = _uiSourceTypeLeakPattern.firstMatch(lines[i]);
    if (match != null) {
      violations.add(
        '$normPath:${i + 1} UI 层禁止直接判断来源类型 `${match.group(0)}` '
        '（请改用 sourceCapabilitiesForItemProvider / SourceCapabilities 或 Provider 视图快照）',
      );
    }
  }
  return violations;
}

/// 禁止 UI 层（screens/widgets）直接用字符串或 `.isLocal` 探测内容源类型（ADR-0008）。
List<String> _scanUiSourceTypeLeak(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (_isGeneratedDart(entity.path)) continue;
    final norm = _normPath(entity.path);
    violations.addAll(
      scanUiSourceTypeLeakSource(entity.readAsStringSync(), norm),
    );
  }
  return violations;
}

String _normPath(String path) => path.replaceAll(r'\', '/');

bool _isGeneratedDart(String path) {
  final normalized = _normPath(path);
  return normalized.endsWith('.g.dart') ||
      normalized.contains('/l10n/app_localizations');
}

int _countLines(String source) {
  final rawLines = source.split('\n');
  return rawLines.isNotEmpty && rawLines.last.isEmpty
      ? rawLines.length - 1
      : rawLines.length;
}

final RegExp _bareCatchPattern = RegExp(r'\}\s*catch\s*\(');

/// 检查单个文件源码是否包含无类型限定 `on <Type>` 的裸 `catch (...)`（包括 `catch (_)`、`catch (e)`、`catch (_, st)` 等）。
List<String> scanBareCatchSource(String source, String normPath) {
  final violations = <String>[];
  final stripped = stripDartCommentsAndStrings(source);
  for (final match in _bareCatchPattern.allMatches(stripped)) {
    final catchIndex = stripped.indexOf('catch', match.start);
    final line = '\n'.allMatches(stripped.substring(0, catchIndex)).length + 1;
    violations.add(
      '$normPath:$line 禁止无类型限定的裸 catch (...)（请显式声明 on <ExceptionType> catch (...)，避免吞掉 Error）',
    );
  }
  return violations;
}

final RegExp _uiHardcodedCjkStringPattern = RegExp(
  r"""r?(?:'''[\s\S]*?'''|""" +
      '"""' +
      r'''[\s\S]*?''' +
      '"""' +
      r"""|'[^'\n]*'|"[^"\n]*")""",
);
final RegExp _cjkCharPattern = RegExp(r'[\u4E00-\u9FFF\u3400-\u4DBF]');

/// 检查 UI 层（screens/widgets）是否存在硬编码中文文案（注释不报，字符串字面量必拦）。
List<String> scanUiHardcodedCjkSource(String source, String normPath) {
  final violations = <String>[];
  final noComments = stripDartComments(source);
  for (final match in _uiHardcodedCjkStringPattern.allMatches(noComments)) {
    final literal = match.group(0)!;
    if (!_cjkCharPattern.hasMatch(literal)) continue;
    final line =
        '\n'.allMatches(noComments.substring(0, match.start)).length + 1;
    violations.add(
      '$normPath:$line UI 层禁止硬编码中文文案（请迁入 app_en.arb / app_zh.arb 并通过 AppLocalizations 读取）',
    );
  }
  return violations;
}

List<String> _scanUiHardcodedCjk(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (_isGeneratedDart(entity.path)) continue;
    final norm = _normPath(entity.path);
    violations.addAll(
      scanUiHardcodedCjkSource(entity.readAsStringSync(), norm),
    );
  }
  return violations;
}

final List<(RegExp, String)> _uiMagicNumberRules = <(RegExp, String)>[
  (
    RegExp(
      r'\bEdgeInsets(?:Directional)?\.\w+\([^)]*(?<=[:(,])\s*[1-9]\d*(?:\.\d+)?\s*(?=[,)])',
    ),
    'EdgeInsets 禁止硬编码非零像素数（请改用 AppSpacing token）',
  ),
  (
    RegExp(r'\bBorderRadius\.circular\(\s*[1-9]\d*(?:\.\d+)?\s*\)'),
    'BorderRadius.circular 禁止硬编码圆角魔法数（请改用 AppRadii token）',
  ),
  (
    RegExp(r'\bRadius\.circular\(\s*[1-9]\d*(?:\.\d+)?\s*\)'),
    'Radius.circular 禁止硬编码圆角魔法数（请改用 AppRadii token）',
  ),
  (
    RegExp(
      r'\bSizedBox\(\s*(?:[^)]*\b(?:width|height):\s*[1-9]\d*(?:\.\d+)?\s*[,)])',
    ),
    'SizedBox 禁止硬编码非零宽高魔法数（请改用 AppSpacing / AppSizes token）',
  ),
  (
    RegExp(r'\bfontSize:\s*[1-9]\d*(?:\.\d+)?\b'),
    'fontSize 禁止硬编码字号魔法数（请改用 Theme.textTheme / AppTypography）',
  ),
];

/// 检查 UI 层（screens/widgets）的间距、圆角、尺寸与字号魔法数（放行 0 与 design_system token 表达式）。
List<String> scanUiMagicNumbersSource(String source, String normPath) {
  final violations = <String>[];
  final stripped = stripDartCommentsAndStrings(source);
  for (final (pattern, message) in _uiMagicNumberRules) {
    for (final match in pattern.allMatches(stripped)) {
      final line =
          '\n'.allMatches(stripped.substring(0, match.start)).length + 1;
      violations.add('$normPath:$line $message');
    }
  }
  return violations;
}

List<String> _scanUiMagicNumbers(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (_isGeneratedDart(entity.path)) continue;
    final norm = _normPath(entity.path);
    violations.addAll(
      scanUiMagicNumbersSource(entity.readAsStringSync(), norm),
    );
  }
  return violations;
}

final class _ScannedFile {
  const _ScannedFile({
    required this.normPath,
    required this.lineCount,
    required this.blocks,
    required this.directives,
    required this.isPartFile,
  });

  final String normPath;
  final int lineCount;
  final List<DartTypeBlock> blocks;
  final List<DartDirective> directives;
  final bool isPartFile;
}

final RegExp _partOfPattern = RegExp(r'^\s*part\s+of\b', multiLine: true);

List<String> _scanRootStructureAndHygiene(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  final scanned = <String, _ScannedFile>{};

  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (_isGeneratedDart(entity.path)) continue;

    final norm = _normPath(entity.path);
    final source = entity.readAsStringSync();
    final lineCount = _countLines(source);
    if (lineCount > kMaxFileLines) {
      violations.add('$norm 共 $lineCount 行，超过单文件 $kMaxFileLines 行上限');
    }

    final stripped = stripDartCommentsAndStrings(source);
    violations.addAll(scanBareCatchSource(source, norm));

    final blocks = scanDartTypeBlocks(source);
    for (final block in blocks) {
      if (block.lineCount > kMaxClassLines) {
        violations.add(
          '$norm:${block.startLine} ${block.kind} ${block.name} '
          '共 ${block.lineCount} 行，超过单类型 $kMaxClassLines 行上限',
        );
      }
      if (block.kind == 'mixin' &&
          !kLegacyStateMixinAllowlist.contains(norm) &&
          block.onTypes.any(_forbiddenStateMixinTargets.contains)) {
        violations.add(
          '$norm:${block.startLine} 禁止 mixin ${block.name} on ${block.onTypes.join(', ')}'
          '（复杂状态请改用独立 ChangeNotifier/控制器组合或独立 Widget，禁止切块 State/Notifier）',
        );
      }
    }

    final directives = scanDartDirectives(source);
    for (final d in directives) {
      if (d.keyword != 'part') continue;
      if (d.uri.endsWith('.g.dart')) continue;
      if (kSealedPartAllowed.contains(norm) ||
          kLegacyNonGeneratedPartAllowlist.contains(norm)) {
        continue;
      }
      violations.add(
        '$norm:${d.line} 禁止新增非生成 part \'${d.uri}\''
        '（非 sealed 子类家族请改用独立黑盒类/Widget 组合，禁止用 part 规避规模限制）',
      );
    }

    scanned[norm] = _ScannedFile(
      normPath: norm,
      lineCount: lineCount,
      blocks: blocks,
      directives: directives,
      isPartFile: _partOfPattern.hasMatch(stripped),
    );
  }

  violations.addAll(_checkLogicalUnitSizes(scanned));
  return violations;
}

/// 逻辑单元聚合体量检查：
/// 1) 将每个主文件与其全部非生成 `part` 文件合并计算；
/// 2) 将同一包内其他文件中 `extension X on HostType` 的体量归并到定义 `HostType` 的宿主，
///    使"切 part"和"切同包 extension"都无法绕过逻辑单元上限。
List<String> _checkLogicalUnitSizes(Map<String, _ScannedFile> scanned) {
  final violations = <String>[];

  // 记录每个宿主文件中定义的非 extension 顶层类型名 → 所属宿主文件路径。
  final typeOwners = <String, Set<String>>{};
  // 每个主文件聚合的 part 文件集合。
  final hostParts = <String, Set<String>>{};
  final partToHost = <String, String>{};

  for (final file in scanned.values) {
    if (file.isPartFile) continue;
    final dirPath = file.normPath.substring(0, file.normPath.lastIndexOf('/'));
    for (final d in file.directives) {
      if (d.keyword != 'part' || d.uri.endsWith('.g.dart')) continue;
      final resolved = _resolveRelativePath(dirPath, d.uri);
      if (scanned.containsKey(resolved)) {
        hostParts.putIfAbsent(file.normPath, () => <String>{}).add(resolved);
        partToHost[resolved] = file.normPath;
      }
    }
  }

  for (final file in scanned.values) {
    final owner = partToHost[file.normPath] ?? file.normPath;
    for (final b in file.blocks) {
      if (b.kind == 'class' || b.kind == 'mixin class') {
        typeOwners.putIfAbsent(b.name, () => <String>{}).add(owner);
      }
    }
  }

  // 把外部文件里 `extension X on HostClass` 的块体行数记到唯一宿主的账上。
  final externalExtensionLines = <String, int>{};
  for (final file in scanned.values) {
    final fileOwner = partToHost[file.normPath] ?? file.normPath;
    for (final b in file.blocks) {
      if (b.kind != 'extension' || b.onTypes.length != 1) continue;
      final target = b.onTypes.single;
      final owners = typeOwners[target];
      if (owners == null || owners.length != 1) continue;
      final host = owners.single;
      if (host == fileOwner) continue;
      externalExtensionLines[host] =
          (externalExtensionLines[host] ?? 0) + b.lineCount;
    }
  }

  for (final file in scanned.values) {
    if (file.isPartFile) continue;
    final parts = hostParts[file.normPath] ?? const <String>{};
    final extLines = externalExtensionLines[file.normPath] ?? 0;
    if (parts.isEmpty && extLines == 0) continue;

    var totalLines = file.lineCount + extLines;
    for (final p in parts) {
      totalLines += scanned[p]?.lineCount ?? 0;
    }

    final isLegacy = kLegacyLogicalUnitLineCaps.containsKey(file.normPath);
    final cap =
        kLegacyLogicalUnitLineCaps[file.normPath] ?? kMaxLogicalUnitLines;
    if (isLegacy && totalLines <= kMaxLogicalUnitLines) {
      violations.add(
        '${file.normPath} 逻辑单元已降至 $totalLines 行（≤$kMaxLogicalUnitLines），'
        '请从 kLegacyLogicalUnitLineCaps 删除过期条目',
      );
    } else if (totalLines > cap) {
      final detail = isLegacy
          ? '超过存量棘轮上限 $cap 行（禁止继续膨胀，请按职责拆分为独立黑盒协作者）'
          : '超过逻辑单元聚合上限 $kMaxLogicalUnitLines 行（含 ${parts.length} 个 part 与 $extLines 行同包 extension）';
      violations.add('${file.normPath} 逻辑单元合计 $totalLines 行，$detail');
    } else if (isLegacy && cap - totalLines > kMaxLogicalUnitRatchetSlack) {
      violations.add(
        '${file.normPath} 逻辑单元实际 $totalLines 行，但棘轮上限 $cap 宽松超过 '
        '$kMaxLogicalUnitRatchetSlack 行，请收紧上限至 $totalLines',
      );
    }
  }

  for (final cappedPath in kLegacyLogicalUnitLineCaps.keys) {
    if (!scanned.containsKey(cappedPath)) continue;
    final parts = hostParts[cappedPath] ?? const <String>{};
    final extLines = externalExtensionLines[cappedPath] ?? 0;
    if (parts.isEmpty && extLines == 0) {
      violations.add(
        '$cappedPath 已不再包含非生成 part 或同包 extension，请从 kLegacyLogicalUnitLineCaps 删除过期条目',
      );
    }
  }

  return violations;
}

String _resolveRelativePath(String baseDir, String relative) {
  final segments = baseDir.split('/').toList();
  for (final seg in relative.replaceAll(r'\', '/').split('/')) {
    if (seg.isEmpty || seg == '.') continue;
    if (seg == '..' && segments.isNotEmpty) {
      segments.removeLast();
    } else {
      segments.add(seg);
    }
  }
  return segments.join('/');
}

List<String> _scanDirectives(
  String dir,
  List<String> forbidden, {
  List<String> allowed = const <String>[],
  required String reason,
}) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    final directives = scanDartDirectives(entity.readAsStringSync());
    for (final d in directives) {
      if (allowed.any((String ok) => d.uri == ok || d.uri.contains(ok))) {
        continue;
      }
      for (final f in forbidden) {
        if (d.uri.contains(f)) {
          violations.add(
            '${_normPath(entity.path)}:${d.line} 禁止 ${d.keyword} ${d.uri}（$reason）',
          );
        }
      }
    }
  }
  return violations;
}

List<String> _scanCode(
  String dir,
  List<String> forbidden, {
  required String reason,
}) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    final stripped = stripDartCommentsAndStrings(entity.readAsStringSync());
    final lines = stripped.split('\n');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i];
      for (final f in forbidden) {
        if (line.contains(f)) {
          violations.add(
            '${_normPath(entity.path)}:${i + 1} 禁止直接使用 $f（$reason）',
          );
        }
      }
    }
  }
  return violations;
}

final RegExp _localPrefixLiteralPattern = RegExp(
  r"""r?(?:'''|""" + '"""' + r"""|'|")local:(?!//)""",
);

/// 检查单个非 `data/local/` 文件是否出现 `'local:'` / `'local:$id'` / `"local:..."` 前缀字面量或插值泄漏（P1-1）。
List<String> scanLocalPrefixLeakSource(String source, String normPath) {
  final violations = <String>[];
  final noComments = stripDartComments(source);
  for (final match in _localPrefixLiteralPattern.allMatches(noComments)) {
    final line =
        '\n'.allMatches(noComments.substring(0, match.start)).length + 1;
    violations.add(
      '$normPath:$line 禁止在 data/local/ 之外使用 local: 前缀字面量/插值（请改用 SourceCapabilities）',
    );
  }
  return violations;
}

/// 禁止 `data/local/` 以外的业务与 UI 代码嗅探或拼接 `'local:'` ID 前缀（P1-1）。
List<String> _scanLocalPrefixLeak(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (_isGeneratedDart(entity.path)) continue;
    final normalized = _normPath(entity.path);
    if (normalized.contains('/data/local/')) continue;
    violations.addAll(
      scanLocalPrefixLeakSource(entity.readAsStringSync(), normalized),
    );
  }
  return violations;
}

final RegExp _onObjectCatchHeader = RegExp(
  r'\bon\s+Object(?:\s+catch\s*\([^)]*\))?\s*\{',
);
final RegExp _onExceptionCatchHeader = RegExp(
  r'\bon\s+Exception(?:\s+catch\s*\([^)]*\))?\s*\{',
);
final RegExp _silentCatchErrorHeader = RegExp(
  r'\.catchError\s*\(\s*\([^)]*\)\s*\{',
);

/// 检查单个文件源码是否包含完全静默（无可执行语句、未记日志、未抛错、未返回值）的
/// `on Object`、`on Exception` 或 `.catchError((...) {})` 吞异常块（供门禁与单测共用）。
List<String> scanSilentCatchSource(String source, String normPath) {
  final violations = <String>[];
  final stripped = stripDartCommentsAndStrings(source);
  final lines = stripped.split('\n');
  for (var i = 0; i < lines.length; i++) {
    for (final (pattern, label) in <(RegExp, String)>[
      (_onObjectCatchHeader, '静默空 on Object 块'),
      (_onExceptionCatchHeader, '静默空 on Exception 块'),
      (_silentCatchErrorHeader, '静默空 catchError 回调'),
    ]) {
      final match = pattern.firstMatch(lines[i]);
      if (match == null) continue;

      final afterOpen = lines[i].substring(match.end);
      final bodyCode = StringBuffer();
      var depth = 1;

      void consume(String text) {
        for (var c = 0; c < text.length && depth > 0; c++) {
          final ch = text[c];
          if (ch == '{') {
            depth++;
            bodyCode.write(ch);
          } else if (ch == '}') {
            depth--;
            if (depth > 0) bodyCode.write(ch);
          } else {
            bodyCode.write(ch);
          }
        }
      }

      consume(afterOpen);
      var j = i + 1;
      while (depth > 0 && j < lines.length) {
        consume(lines[j]);
        j++;
      }

      if (bodyCode.toString().trim().isEmpty) {
        violations.add(
          '$normPath:${i + 1} 禁止$label（请至少记录 AppLogger.instance、更新错误态、返回降级值或 rethrow）',
        );
      }
    }
  }
  return violations;
}

/// 禁止 `apps/app/lib/src` 中出现完全静默（无可执行语句、未记日志、未抛错、未返回值）的
/// `on Object`、`on Exception` 或 `.catchError((...) {})` 吞异常块（P3-2）。
List<String> _scanSilentObjectCatch(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (_isGeneratedDart(entity.path)) continue;
    final norm = _normPath(entity.path);
    violations.addAll(scanSilentCatchSource(entity.readAsStringSync(), norm));
  }
  return violations;
}

final RegExp _directDebugPrintPattern = RegExp(r'\bdebugPrint\s*\(');

/// 检查单个生产源码文件是否直接调用 `debugPrint(`（仅豁免 `AppLogger` 全局钩子实现）。
List<String> scanDirectDebugPrintSource(String source, String normPath) {
  if (normPath == 'apps/app/lib/src/data/logging/app_logger.dart') {
    return const <String>[];
  }
  final violations = <String>[];
  final stripped = stripDartCommentsAndStrings(source);
  final lines = stripped.split('\n');
  for (var i = 0; i < lines.length; i++) {
    if (_directDebugPrintPattern.hasMatch(lines[i])) {
      violations.add(
        '$normPath:${i + 1} 禁止直接调用 debugPrint()（请改用 AppLogger.instance 或错误回调并在源头脱敏）',
      );
    }
  }
  return violations;
}

/// 禁止生产代码（含 `packages/**` 与 `apps/app/lib`）直接调用 `debugPrint(`，强制统一经由 `AppLogger.instance` 结构化脱敏落盘。
List<String> _scanDirectDebugPrint(String dir) {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const <String>[];
  final violations = <String>[];
  for (final entity in directory.listSync(recursive: true)) {
    if (entity is! File || !entity.path.endsWith('.dart')) continue;
    if (_isGeneratedDart(entity.path)) continue;
    final norm = _normPath(entity.path);
    violations.addAll(
      scanDirectDebugPrintSource(entity.readAsStringSync(), norm),
    );
  }
  return violations;
}
