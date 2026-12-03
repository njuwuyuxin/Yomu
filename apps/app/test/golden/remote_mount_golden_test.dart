import 'dart:typed_data';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:yomu/src/data/remote_mount/mount_credential_store.dart';
import 'package:yomu/src/providers/local_library_center_provider.dart';
import 'package:yomu/src/providers/remote_mount_browser_provider.dart';
import 'package:yomu/src/widgets/remote_directory_picker_sheet.dart';
import 'package:yomu/src/widgets/remote_mount_setup_sheet.dart';
import 'package:yomu_design_system/yomu_design_system.dart';
import 'package:yomu_platform/yomu_platform.dart';

import 'golden_harness.dart';

Widget _sheetFrame(ThemeData theme, Widget child) {
  final eink = AppTheme.isEink(theme);
  return Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: Material(
        color: theme.colorScheme.surface,
        shape: AppShapes.sheet(eink: eink),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.only(top: AppSpacing.md),
          child: child,
        ),
      ),
    ),
  );
}

final class _GoldenFailingSmbBridge implements SmbBridge {
  @override
  Future<bool> testConnection(
    SmbConnectionParams params, {
    String remotePath = '/',
  }) async {
    throw const ExternalRootException(
      ExternalRootErrorKind.authFailed,
      'auth_failed',
    );
  }

  @override
  Future<List<SmbShareInfo>> listShares(SmbConnectionParams params) async =>
      const <SmbShareInfo>[];

  @override
  Future<List<SmbEntryInfo>> listDirectory(
    SmbConnectionParams params, {
    String remotePath = '/',
    bool recursive = false,
  }) async => const <SmbEntryInfo>[];

  @override
  ExternalTreeListingStatus lastListingStatus(String rootId) =>
      const ExternalTreeListingStatus();

  @override
  Future<int?> fileLength(
    SmbConnectionParams params,
    String relativePath,
  ) async => null;

  @override
  Future<Uint8List?> readFileRange(
    SmbConnectionParams params,
    String relativePath,
    int offset,
    int length,
  ) async => null;

  @override
  Future<void> closeSession(String rootId) async {}
}

final MountedRootSummary _existingWebDavRoot = MountedRootSummary(
  id: 'webdav_nas_1',
  displayName: 'Home NAS · Manga',
  uriOrBookmark: 'https://nas.example.local/dav/Comics',
  kind: ExternalRootKind.webdav,
  enabled: true,
  hasNomedia: false,
  booksCount: 84,
  createdAt: DateTime.utc(2026, 11, 10),
  configJson: '{"protocol":"webdav","baseUrl":"https://nas.example.local/dav","remotePath":"/Comics"}',
);

const List<RemoteDirectoryEntryView> _sampleDirectoryEntries =
    <RemoteDirectoryEntryView>[
      RemoteDirectoryEntryView(
        name: 'Completed Series',
        fullPath: '/Library/Manga/Completed Series',
        isDirectory: true,
      ),
      RemoteDirectoryEntryView(
        name: 'Ongoing Weekly',
        fullPath: '/Library/Manga/Ongoing Weekly',
        isDirectory: true,
      ),
      RemoteDirectoryEntryView(
        name: 'One-Shots & Anthologies',
        fullPath: '/Library/Manga/One-Shots & Anthologies',
        isDirectory: true,
      ),
      RemoteDirectoryEntryView(
        name: 'Artbooks',
        fullPath: '/Library/Manga/Artbooks',
        isDirectory: true,
      ),
      RemoteDirectoryEntryView(
        name: 'Sample Vol.01.cbz',
        fullPath: '/Library/Manga/Sample Vol.01.cbz',
        isDirectory: false,
        isComicFile: true,
      ),
      RemoteDirectoryEntryView(
        name: 'Sample Vol.02.cbz',
        fullPath: '/Library/Manga/Sample Vol.02.cbz',
        isDirectory: false,
        isComicFile: true,
      ),
    ];

Future<void> _pumpSetupSheet(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
  MountedRootSummary? existing,
  Future<void> Function(WidgetTester tester)? act,
}) {
  final creds = MountCredentialStore.inMemory();
  return pumpGoldenScreen(
    tester,
    size: size,
    theme: theme,
    overrides: <Override>[
      mountCredentialStoreProvider.overrideWithValue(creds),
      smbBridgeProvider.overrideWithValue(_GoldenFailingSmbBridge()),
    ],
    screen: _sheetFrame(theme, RemoteMountSetupSheet(existing: existing)),
    act: act,
  );
}

