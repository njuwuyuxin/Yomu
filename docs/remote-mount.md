# 网盘与局域网外部目录挂载（WebDAV & SMB）

> 适用范围：WebDAV（NAS / Alist / OpenList / Nextcloud / 坚果云等）与 SMB v2/v3（Windows 共享 / Samba / 群晖 / 威联通等）原位挂载。
> 关联决策：[ADR 0012](adr/0012-remote-directory-mount-webdav-smb.md)、[ADR 0014](adr/0014-secure-credential-storage-boundary.md)、[本地/挂载失败语义](local-error-handling.md)、[离线与缓存](offline-cache.md)。

## 架构定位

WebDAV（`ExternalRootKind.webdav`）与 SMB（`ExternalRootKind.smb`）统一接入「外部目录原位挂载」体系，而非新建一套平行的远程内容源：

```text
MountedExternalRoot (LocalMountedRootsRows, local_catalog.sqlite)
  ├─ configJson（非敏感：主备地址、共享名、路径、TOFU 指纹）
  └─ MountCredentialStore（敏感：username/password → 系统钥匙串，按 rootId 隔离）
        │
        ▼
CompositeExternalRootsBridge（按 ExternalRootKind 透明路由）
  ├─ local  → ChannelExternalRootsBridge（Android SAF / iOS Bookmark / 本地目录）
  ├─ webdav → WebDavMountBridge（纯 Dart：dio + Digest/Basic + TOFU + 302 去 Auth）
  └─ smb    → SmbMountBridge → SmbBridge（yomu/smb 通道；Android 为纯 JVM smbj）
        │
        ▼
ExternalDirectoryScanner ──→ LocalCatalogDatabase (local_catalog.sqlite)
LocalReaderRepository    ──→ BufferedRangeByteSource / RemotePageDiskCache / RemoteStagingCache
```

因此挂载后的网盘/NAS 目录与本地外部目录拥有 **100% 一致** 的书架体验：
- 归入本机书库的「系列聚合」与「文件夹树」双模视图，挂载根目录直接作为顶层节点；
- 自动支持 `ComicInfo.xml`、侧车封面、自定义封面、元数据编辑、系列合并/拆分、本地收藏集/阅读列表、书签、跨源「正在读」与阅读热力图；
- **严格只读**：绝不向 WebDAV 或 SMB 发起写入、删除、重命名或 `.nomedia` 创建请求；卸载仅清理本机数据库索引、缩略图、页缓存、暂存区与钥匙串凭据。

## 协议实现与运行时行为

### WebDAV（纯 Dart，零新增依赖）

- **目录遍历**：强制 `PROPFIND Depth: 1` 广度优先遍历，最大递归深度 **64** 层；超过上限抛出 `ExternalRootErrorKind.treeIncomplete` 而不静默截断。
- **认证**：支持匿名、HTTP Basic 与 HTTP Digest（MD5 / SHA-256）。
- **跨源重定向安全**：处理 Alist / OpenList 等 301/302/307/308 网盘直链跳转时，跨源自动剥离 `Authorization` 头并保留 `Range` 头，防止凭据泄露给第三方对象存储。
- **206 防爆校验**：发起 `Range` 请求时校验返回 `206 Partial Content`，防止不支持 Range 的网关回吐 `200 OK` 整包引发 OOM。
- **HTTPS 自签名证书**：复用既有 `TlsTrust` 与 TOFU 证书指纹确认流程，主地址与备用地址可分别固定各自 SHA-256 指纹。
- **主备双地址自动切换**：支持为同一挂载配置内网主地址（如 `http://192.168.1.10:8080/dav`）与外网备用地址（如 `https://nas.example.com/webdav`），主地址快速探测失败后自动回退备用地址；切换时完整重写协议、主机、端口（切往默认 80/443 端口时清除旧端口）与 base path 前缀。

### SMB v2 / v3（`yomu/smb` 平台通道）

- **协议限制**：显式限定 **SMB 2.0.2 ~ 3.1.1**，禁用不安全的 SMBv1；支持匿名、Guest、账号密码与可选域（NTLMv2）以及自定义端口。
- **Android 端**：`SmbBridgeHandler.kt` 基于 `com.hierynomus:smbj`（Apache-2.0，纯 JVM，零 NDK `.so` 增量）实现，按 `rootId` 维护连接池、空闲回收与断线自动重连；支持枚举共享列表（`listShares`）与逐级目录选择；递归遍历深度上限 64 层，触达上限时显式返回 `complete = false, depthLimited = true` 并经 `SmbMountBridge`（`ExternalTreeListingBridge`）上报，避免把截断目录误判为已删除。
- **iOS 端**：保留稳定 `yomu/smb` 通道插件桩（`SmbBridgePlugin.swift`）保持零 CocoaPods 膨胀；同时可直接经由系统 `Files.app` 原生 SMB 挂载配合 `iosBookmark` 无缝读取。

## 流式阅读、两级缓存与离线转存

