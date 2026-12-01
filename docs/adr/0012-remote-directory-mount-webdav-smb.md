# ADR 0012: 网盘/局域网外部目录挂载（WebDAV & SMB）架构与原生依赖选型

- **状态**：已采纳（2026-11-30）
- **关联需求**：`LMB-17`（WebDAV）、`LMB-18`（SMB v2/v3），详见 [remote-mount-plan-2026-11.md](../remote-mount-plan-2026-11.md)

## 背景

用户希望将自建 NAS 或网盘网关（如群晖/威联通/Windows 共享/Samba/Alist/OpenList/Nextcloud/坚果云）上的漫画目录通过 **WebDAV** 与 **SMB** 直接挂载进 Yomu，并要求**挂载网盘外部目录的效果与挂载本地外部目录保持一致**（系列聚合、文件夹树、增量扫描、元数据与封面、原位流式阅读、只读安全卸载）。

在此需求上有三个关键架构决策需要固化：
1. 网盘挂载目录归属「外部挂载根（`ExternalRootKind`）」还是新建独立远程源（`SourceKind`）？
2. WebDAV 与 SMB 协议分别采用纯 Dart 还是平台原生依赖？
3. 面对远程网络不可达、非 Range 友好格式（`PDF / CBR / CB7`）与高 RTT，如何保证既不丢数据又流畅？

## 决策

### 1. 统一归入外部挂载根目录体系（`ExternalRootKind`）

- 扩展 `ExternalRootKind` 增加 `webdav` 与 `smb`，与 `androidSaf` / `iosBookmark` / `localDirectory` 并列存储于 `LocalMountedRootsRows`；
- 非敏感连接元数据（主备地址、证书指纹、共享名、路径、端口、域）以 JSON 存于 `LocalMountedRootsRows.configJson`，账号密码仅加密存于系统钥匙串（`MountCredentialStore`），**绝不以明文或 `user:pass@` URL 写入 SQLite**；
- 协议只读：绝不向 WebDAV / SMB 发起写入、删除或 `.nomedia` 创建操作；卸载仅删除本机索引、缩略图、页缓存与钥匙串凭据。
- **挂载根身份 = 协议 + 外部引用（URI / 路径）**：同一目录再次选择挂载时复用既有根 id（扫描、阅读进度、文件夹树都挂在它上面），并清理历史遗留的重复行及其索引；列表按该身份去重。否则同一目录会被显示两次，卸载其中一行后另一行仍会残留成"幽灵行"。

### 2. 协议实现选型：WebDAV 纯 Dart 零新增依赖；SMB 走统一 `yomu/smb` 平台通道

- **WebDAV**：基于 workspace 既有 `dio` + `crypto` + `TlsTrust` 纯 Dart 实现（零新增第三方包），覆盖 `PROPFIND Depth: 1` BFS 遍历、无认证 / Basic / Digest（MD5 & SHA-256）、自签名 HTTPS TOFU 指纹固定、跨源 302 剥离 `Authorization` 并保留 `Range`、`206 Partial Content` 防爆校验及主备双地址自动切换。
- **SMB（v2 / v3）**：在 `packages/yomu_platform` 定义平台通道 `SmbBridge`（`yomu/smb`），遵循 ADR 0010 的「纯 JVM / 零 CocoaPods 膨胀」路线：
  - **Android 端**：Gradle 引入 `com.hierynomus:smbj`（Apache-2.0，纯 JVM 字节码，零 NDK `.so` 增量），显式限定 SMB 2.0.2 ~ 3.1.1（禁用 SMBv1），按 `rootId` 管理连接池与断线自动重连；
  - **iOS 端**：在 `AppDelegate.swift` 注册 `SmbBridgePlugin` 保持零 CocoaPods 依赖确保 macOS CI 编译稳定；同时支持用户通过 iOS 系统 `Files.app` 原生 SMB 挂载（既有 `iosBookmark` 零依赖直通），并为后续按需集成 SwiftPM SMB2/3 模块预留稳定通道契约。

### 3. 数据安全与网络流式性能兜底

- **断网防误删**：`ExternalRootsBridge.listTree` 遇到网络不可达、认证失败、证书变更或用户取消时，必须抛出结构化 `ExternalRootException` 而非返回空列表；`ExternalDirectoryScanner` 仅在列表完整成功时才执行「清理已删除书籍索引」。
- **低 RTT 与缓存**：在 `yomu_local_archive` 提供纯 Dart `BufferedRangeByteSource`（128 KB 块对齐 LRU 缓冲与连续读合并），配合 `LocalReaderRepository` 的可再生磁盘 LRU 页缓存，减少网络往返并消除回翻卡顿。
- **格式分层**：
  - `CBZ / ZIP / EPUB / CBT / TAR` 与散图文件夹（`ExternalFolderComicReader`）全部零整包下载按需流式读取；
  - `PDF / CBR / CB7` 扫描期轻量建索引（零下载），阅读打开时通过 `RemoteStagingCache`（LRU 暂存目录）按需流式下载并回填页索引与封面。

## 后果

- 挂载 WebDAV / SMB 目录后，系列视图、文件夹树、搜索、收藏集、元数据编辑、书签与阅读统计均与本地外部目录 100% 一致；
- Android 端可原生直连 SMBv2/v3 局域网共享与任意 WebDAV 服务器；iOS 端原生支持全功能 WebDAV（含 Alist/OpenList/NAS）并保留 `yomu/smb` 通道扩展能力；
- 新增依赖仅限 Android Gradle 侧 `com.hierynomus:smbj`（Apache-2.0），不引入任何 pub.dev 第三方包，不破坏 Windows / Ubuntu / macOS 三端 CI。
