import 'dart:typed_data';

/// 外部挂载目录的底层权限/协议介质类型（LMB-08 / ADR 0012）。
enum ExternalRootKind {
  androidSaf,
  iosBookmark,
  localDirectory,
  webdav,
  smb;

  /// 是否为网络远程挂载目录（WebDAV / SMB）。
  bool get isRemote => this == webdav || this == smb;

  /// 是否允许在挂载根目录写入 `.nomedia` 标记（仅本地 Android/普通目录；远程协议严格只读）。
  bool get supportsNomedia => this == androidSaf || this == localDirectory;

  /// 从持久化字符串解析挂载类型；未知旧值温和回退 [localDirectory]。
  static ExternalRootKind parse(String raw) => switch (raw) {
    'androidSaf' => androidSaf,
    'iosBookmark' => iosBookmark,
    'webdav' => webdav,
    'smb' => smb,
    _ => localDirectory,
  };
}

/// 外部挂载目录访问的结构化失败语义（用于防断网误删索引与向 UI 暴露可操作提示）。
enum ExternalRootErrorKind {
  networkUnreachable,
  authFailed,
  certificateUntrusted,
  permissionRevoked,
  notFound,
  cancelled,
  unsupported,
  ioError,
}

/// 外部挂载目录枚举/读取异常（`listTree` 遇到故障必须抛出而非返回空列表）。
final class ExternalRootException implements Exception {
  const ExternalRootException(this.kind, [this.message = '']);

  final ExternalRootErrorKind kind;
  final String message;

  @override
  String toString() => message.isEmpty
      ? 'ExternalRootException($kind)'
      : 'ExternalRootException($kind: $message)';
}

/// 已挂载的外部漫画根目录元数据。
final class MountedExternalRoot {
  const MountedExternalRoot({
    required this.id,
    required this.displayName,
    required this.uriOrBookmark,
    required this.kind,
    this.hasNomedia = false,
    this.permissionValid = true,
    this.configJson,
  });

  final String id;
  final String displayName;

  /// Android SAF `content://` 树 URI、iOS Security-Scoped Bookmark（Base64）、
  /// 普通路径或无密远程根 URI（如 `https://nas.local/comics`、`smb://192.168.1.10/Share/Comics`）。
  final String uriOrBookmark;
  final ExternalRootKind kind;
  final bool hasNomedia;
  final bool permissionValid;

  /// 可选非敏感连接配置 JSON（如主备地址、TOFU 证书指纹、SMB 共享名/端口/域）。
  final String? configJson;

  MountedExternalRoot copyWith({
    String? displayName,
    String? uriOrBookmark,
    ExternalRootKind? kind,
    bool? hasNomedia,
    bool? permissionValid,
    String? configJson,
  }) => MountedExternalRoot(
    id: id,
    displayName: displayName ?? this.displayName,
    uriOrBookmark: uriOrBookmark ?? this.uriOrBookmark,
    kind: kind ?? this.kind,
    hasNomedia: hasNomedia ?? this.hasNomedia,
    permissionValid: permissionValid ?? this.permissionValid,
    configJson: configJson ?? this.configJson,
  );
}

/// 外部目录树扫描出的单个条目（支持识别 iOS `.icloud` 云端占位文件与 WebDAV ETag）。
final class ExternalTreeEntry {
  const ExternalTreeEntry({
    required this.uri,
    required this.relativePath,
    required this.name,
    required this.isDirectory,
    this.sizeBytes = 0,
    this.lastModifiedMs = 0,
    this.isCloudPlaceholder = false,
    this.etag,
  });

  final String uri;
  final String relativePath;
  final String name;
  final bool isDirectory;
  final int sizeBytes;
  final int lastModifiedMs;
  final bool isCloudPlaceholder;

  /// WebDAV 等远程协议返回的实体标签（用于增量扫描精确判重）。
  final String? etag;
}

/// 外部目录原位挂载与随机字节读取平台桥接（LMB-08 / ADR 0012）。
abstract interface class ExternalRootsBridge {
  /// 拉起系统目录选择器（Android SAF / iOS Folder Picker）并持久化授权；取消返回 `null`。
  Future<MountedExternalRoot?> pickDirectory();

  /// 递归枚举挂载根目录下的文件与目录条目（跳过隐藏项，感知 `.nomedia` 与 `.icloud`）。
  ///
  /// 遇到网络不可达、认证失效、权限撤销或取消时必须抛出 [ExternalRootException]，
  /// 严禁返回空列表以免触发增量扫描器误删已有书库索引。
  Future<List<ExternalTreeEntry>> listTree(MountedExternalRoot root);

  /// 校验持久化授权或远程连接是否依然有效。
  Future<bool> checkPermission(MountedExternalRoot root);

  /// 在挂载根目录下确保存在 `.nomedia` 标记文件（仅本地目录；远程目录恒返回 `false`）。
  Future<bool> ensureNomedia(MountedExternalRoot root);

  /// 原位读取外部文件总字节数（零拷贝，用于构建 `RandomAccessByteSource`）。
  Future<int?> fileLength(String uri, {MountedExternalRoot? root});

  /// 原位读取外部文件 `[offset, offset + length)` 区间字节（零拷贝随机访问）。
  Future<Uint8List?> readFileRange(
    String uri,
    int offset,
    int length, {
    MountedExternalRoot? root,
  });

  /// iOS iCloud 占位文件触发按需下载；其余平台返回 `false`。
  Future<bool> triggerCloudDownload(String uri, {MountedExternalRoot? root});

  /// 卸载目录时释放持久化权限或关闭远程连接池。
  Future<void> releasePermission(MountedExternalRoot root);
}