| 漫画格式 | 扫描期网络开销 | 阅读期读取方式 | 本地缓存策略 |
|---|---|---|---|
| `CBZ / ZIP / EPUB / MOBI / CBT / TAR` | 仅读元数据与封面（Range 按需） | `RandomAccessByteSource` + `BufferedRangeByteSource`（128 KB 块对齐 LRU + 连续读合并）零整包下载直开 | 页图写入 `RemotePageDiskCache`（复用 `komga_cache.sqlite` 256 MB 被动 LRU，`scope = remote_mount:<rootId>`） |
| 散图文件夹 | 仅枚举目录与首张封面 | `ExternalFolderComicReader` 逐页按需拉取 | 同上，`RemotePageDiskCache` 按根隔离 |
| `PDF / CBR / CB7` | 轻量建索引（**零文件下载**） | 首次打开时流式暂存至 `RemoteStagingCache`（`<ApplicationCache>/remote_staging/`，默认 512 MB LRU）并回填页数与封面 | 复用暂存文件 + 设置页「清空离线内容」与卸载挂载根同步释放 |

- **单册转存本机离线**：长按远程挂载书籍可触发 `RemoteBookOfflineSaver` 将归档或散图完整导入受管沙盒，彻底脱离网络依赖。

## 数据安全与防误删约束

1. **凭据隔离**：`WebDavMountConfig` / `SmbMountConfig` 仅把非敏感连接配置写入 `LocalMountedRootsRows.configJson`，并通过 `stripUriUserInfo` 剥离 URL 凭据；账号密码仅存于 `MountCredentialStore`（ADR 0014）。
2. **挂载根身份去重**：身份由 `(ExternalRootKind, uriOrBookmark)` 唯一确定；重复挂载同一目录复用既有 `rootId`（保留进度与文件夹树），卸载同步清理索引、页缓存、暂存区与凭据。
3. **断网与不完整枚举绝不误删**：`listTree` 遇到断网、认证失效、证书变更、超深度限制或用户取消时，抛出 `ExternalRootException` 或返回 `complete == false`；`ExternalDirectoryScanner` 仅在授权有效且目录树完整枚举时才清理远端已移除书籍的索引（详见 [local-error-handling.md](local-error-handling.md)）。
4. **并发与取消**：增量扫描支持 `ScanCancellationToken` 随时取消、有界并发读取与逐本落库断点续扫。
5. **日志脱敏**：扫描控制器与索引器写入 `AppLogger` 时不记录明文 `root.displayName` 或原始漫画路径，改用 `rootId`、`kind` 与 `LogSanitizer.redactPath(...)`；诊断导出时还将已挂载根的显示名与主机名纳入 `extraSecrets` 二次擦除。

## 实现地图

| 位置 | 职责 |
|---|---|
| `apps/app/lib/src/data/remote_mount/remote_mount_config.dart` | `MountCredentials`、`WebDavMountConfig`、`SmbMountConfig` 与 `stripUriUserInfo` |
| `apps/app/lib/src/data/remote_mount/mount_credential_store.dart` | 基于 `flutter_secure_storage` 的按 `rootId` 凭据存储与内存测试实现 |
| `apps/app/lib/src/data/remote_mount/composite_external_roots_bridge.dart` | 按 `ExternalRootKind` 路由到本地 / WebDAV / SMB 桥接 |
| `apps/app/lib/src/data/remote_mount/webdav/` | `WebDavClient`、`WebDavTransport`、`WebDavDigestAuth`、`WebDavXmlParser`、`WebDavMountBridge` |
| `apps/app/lib/src/data/remote_mount/smb/smb_mount_bridge.dart` | SMB 挂载桥接，经 `yomu_platform` 的 `SmbBridge` 对接原生通道 |
| `apps/app/lib/src/data/remote_mount/remote_page_disk_cache.dart` | 复用 `HttpCacheDatabase` 的远程页图磁盘 LRU 缓存 |
| `apps/app/lib/src/data/remote_mount/remote_staging_cache.dart` | 非 Range 归档（`PDF/CBR/CB7`）按需流式暂存区（512 MB LRU） |
| `apps/app/lib/src/data/remote_mount/remote_book_offline_saver.dart` | 远程单册转存至受管本地沙盒 |
| `packages/yomu_local_archive/lib/src/buffered_range_byte_source.dart` | 128 KB 块对齐 LRU 随机读缓冲与连续读合并 |
| `packages/yomu_platform/lib/src/smb_bridge.dart` | `yomu/smb` 平台通道抽象契约 |
| `apps/app/android/.../SmbBridgeHandler.kt` | Android 原生 `smbj` SMBv2/v3 客户端实现 |

## 相关测试

- `apps/app/test/data/remote_mount/`：WebDAV 协议栈（XML 解析、Basic/Digest、302 剥离 Auth、206 防爆、主备切换）、SMB 桥接、`RemoteStagingCache`、`RemotePageDiskCache`、`RemoteBookOfflineSaver`；
- `apps/app/test/data/external_scan_safety_test.dart`：断网 / 不完整枚举不误删旧索引；
- `apps/app/test/providers/scan_and_wifi_error_sanitization_test.dart`：扫描错误结构化状态与日志脱敏；
- `packages/yomu_local_archive/test/buffered_range_byte_source_test.dart`：128 KB 块缓存命中、LRU 淘汰与连续读合并。