Future<void> _pumpDirPicker(
  WidgetTester tester, {
  required Size size,
  required ThemeData theme,
  bool failWithAuthError = false,
}) => pumpGoldenScreen(
  tester,
  size: size,
  theme: theme,
  screen: _sheetFrame(
    theme,
    RemoteDirectoryPickerSheet(
      initialPath: '/Library/Manga',
      loader: (String _) async {
        if (failWithAuthError) {
          throw const ExternalRootException(
            ExternalRootErrorKind.authFailed,
            'auth_failed',
          );
        }
        return _sampleDirectoryEntries;
      },
    ),
  ),
);

void main() {
  setUpAll(loadAppFonts);

  testWidgets('remote_mount_setup@phone_light', (WidgetTester tester) async {
    await _pumpSetupSheet(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
      act: (WidgetTester tester) async {
        await tester.enterText(
          find.byKey(const Key('remote-mount-primary-url')),
          'https://nas.example.local/dav',
        );
        await tester.enterText(
          find.byKey(const Key('remote-mount-remote-path')),
          '/Library/Manga',
        );
      },
    );
    await expectGolden(tester, 'remote_mount_setup@phone_light');
  });

  testWidgets('remote_mount_setup@tablet_dark', (WidgetTester tester) async {
    await _pumpSetupSheet(
      tester,
      size: GoldenSizes.tablet,
      theme: AppTheme.dark(),
      act: (WidgetTester tester) async {
        await tester.tap(find.text('SMB'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('remote-mount-smb-host')),
          '192.168.1.50',
        );
        await tester.enterText(
          find.byKey(const Key('remote-mount-smb-share')),
          'Media',
        );
      },
    );
    await expectGolden(tester, 'remote_mount_setup@tablet_dark');
  });

  testWidgets('remote_mount_setup@eink', (WidgetTester tester) async {
    await _pumpSetupSheet(
      tester,
      size: GoldenSizes.eink,
      theme: AppTheme.eink(),
      existing: _existingWebDavRoot,
    );
    await expectGolden(tester, 'remote_mount_setup@eink');
  });

  testWidgets('remote_mount_setup_error@phone_light', (
    WidgetTester tester,
  ) async {
    await _pumpSetupSheet(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
      act: (WidgetTester tester) async {
        await tester.tap(find.text('SMB'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.byKey(const Key('remote-mount-smb-host')),
          '192.168.1.50',
        );
        await tester.enterText(
          find.byKey(const Key('remote-mount-smb-share')),
          'Media',
        );
        await tester.ensureVisible(
          find.byKey(const Key('remote-mount-test-btn')),
        );
        await tester.tap(find.byKey(const Key('remote-mount-test-btn')));
      },
    );
    await expectGolden(tester, 'remote_mount_setup_error@phone_light');
  });

  testWidgets('remote_directory_picker@phone_light', (
    WidgetTester tester,
  ) async {
    await _pumpDirPicker(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
    );
    await expectGolden(tester, 'remote_directory_picker@phone_light');
  });

  testWidgets('remote_directory_picker@tablet_dark', (
    WidgetTester tester,
  ) async {
    await _pumpDirPicker(
      tester,
      size: GoldenSizes.tablet,
      theme: AppTheme.dark(),
    );
    await expectGolden(tester, 'remote_directory_picker@tablet_dark');
  });

  testWidgets('remote_directory_picker@eink', (WidgetTester tester) async {
    await _pumpDirPicker(
      tester,
      size: GoldenSizes.eink,
      theme: AppTheme.eink(),
    );
    await expectGolden(tester, 'remote_directory_picker@eink');
  });

  testWidgets('remote_directory_picker_error@phone_light', (
    WidgetTester tester,
  ) async {
    await _pumpDirPicker(
      tester,
      size: GoldenSizes.phone,
      theme: AppTheme.light(),
      failWithAuthError: true,
    );
    await expectGolden(tester, 'remote_directory_picker_error@phone_light');
  });
}
