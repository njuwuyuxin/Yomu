import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:yomu/src/data/logging/log_sanitizer.dart';

void main() {
  group('LogSanitizer', () {
    test('空字符串原样返回', () {
      expect(LogSanitizer.sanitize(''), '');
    });

    test('替换私有服务器 URL、内嵌凭据与端口，同时保留 GitHub 公开更新域名', () {
      const raw =
          'GET https://alice:s3cr3t@komga.home.arpa:25600/api/v1/books/1 '
          'and smb://user:pass@192.168.1.10/Comics '
          'and https://github.com/njuwuyuxin/Yomu/releases/latest';
      final cleaned = LogSanitizer.sanitize(raw);

      expect(cleaned, isNot(contains('alice')));
      expect(cleaned, isNot(contains('s3cr3t')));
      expect(cleaned, isNot(contains('komga.home.arpa')));
      expect(cleaned, isNot(contains('192.168.1.10')));
      expect(
        cleaned,
        contains('https://<redacted-cred>@<redacted-host>/api/v1/books/1'),
      );
      expect(cleaned, contains('smb://<redacted-cred>@<redacted-host>/Comics'));
      expect(
        cleaned,
        contains('https://github.com/njuwuyuxin/Yomu/releases/latest'),
      );
    });

    test('替换 Authorization / X-API-Key / Cookie / Bearer / password 等凭据', () {
      const raw =
          'Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.payload\n'
          'X-API-Key: my-secret-key-999\n'
          'Cookie: SESSION=abcdef123456\n'
          '{"password":"hunter2","token":"tok_abc123"}';
      final cleaned = LogSanitizer.sanitize(raw);

      expect(cleaned, isNot(contains('eyJhbGci')));
      expect(cleaned, isNot(contains('my-secret-key-999')));
      expect(cleaned, isNot(contains('abcdef123456')));
      expect(cleaned, isNot(contains('hunter2')));
      expect(cleaned, isNot(contains('tok_abc123')));
      expect(cleaned, contains('Authorization: <redacted>'));
      expect(cleaned, contains('X-API-Key: <redacted>'));
      expect(cleaned, contains('"password":"<redacted>"'));
      expect(cleaned, contains('"token":"<redacted>"'));
    });

    test('脱敏内网/公网 IPv4 并保留 127.0.0.1 本地回环', () {
      const raw = 'LAN 192.168.31.88:25600 failed, loopback 127.0.0.1:8080 ok';
      final cleaned = LogSanitizer.sanitize(raw);

      expect(cleaned, isNot(contains('192.168.31.88')));
      expect(cleaned, contains('<redacted-ip>'));
      expect(cleaned, contains('127.0.0.1:8080'));
    });

    test('脱敏邮箱与本机桌面路径用户名', () {
      const raw =
          'user=reader@example.com '
          r'win=C:\Users\alice\Documents\comic.cbz '
          'mac=/Users/bob/Library/Application Support/yomu.db '
          'linux=/home/charlie/manga/vol1.cbz';
      final cleaned = LogSanitizer.sanitize(raw);

      expect(cleaned, isNot(contains('reader@example.com')));
      expect(cleaned, isNot(contains('alice')));
      expect(cleaned, isNot(contains('bob')));
      expect(cleaned, isNot(contains('charlie')));
      expect(cleaned, contains('<redacted-email>'));
      expect(
        cleaned,
        contains(r'C:\Users\<redacted-user>\Documents\comic.cbz'),
      );
      expect(cleaned, contains('/Users/<redacted-user>/Library/'));
      expect(cleaned, contains('/home/<redacted-user>/manga/vol1.cbz'));
    });

    test('extraSecrets 优先精确替换裸域名与自定义主机名', () {
      const raw =
          'Certificate mismatch on my-nas.internal (host my-nas.internal)';
      final cleaned = LogSanitizer.sanitize(
        raw,
        extraSecrets: const <String>['my-nas.internal', 'github.com'],
      );

      expect(cleaned, isNot(contains('my-nas.internal')));
      expect(cleaned, contains('<redacted-host>'));
    });

    test('脱敏 Android SAF content:// URI 与移动端存储路径', () {
      const raw =
          'open content://com.android.externalstorage.documents/tree/SD%3AManga/MySecretBook.cbz '
          'and /storage/emulated/0/Download/PrivateManga/vol01.cbz '
          'and /var/mobile/Containers/Data/Application/1234/Documents/Secret.pdf';
      final cleaned = LogSanitizer.sanitize(raw);

      expect(cleaned, isNot(contains('MySecretBook')));
      expect(cleaned, isNot(contains('PrivateManga')));
      expect(cleaned, isNot(contains('Secret.pdf')));
      expect(cleaned, contains('content://<redacted-uri>'));
      expect(cleaned, contains('/storage/emulated/<redacted-path>'));
      expect(cleaned, contains('/var/mobile/Containers/<redacted-path>'));
    });

    test('redactPath 与 redactLabel 在源头剥离书名与目录名并保留稳定指纹', () {
      final p1 = LogSanitizer.redactPath('私密收藏/进击的巨人/Vol01.cbz');
      final p2 = LogSanitizer.redactPath('私密收藏/进击的巨人/Vol01.cbz');
      final dir = LogSanitizer.redactPath('私密收藏/无扩展名目录');
      final label = LogSanitizer.redactLabel('家里群晖 NAS 漫画');

      expect(p1, equals(p2));
      expect(p1, startsWith('<path:.cbz#'));
      expect(p1, isNot(contains('私密收藏')));
      expect(p1, isNot(contains('Vol01')));
      expect(dir, startsWith('<path#'));
      expect(dir, isNot(contains('私密收藏')));
      expect(label, startsWith('<label#'));
      expect(label, isNot(contains('群晖')));
      expect(LogSanitizer.redactPath(''), '<empty-path>');
      expect(LogSanitizer.redactLabel(null), '<empty-label>');
    });

    test('describeError 针对 FileSystemException 剥离本地路径并保留错误码与扩展名指纹', () {
      const err = FileSystemException(
        'Cannot open file',
        '/storage/emulated/0/Comics/SecretSeries/Vol01.cbz',
        OSError('Permission denied', 13),
      );
      final desc = LogSanitizer.describeError(err);

      expect(desc, contains('FileSystemException('));
      expect(desc, contains('osError=13'));
      expect(desc, contains('path=<path:.cbz#'));
      expect(desc, isNot(contains('SecretSeries')));
      expect(desc, isNot(contains('Vol01')));
    });

    test(
      '脱敏 Android /data/data/<pkg>、/data/user/0 与 /data/user_de/0 私有目录路径',
      () {
        const raw =
            'open /data/data/site.yasai.yomu/app_flutter/local_comics/私密漫画.cbz '
            'and /data/user/0/site.yasai.yomu/cache/remote_staging/book.pdf '
            'and (/data/user_de/0/site.yasai.yomu/files/key.bin)';
        final cleaned = LogSanitizer.sanitize(raw);

        expect(cleaned, isNot(contains('site.yasai.yomu')));
        expect(cleaned, isNot(contains('私密漫画')));
        expect(cleaned, isNot(contains('book.pdf')));
        expect(cleaned, isNot(contains('key.bin')));
        expect(cleaned, contains('/data/data/<redacted-path>'));
        expect(cleaned, contains('/data/user/0/<redacted-path>'));
        expect(cleaned, contains('(/data/user_de/0/<redacted-path>)'));
      },
    );
  });
}
