import 'package:test/test.dart';
import 'package:yomu_domain/yomu_domain.dart';

void main() {
  group('SemanticVersion', () {
    test('parses standard, v-prefixed, prerelease, and build metadata', () {
      final stable = SemanticVersion.tryParse('v0.2.1+3');
      expect(stable, isNotNull);
      expect(stable!.major, 0);
      expect(stable.minor, 2);
      expect(stable.patch, 1);
      expect(stable.isPrerelease, isFalse);
      expect(stable.buildMetadata, '3');
      expect(stable.canonical, '0.2.1');

      final pre = SemanticVersion.tryParse('0.3.0-rc.10+42');
      expect(pre, isNotNull);
      expect(pre!.isPrerelease, isTrue);
      expect(pre.preRelease, <String>['rc', '10']);
      expect(pre.canonical, '0.3.0-rc.10');
    });

    test('rejects invalid version strings', () {
      expect(SemanticVersion.tryParse(''), isNull);
      expect(SemanticVersion.tryParse('1.0'), isNull);
      expect(SemanticVersion.tryParse('0.2.1-'), isNull);
      expect(SemanticVersion.tryParse('0.2.1-rc..1'), isNull);
      expect(SemanticVersion.tryParse('not-a-version'), isNull);
    });

    test(
      'compares major/minor/patch and prerelease according to SemVer 2.0',
      () {
        int cmp(String a, String b) =>
            SemanticVersion.tryParse(a)!
                .compareTo(SemanticVersion.tryParse(b)!);

        expect(cmp('0.2.10', '0.2.2'), greaterThan(0));
        expect(cmp('1.0.0', '0.9.9'), greaterThan(0));
        // Build metadata does not affect precedence.
        expect(cmp('0.2.1+3', '0.2.1+99'), 0);
        // Release > prerelease of same core version.
        expect(cmp('0.3.0', '0.3.0-rc.1'), greaterThan(0));
        expect(cmp('0.3.0-rc.1', '0.3.0'), lessThan(0));
        // Numeric prerelease identifiers compare numerically.
        expect(cmp('0.3.0-rc.10', '0.3.0-rc.2'), greaterThan(0));
        // Lexical prerelease comparison.
        expect(cmp('0.3.0-beta.1', '0.3.0-alpha.9'), greaterThan(0));
        expect(cmp('0.3.0-rc.1', '0.3.0-beta.9'), greaterThan(0));
        // Numeric identifier < non-numeric identifier.
        expect(cmp('0.3.0-1', '0.3.0-alpha'), lessThan(0));
        // Longer prerelease has higher precedence if prefix matches.
        expect(cmp('0.3.0-alpha.1', '0.3.0-alpha'), greaterThan(0));
        // Edge: zero version.
        expect(cmp('0.0.1', '0.0.0'), greaterThan(0));
      },
    );
  });

  group('UpdateManifestParser', () {
    const validHashA =
        'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const validHashB =
        'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

    test('parses valid update-manifest.json and selects matching ABI', () {
      final release = UpdateManifestParser.parseManifestJson(<String, Object?>{
        'version': '0.3.0',
        'tag': 'v0.3.0',
        'prerelease': false,
        'publishedAt': '2026-12-01T10:00:00Z',
        'notes': '  - Fixed bug\n- Added update checker  ',
        'releaseUrl': 'https://github.com/njuwuyuxin/Yomu/releases/tag/v0.3.0',
        'android': <String, Object?>{
          'arm64-v8a': <String, Object?>{
            'url': 'https://example.com/arm64.apk',
            'sha256': validHashA.toUpperCase(),
            'size': 20000000,
          },
          'universal': <String, Object?>{
            'url': 'https://example.com/universal.apk',
            'sha256': validHashB,
            'size': 45000000,
          },
          'corrupt': <String, Object?>{
            'url': 'https://example.com/corrupt.apk',
            'sha256': 'not-a-sha256',
          },
        },
      });

      expect(release, isNotNull);
      expect(release!.version, '0.3.0');
      expect(release.tag, 'v0.3.0');
      expect(release.isPrerelease, isFalse);
      expect(release.notes, '- Fixed bug\n- Added update checker');
      expect(release.androidAssets.containsKey('corrupt'), isFalse);

      final matched = release.selectAndroidAsset(const <String>[
        'arm64-v8a',
        'armeabi-v7a',
      ]);
      expect(matched?.abi, 'arm64-v8a');
      expect(matched?.sha256, validHashA);
      expect(matched?.sizeBytes, 20000000);

      final fallback = release.selectAndroidAsset(const <String>['mips']);
      expect(fallback?.abi, 'universal');
    });

    test('parses SHA256SUMS.txt and GitHub release fallback JSON', () {
      final sums = UpdateManifestParser.parseSha256Sums('''
$validHashA  Yomu-v0.3.0-rc.1-android-arm64-v8a.apk
$validHashB *Yomu-v0.3.0-rc.1-android-universal.apk
badline
''');
      expect(sums['Yomu-v0.3.0-rc.1-android-arm64-v8a.apk'], validHashA);
      expect(sums['Yomu-v0.3.0-rc.1-android-universal.apk'], validHashB);

      final release = UpdateManifestParser.parseGitHubReleaseJson(
        <String, Object?>{
          'draft': false,
          'prerelease': true,
          'tag_name': 'v0.3.0-rc.1',
          'body': 'RC release notes',
          'html_url':
              'https://github.com/njuwuyuxin/Yomu/releases/tag/v0.3.0-rc.1',
          'published_at': '2026-12-01T10:00:00Z',
          'assets': <Object?>[
            <String, Object?>{
              'name': 'Yomu-v0.3.0-rc.1-android-arm64-v8a.apk',
              'browser_download_url': 'https://example.com/rc-arm64.apk',
              'size': 21000000,
            },
            <String, Object?>{
              'name': 'SHA256SUMS.txt',
              'browser_download_url': 'https://example.com/SHA256SUMS.txt',
            },
          ],
        },
        sha256ByFileName: sums,
      );

      expect(release, isNotNull);
      expect(release!.isPrerelease, isTrue);
      expect(release.version, '0.3.0-rc.1');
      expect(
        release.selectAndroidAsset(const <String>['arm64-v8a'])?.url,
        'https://example.com/rc-arm64.apk',
      );

      // Draft releases are ignored.
      expect(
        UpdateManifestParser.parseGitHubReleaseJson(<String, Object?>{
          'draft': true,
          'tag_name': 'v0.4.0',
        }),
        isNull,
      );
    });
  });

  group('UpdateCheckPolicy', () {
    const releaseStable = AppReleaseInfo(
      version: '0.3.0',
      tag: 'v0.3.0',
      isPrerelease: false,
      notes: '',
      releaseUrl: '',
      androidAssets: <String, UpdateApkAsset>{},
    );
    const releasePre = AppReleaseInfo(
      version: '0.3.0-rc.1',
      tag: 'v0.3.0-rc.1',
      isPrerelease: true,
      notes: '',
      releaseUrl: '',
      androidAssets: <String, UpdateApkAsset>{},
    );

    test('enforces 24h cooldown and handles null / clock rollback', () {
      final now = DateTime.utc(2026, 12, 2, 12);
      expect(
        UpdateCheckPolicy.shouldAutoCheck(now: now, lastCheckedAt: null),
        isTrue,
      );
      expect(
        UpdateCheckPolicy.shouldAutoCheck(
          now: now,
          lastCheckedAt: now.subtract(const Duration(hours: 23, minutes: 59)),
        ),
        isFalse,
      );
      expect(
        UpdateCheckPolicy.shouldAutoCheck(
          now: now,
          lastCheckedAt: now.subtract(const Duration(hours: 24)),
        ),
        isTrue,
      );
      // Clock rollback defensively allows checking.
      expect(
        UpdateCheckPolicy.shouldAutoCheck(
          now: now,
          lastCheckedAt: now.add(const Duration(hours: 1)),
        ),
        isTrue,
      );
    });

    test('enforces 7-day snooze window and handles expiry / clock rollback', () {
      final snoozedAt = DateTime.utc(2026, 12, 1, 12);
      final snoozedUntil = snoozedAt.add(
        UpdateCheckPolicy.defaultSnoozeDuration,
      );

      // Immediately after snoozing -> suppressed even when never checked before.
      expect(
        UpdateCheckPolicy.isSnoozed(now: snoozedAt, snoozedUntil: snoozedUntil),
        isTrue,
      );
      expect(
        UpdateCheckPolicy.shouldAutoCheck(
          now: snoozedAt,
          lastCheckedAt: null,
          snoozedUntil: snoozedUntil,
        ),
        isFalse,
      );

      // 6 days 23 hours 59 minutes later -> still suppressed even past 24h cooldown.
      final justBeforeExpiry = snoozedUntil.subtract(
        const Duration(minutes: 1),
      );
      expect(
        UpdateCheckPolicy.isSnoozed(
          now: justBeforeExpiry,
          snoozedUntil: snoozedUntil,
        ),
        isTrue,
      );
      expect(
        UpdateCheckPolicy.shouldAutoCheck(
          now: justBeforeExpiry,
          lastCheckedAt: snoozedAt,
          snoozedUntil: snoozedUntil,
        ),
        isFalse,
      );

      // Exactly 7 days later -> expired, auto check allowed.
      expect(
        UpdateCheckPolicy.isSnoozed(
          now: snoozedUntil,
          snoozedUntil: snoozedUntil,
        ),
        isFalse,
      );
      expect(
        UpdateCheckPolicy.shouldAutoCheck(
          now: snoozedUntil,
          lastCheckedAt: snoozedAt,
          snoozedUntil: snoozedUntil,
        ),
        isTrue,
      );

      // Clock rollback beyond max snooze duration defensively allows checking.
      expect(
        UpdateCheckPolicy.isSnoozed(
          now: snoozedAt.subtract(const Duration(minutes: 1)),
          snoozedUntil: snoozedUntil,
        ),
        isFalse,
      );
      expect(
        UpdateCheckPolicy.isSnoozed(now: snoozedAt, snoozedUntil: null),
        isFalse,
      );
    });

    test(
      'filters prereleases on stable channel and respects skipped version',
      () {
        expect(
          UpdateCheckPolicy.isUpdateAvailable(
            currentVersion: '0.2.1',
            candidate: releasePre,
            channel: UpdateChannel.stable,
          ),
          isFalse,
        );
        expect(
          UpdateCheckPolicy.isUpdateAvailable(
            currentVersion: '0.2.1',
            candidate: releasePre,
            channel: UpdateChannel.prerelease,
          ),
          isTrue,
        );
        // Upgrade from prerelease to final stable version.
        expect(
          UpdateCheckPolicy.isUpdateAvailable(
            currentVersion: '0.3.0-rc.1',
            candidate: releaseStable,
            channel: UpdateChannel.prerelease,
          ),
          isTrue,
        );
        // Same or older version is not an update.
        expect(
          UpdateCheckPolicy.isUpdateAvailable(
            currentVersion: '0.3.0',
            candidate: releaseStable,
            channel: UpdateChannel.stable,
          ),
          isFalse,
        );
        // Skipped version suppressed for auto check, shown if skippedVersion is null.
        expect(
          UpdateCheckPolicy.isUpdateAvailable(
            currentVersion: '0.2.1',
            candidate: releaseStable,
            channel: UpdateChannel.stable,
            skippedVersion: '0.3.0',
          ),
          isFalse,
        );
        expect(
          UpdateCheckPolicy.isUpdateAvailable(
            currentVersion: '0.2.1',
            candidate: releaseStable,
            channel: UpdateChannel.stable,
          ),
          isTrue,
        );
      },
    );
  });
}
