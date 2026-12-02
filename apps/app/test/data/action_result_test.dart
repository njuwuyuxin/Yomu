import 'dart:io';

import 'package:drift/drift.dart' show DriftWrappedException;
import 'package:drift/native.dart' show SqliteException;
import 'package:flutter_test/flutter_test.dart';
import 'package:komga_api/komga_api.dart';
import 'package:yomu/src/data/action_result.dart';
import 'package:yomu/src/data/shelf_failure.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

void main() {
  group('ActionResult 与 mapToShelfFailure', () {
    test('ActionResult 三种密封态的便捷属性与模式匹配一致', () {
      const ActionResult<int> ok = ActionSuccess<int>(42);
      const ActionResult<int> cancelled = ActionCancelled<int>();
      const ActionResult<int> failed = ActionFailure<int>(NetworkFailure());

      expect(ok.isSuccess, isTrue);
      expect(ok.isCancelled, isFalse);
      expect(ok.isFailure, isFalse);
      expect(ok.valueOrNull, 42);
      expect(ok.failureOrNull, isNull);

      expect(cancelled.isSuccess, isFalse);
      expect(cancelled.isCancelled, isTrue);
      expect(cancelled.isFailure, isFalse);
      expect(cancelled.valueOrNull, isNull);
      expect(cancelled.failureOrNull, isNull);

      expect(failed.isSuccess, isFalse);
      expect(failed.isCancelled, isFalse);
      expect(failed.isFailure, isTrue);
      expect(failed.valueOrNull, isNull);
      expect(failed.failureOrNull, isA<NetworkFailure>());
    });

    test('mapToShelfFailure 精确翻译各类底层异常', () {
      expect(
        mapToShelfFailure(const NotFoundFailure()),
        isA<NotFoundFailure>(),
      );
      expect(
        mapToShelfFailure(const KomgaAuthError('expired')),
        isA<AuthFailure>(),
      );
      expect(
        mapToShelfFailure(const KomgaNetworkError('offline')),
        isA<NetworkFailure>(),
      );
      expect(
        mapToShelfFailure(const KomgaTlsError('cert changed')),
        isA<CertificateFailure>(),
      );
      expect(
        mapToShelfFailure(
          const ArchiveException(ArchiveErrorKind.encryptedArchive, 'locked'),
        ),
        isA<EncryptedArchiveFailure>(),
      );
      expect(
        mapToShelfFailure(
          const ArchiveException(ArchiveErrorKind.ioError, 'lost'),
          archiveIoFailure: const MountUnavailableFailure(),
        ),
        isA<MountUnavailableFailure>(),
      );
      expect(
        mapToShelfFailure(
          const ExternalRootException(
            ExternalRootErrorKind.permissionRevoked,
            'revoked',
          ),
        ),
        isA<PermissionDeniedFailure>(),
      );
      expect(
        mapToShelfFailure(
          const FileSystemException(
            'Cannot open file',
            '/missing.cbz',
            OSError('No such file', 2),
          ),
        ),
        isA<FileMissingFailure>(),
      );
      expect(
        mapToShelfFailure(
          const FileSystemException(
            'Access denied',
            '/secret.cbz',
            OSError('Permission denied', 13),
          ),
        ),
        isA<PermissionDeniedFailure>(),
      );
      expect(
        mapToShelfFailure(
          const FileSystemException(
            'Access denied on Windows',
            r'C:\locked.cbz',
            OSError('Access is denied', 5),
          ),
        ),
        isA<PermissionDeniedFailure>(),
      );
      expect(
        mapToShelfFailure(
          const FileSystemException(
            'Write failed',
            '/covers/a.webp',
            OSError('No space left on device', 28),
          ),
        ),
        isA<DiskFullFailure>(),
      );
      expect(
        mapToShelfFailure(
          const FileSystemException(
            'Write failed on Windows',
            r'C:\covers\a.webp',
            OSError('There is not enough space on the disk', 112),
          ),
        ),
        isA<DiskFullFailure>(),
      );
      expect(
        mapToShelfFailure(
          const FileSystemException(
            'Read-only filesystem',
            '/covers/a.webp',
            OSError('Read-only file system', 30),
          ),
        ),
        isA<StorageWriteFailure>(),
      );
      expect(
        mapToShelfFailure(
          SqliteException(
            extendedResultCode: 13,
            message: 'database or disk is full',
          ),
        ),
        isA<DiskFullFailure>(),
      );
      expect(
        mapToShelfFailure(
          SqliteException(
            extendedResultCode: 11,
            message: 'database disk image is malformed',
          ),
        ),
        isA<CorruptFileFailure>(),
      );
      expect(
        mapToShelfFailure(
          SqliteException(
            extendedResultCode: 8,
            message: 'attempt to write a readonly database',
          ),
        ),
        isA<PermissionDeniedFailure>(),
      );
      expect(
        mapToShelfFailure(
          SqliteException(extendedResultCode: 10, message: 'disk I/O error'),
        ),
        isA<StorageWriteFailure>(),
      );
      expect(
        mapToShelfFailure(
          DriftWrappedException(
            message: 'insert failed',
            cause: SqliteException(
              extendedResultCode: 13,
              message: 'database or disk is full',
            ),
          ),
        ),
        isA<DiskFullFailure>(),
      );
      expect(
        mapToShelfFailure(const FormatException('bad payload')),
        isA<UnexpectedFailure>(),
      );
    });

    test('guardAction 包装成功与 Exception，但绝不吞掉 Dart Error', () async {
      final ok = await guardAction<String>(() async => 'done', tag: 'test.ok');
      expect(ok, isA<ActionSuccess<String>>());
      expect(ok.valueOrNull, 'done');

      final shelfFail = await guardAction<void>(
        () async => throw const AuthFailure(),
        tag: 'test.auth',
      );
      expect(shelfFail.failureOrNull, isA<AuthFailure>());

      final ioFail = await guardAction<void>(
        () async => throw const FileSystemException(
          'gone',
          '/a.cbz',
          OSError('ENOENT', 2),
        ),
        tag: 'test.fs',
      );
      expect(ioFail.failureOrNull, isA<FileMissingFailure>());

      await expectLater(
        () => guardAction<void>(
          () async => throw StateError('programming bug'),
          tag: 'test.bug',
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
