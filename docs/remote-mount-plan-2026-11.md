# 网盘/局域网挂载目录（WebDAV & SMB）开发计划（2026-11）

> **关联 ADR**：[ADR 0012: 网盘外部目录挂载架构与 SMB 原生桥接选型](adr/0012-remote-directory-mount-webdav-smb.md)
> **关联需求**：`LMB-17`（WebDAV 远程目录挂载与 ZIP Range 流式直读）、`LMB-18`（SMB v2/v3 局域网共享挂载与流式阅读），见 [local-manga-phase2-backlog-2026-11.md](local-manga-phase2-backlog-2026-11.md)
> **工程红线（遵循 `AGENTS.md`）**：非生成生产 `.dart` 文件 ≤ 350 行、单类 ≤ 300 行、零 `dynamic`、零裸 `catch (_)`；纯 Dart 包不引入 Flutter/Dio/Drift；每完成一项即跑本地门禁并推送远端触发 CI，全部完成后执行全量回归与模拟器实操验证。

---

## 1. 核心目标与架构定位

将 **WebDAV** 与 **SMB（v2/v3）** 远程目录直接作为新的外部挂载根目录种类（`ExternalRootKind.webdav` / `ExternalRootKind.smb`）接入现有的「外部目录原位挂载」体系（`LocalMountedRootsRows` → `ExternalRootsBridge` → `ExternalDirectoryScanner` → `LocalLibraryRepository` / `LocalReaderRepository` / `LocalFolderTree`），使挂载网盘目录与挂载本地外部目录（Android SAF / iOS Bookmark）的体验保持高度一致：

- **同一套书架与浏览体验**：自动进入本机书库「系列聚合」与「文件夹树」双模视图，挂载根目录名称直接作为顶层文件夹节点；
- **同一套编目与元数据处理**：`ComicInfo.xml`、侧车封面 `cover.jpg`、系列合并/拆分、编辑元数据、自定义封面、本地收藏集/阅读列表、书签、跨源「正在读」与阅读热力图全部无缝复用；
- **同一套增量扫描与安全卸载**：按 `(mountRootId, sourceRelativePath, sizeBytes, sourceModifiedMs/sourceEtag)` 差量比对，保留 `bookId` 不丢阅读进度；卸载仅清理本机数据库索引、缩略图、页缓存与钥匙串凭据，**绝不删除或修改网盘源文件**；
- **零整包下载直开流式阅读**：`CBZ / ZIP / EPUB / CBT / TAR` 与散图文件夹通过 `RandomAccessByteSource`（HTTP `Range` / SMB2 Offset Read）+ `BufferedRangeByteSource` + 本地磁盘页缓存实现秒开与流畅翻页；`PDF / CBR / CB7` 扫描期零下载、打开期按需流式暂存到本地 LRU 缓存区。

---

## 2. 范围界定：做什么 vs 明确不做

### 2.1 做什么（In Scope）

1. **WebDAV（RFC 4918）**：
   - 纯 Dart 零新增依赖实现（复用 workspace 现有 `dio`、`crypto` 与 `TlsTrust`）；
   - 支持匿名 / HTTP Basic / HTTP Digest（MD5 & SHA-256）；
   - 自签名 HTTPS 证书 **TOFU 指纹固定**（复用既有 `TlsTrust` + `CertificatePrompt`）；
   - 强制 `PROPFIND Depth: 1` BFS 遍历 + 最大深度保护（兼容 Alist / OpenList / Nextcloud / 群晖 / 威联通 / 坚果云 / Nginx / Caddy）；
   - 跨源 `301/302/307/308` 重定向自动剥离 `Authorization` 头并保留 `Range` 头（完美兼容 Alist/OpenList 302 直链）；
   - `206 Partial Content` 严格校验防 200 整包 OOM；
   - **内外网双地址自动切换**（主地址 1.5s 快速探测失败自动切换备用地址）。
2. **SMB（SMBv2 / SMBv3）**：
   - 经 `packages/yomu_platform` 统一平台通道 `yomu/smb`（`SmbBridge`）封装原生实现；
   - 支持 SMB 2.0.2 ~ 3.1.1（严禁 SMBv1）、匿名/Guest/账号密码/可选域（NTLMv2）、自定义端口、共享列表枚举（`listShares`）与可视化目录点选；
   - Android 端接入纯 JVM 依赖 `com.hierynomus:smbj`（Apache-2.0，零 NDK `.so` 体积膨胀），内置连接池、空闲回收与断线自动重连；
   - iOS 端通过 Swift 实现统一 `yomu/smb` 通道并更新 `Info.plist` 局域网权限说明，保证 macOS CI 编译通过。
