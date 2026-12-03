import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 钉住 Android 的网络权限，因为这类错误连测试套件都发现不了。
///
/// 踩过的坑：`INTERNET` 只写在 `src/debug` 与 `src/profile` 的 manifest 里时，
/// debug 包（模拟器、`flutter run`）一切正常，release 包装到真机后**任何** socket
/// 都被系统直接拒绝（`Operation not permitted`），连接页只能报"无法连接到 xxx"，
/// 看起来像地址、端口、反代或局域网隔离的问题。只有检查合并后的 release manifest
/// 才能提前发现，所以这里直接读源文件。
void main() {
  final manifest = _readMainManifest();

  test('src/main 声明 INTERNET 权限（release APK 只合并 main）', () {
    expect(
      manifest,
      contains('android.permission.INTERNET'),
      reason: 'debug/profile 的 INTERNET 不会进 release APK；缺了它真机连不上任何服务器',
    );
  });

  test('src/main 放行明文 http（局域网 NAS 默认是 http）', () {
    expect(
      manifest,
      contains('android:usesCleartextTraffic="true"'),
      reason: 'Android 9+ 默认禁止明文，放开是连接页已提示过的有意取舍',
    );
  });

  test('WRITE_EXTERNAL_STORAGE 严格限制在 API 28 及以下（Android 10+ 免权限存相册）', () {
    expect(manifest, contains('android.permission.WRITE_EXTERNAL_STORAGE'));
    expect(
      manifest,
      contains('android:maxSdkVersion="28"'),
      reason: 'Android 10+ 走分区存储 MediaStore，不应向现代系统申请旧版外部存储权限',
    );
  });

  test('src/main 禁用 Android Auto Backup，避免恢复后 Keystore 密钥不匹配损坏安全存储', () {
    expect(
      manifest,
      contains('android:allowBackup="false"'),
      reason: '允许云恢复加密存储但无同步 Keystore 密钥会导致 BadPaddingException',
    );
  });

  test('src/main 关闭 Flutter 引擎级深链，VIEW 意图的文件 URI 不会被当成路由', () {
    final pattern = RegExp(
      r'android:name="flutter_deeplinking_enabled"\s+android:value="false"',
    );
    expect(
      pattern.hasMatch(manifest),
      isTrue,
      reason: '开启时「用 Yomu 打开」会把 content:// 文件 URI 推给 go_router，落到 404 页',
    );
  });

  test('src/main 绝不声明 REQUEST_INSTALL_PACKAGES，防止 Google Play 分发包携带自更新权限', () {
    expect(
      manifest,
      isNot(contains('android.permission.REQUEST_INSTALL_PACKAGES')),
      reason: 'REQUEST_INSTALL_PACKAGES 必须隔离在 :self_update_permission 模块，由 YOMU_ENABLE_SELF_UPDATE 控制',
    );
  });

  test(
    ':self_update_permission 声明 REQUEST_INSTALL_PACKAGES 与 FileProvider 且由开关控制',
    () {
      final selfUpdateManifest = _readRelativeFile(
        'android/self_update_permission/src/main/AndroidManifest.xml',
      );
      expect(
        selfUpdateManifest,
        contains('android.permission.REQUEST_INSTALL_PACKAGES'),
      );
      expect(
        selfUpdateManifest,
        contains('androidx.core.content.FileProvider'),
      );
      expect(
        selfUpdateManifest,
        contains(r'${applicationId}.update_file_provider'),
      );

      final gradle = _readRelativeFile('android/app/build.gradle.kts');
      expect(gradle, contains('YOMU_ENABLE_SELF_UPDATE'));
      expect(
        gradle,
        contains('implementation(project(":self_update_permission"))'),
      );
    },
  );
}

/// 从当前目录向上找 main manifest：`flutter test` 可能以 `apps/app` 或仓库根为 cwd。
String _readMainManifest() =>
    _readRelativeFile('android/app/src/main/AndroidManifest.xml');

String _readRelativeFile(String relative) {
  var dir = Directory.current;
  for (var depth = 0; depth < 4; depth++) {
    for (final path in <String>[
      '${dir.path}/$relative',
      '${dir.path}/apps/app/$relative',
    ]) {
      final file = File(path);
      if (file.existsSync()) return file.readAsStringSync();
    }
    dir = dir.parent;
  }
  throw StateError('找不到 $relative（cwd: ${Directory.current.path}）');
}
