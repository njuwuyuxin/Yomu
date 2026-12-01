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
  });
}