3. **统一外部挂载能力增强**：
   - 断网/认证失败/取消扫描时抛出 `ExternalRootException`，**绝不触发删除旧索引**；
   - 扫描器支持 `ScanCancellationToken`、有界并发（默认 3）与逐本落库断点续扫；
   - `BufferedRangeByteSource`（128 KB 块对齐 LRU 缓冲 + 合并读）降低网络 RTT；
   - 远程页图本地磁盘 LRU 缓存（可再生缓存空间，支持清理）；
   - 远程 `PDF / CBR / CB7` 扫描期轻量索引 + 打开期 `RemoteStagingCache` 按需暂存；
   - 散图文件夹原位挂载读取（`ExternalFolderComicReader`，本地与网盘外部挂载统一受益）；
   - 远程挂载书籍按需「导入到本机离线保存」与连接凭据编辑。

### 2.2 明确不做（Out of Scope）

- 任何远程写操作（上传、删除、重命名、写 `.nomedia`、写回 `ComicInfo.xml`）
- SMBv1 协议（安全风险）
- 国内商业网盘私有 SDK 直连（统一经 Alist/OpenList 等 WebDAV 网关接入）
- 进度反向同步回 WebDAV / SMB（跨设备同步归属 Komga 协议）
- 后台静默定时轮询扫描（保持手动触发刷新）
- 桌面端原生 SMB 插件（可执行目标仅 Android / iOS）
- NFS / FTP / SFTP / S3 协议

---

## 3. 分阶段任务清单

| 阶段 | 任务 ID | 任务内容 | 状态 |
|---|---|---|---|
| **Phase 0** | `RM-00` | 落盘开发计划与 ADR 0012 | [x] |
| **Phase 0** | `RM-01` | `yomu_platform` 扩展 `ExternalRootKind.webdav/smb`、`ExternalRootException`；`yomu_local_archive` 新增 `BufferedRangeByteSource` 及单测 | [x] |
| **Phase 0** | `RM-02` | DB v7→v8（`configJson` / `sourceEtag`）、`MountCredentialStore`、`LocalStorageKind` 远程枚举、`ExternalDirectoryScanner` 防断网误删 + 取消 + 有界并发、`CompositeExternalRootsBridge` | [x] |
| **Phase 1** | `RM-03` | WebDAV 纯 Dart 协议栈（XML 解析、Basic/Digest、302 跨源去 Auth、206 校验、TOFU、主备双地址）+ `WebDavMountBridge` + 本地 Mock WebDAV 集成测试 | [x] |
| **Phase 1** | `RM-04` | 远程页图本地磁盘 LRU 缓存（`RemotePageDiskCache`）接入 `LocalReaderRepository` 与清理联动 | [x] |
| **Phase 1** | `RM-05` | 网络挂载配置页、通用远程目录浏览器、`LocalLibraryCenterScreen` / `LocalMountedRootTile` 适配、中英 i18n、Widget 与黄金图测试 | [x] |
| **Phase 2** | `RM-06` | `SmbBridge` 抽象 + Android `smbj` 原生实现（`SmbBridgeHandler.kt` + ProGuard）+ `SmbMountBridge` Dart 适配与单测 | [x] |
| **Phase 2** | `RM-07` | iOS `SmbBridgePlugin.swift` + `Info.plist` + SMB 配置与共享/目录点选 UI 与测试 | [x] |
| **Phase 3** | `RM-08` | 远程 `PDF / CBR / CB7` 扫描期轻量索引 + `RemoteStagingCache` 按需暂存与回填 | [x] |
| **Phase 3** | `RM-09` | 散图文件夹原位挂载阅读器 `ExternalFolderComicReader`（本地 + 网盘外部挂载统一支持） | [x] |
| **Phase 3** | `RM-10` | 远程挂载书按需「导入到本机离线保存」、文件夹树/详情角标与凭据过期快捷修复、文档同步与全量回归验证 | [x] |
| **Phase 3** | `ERR-01` | 本地/挂载失败语义细分（文件丢失 / 授权失效 / 挂载掉线 / 损坏 / 格式不支持 / 无图片页 / 解码失败）、扫描不完整不清理索引、WebDAV/SMB 深度上限 64、扫描与读页线程分离；见 [local-error-handling.md](local-error-handling.md) | [x] |
