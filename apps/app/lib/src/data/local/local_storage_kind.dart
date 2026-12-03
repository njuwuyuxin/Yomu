import 'package:yomu/src/data/local/external_folder_reader.dart';
import 'package:yomu/src/data/local/native_archive_reader.dart';
import 'package:yomu/src/data/local/native_pdf_reader.dart';
import 'package:yomu_local_archive/yomu_local_archive.dart';
import 'package:yomu_platform/yomu_platform.dart';

/// 本地受管沙盒与外部挂载书籍的存储格式枚举（P1-6 / ADR 0012）。
///
/// 收敛所有散落的 `storageKind == 'pdf' / 'cb7' / 'mobi' / 'ext_*' / 'remote_*'` 字符串分支，
/// 新增格式时由 `switch (kind)` 编译期保证阅读器与封面提取同步覆盖。
enum LocalStorageKind {
  zip('zip'),
  epub('epub'),
  mobi('mobi'),
  tar('tar'),
  folder('folder'),
  pdf('pdf'),
  cb7('cb7'),
  cbr('cbr'),
  extZip('ext_zip'),
  extEpub('ext_epub'),
  extMobi('ext_mobi'),
  extTar('ext_tar'),
  extFolder('ext_folder'),
  extPdf('ext_pdf'),
  extCb7('ext_cb7'),
  extCbr('ext_cbr'),
  safZip('saf_zip'),
  safEpub('saf_epub'),
  safMobi('saf_mobi'),
  safTar('saf_tar'),
  safPdf('saf_pdf'),
  remoteZip('remote_zip'),
  remoteEpub('remote_epub'),
  remoteMobi('remote_mobi'),
  remoteTar('remote_tar'),
  remoteFolder('remote_folder'),
  remotePdf('remote_pdf'),
  remoteCb7('remote_cb7'),
  remoteCbr('remote_cbr');

  const LocalStorageKind(this.wireValue);

  /// 持久化到 `local_books_rows.storage_kind` 的稳定字符串。
  final String wireValue;

  static final Map<String, LocalStorageKind> _byWire =
      <String, LocalStorageKind>{
        for (final value in values) value.wireValue: value,
      };

  /// 从数据库字段解析枚举；未知旧值温和回退 [LocalStorageKind.zip]。
  static LocalStorageKind parse(String raw) => _byWire[raw] ?? zip;

  /// 根据已打开的受管归档读取器推断存储种类。
  static LocalStorageKind forManagedReader(ComicArchiveReader reader) =>
      switch (reader) {
        NativePdfComicReader() => pdf,
        NativeArchiveComicReader(:final format) =>
          format == NativeArchiveFormat.sevenZip ? cb7 : cbr,
        EpubComicReader() => epub,
        MobiComicReader() => mobi,
        TarComicReader() => tar,
        FolderComicReader() => folder,
        ExternalFolderComicReader() => folder,
        _ => zip,
      };

  /// 根据外部读取器与挂载类型推断外部存储种类。
  ///
  /// [ExternalFolderComicReader] 必须单独列出：它和 [FolderComicReader] 是两个类，
  /// 漏判会落进 `_ => safZip/extZip`，把散图文件夹错存成 ZIP（打开时走压缩包管线）。
  static LocalStorageKind forExternalReader(
    ComicArchiveReader reader, {
    required bool useBridge,
    bool isRemote = false,
  }) {
    if (isRemote) {
      return switch (reader) {
        NativePdfComicReader() => remotePdf,
        NativeArchiveComicReader(:final format) =>
          format == NativeArchiveFormat.sevenZip ? remoteCb7 : remoteCbr,
        EpubComicReader() => remoteEpub,
        MobiComicReader() => remoteMobi,
        TarComicReader() => remoteTar,
        FolderComicReader() || ExternalFolderComicReader() => remoteFolder,
        _ => remoteZip,
      };
    }
    return switch (reader) {
      NativePdfComicReader() => useBridge ? safPdf : extPdf,
      NativeArchiveComicReader(:final format) =>
        format == NativeArchiveFormat.sevenZip ? extCb7 : extCbr,
      EpubComicReader() => useBridge ? safEpub : extEpub,
      MobiComicReader() => useBridge ? safMobi : extMobi,
      TarComicReader() => useBridge ? safTar : extTar,
      FolderComicReader() || ExternalFolderComicReader() => extFolder,
      _ => useBridge ? safZip : extZip,
    };
  }

  bool get isPdf =>
      this == pdf || this == extPdf || this == safPdf || this == remotePdf;

  bool get isSaf =>
      this == safZip ||
      this == safEpub ||
      this == safMobi ||
      this == safTar ||
      this == safPdf;

  bool get isRemote =>
      this == remoteZip ||
      this == remoteEpub ||
      this == remoteMobi ||
      this == remoteTar ||
      this == remoteFolder ||
      this == remotePdf ||
      this == remoteCb7 ||
      this == remoteCbr;
}
