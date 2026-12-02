# ADR 0014: 敏感凭据存储采用 `flutter_secure_storage` 与安全边界约束

- **状态**：已采纳（补记，2026-12-02；自初期认证实现沿用并扩展至网盘挂载与加密归档密码）
- **关联 ADR**：`ADR 0001`、`ADR 0009`、`ADR 0012`、`ADR 0013`
- **相关代码**：
  - `apps/app/lib/src/data/secure_storage.dart`
  - `apps/app/lib/src/session/server_store.dart`
  - `apps/app/lib/src/data/remote_mount/mount_credential_store.dart`
  - `apps/app/lib/src/data/local/archive_password_store.dart`
  - `apps/app/lib/src/data/settings_store.dart`、`reader_prefs_store.dart`、`update_prefs_store.dart`

## 背景

应用需要持久化多类敏感凭据：

1. **Komga 服务器凭据**：客户端专属 API Key（账号密码模式在登录后立刻换取可吊销 API Key，**绝不落盘保存账号密码**）以及自签名证书的 TOFU SHA-256 指纹（`ServerStore`）；
2. **网盘/局域网挂载凭据**：WebDAV（Basic/Digest）与 SMBv2/v3（NTLMv2）的账号密码（`MountCredentialStore`，ADR 0012）；
3. **加密压缩包解压密码**：按书籍 ID 保存的解密密码与用户常用密码词典（`ArchivePasswordStore`，ADR 0009）。

这些凭据如果明文写入 SQLite（`komga_native.sqlite` / `local_catalog.sqlite`）或普通 `SharedPreferences`，在设备备份、root 排查或日志导出场景下均存在极高的凭据泄漏面。

## 决策

引入 **`flutter_secure_storage` (`^11.2.0`)**，统一经由 `createAppSecureStorage()` 封装系统级硬件/钥匙串加密存储（Android Keystore + EncryptedSharedPreferences/AES-GCM、iOS Keychain），并确立以下安全边界：

1. **统一工厂与换机容错（`secure_storage.dart`）**：
   - 全仓统一通过 `createAppSecureStorage()` 构造实例，Android 端显式开启 `AndroidOptions(resetOnError: true)`：当系统备份迁移、换机恢复或 Keystore 密钥失效触发 `BadPaddingException` 等解密异常时，自动清除损坏条目并降级恢复，防止应用永久卡死在启动或读取失败。
2. **凭据与业务数据库严格物理隔离**：
   - 所有 API Key、WebDAV/SMB 账号密码与加密压缩包密码**只能**写入 `flutter_secure_storage`，**严禁**以明文或 `user:pass@host` URL 形式写入 SQLite（`stripUriUserInfo` 在写入 `LocalMountedRootsRows` 前强制剥离）；
   - 删除服务器、卸载挂载根或删书回滚时，必须在对应清理流程中同步调用 `delete(...)` 清除钥匙串条目（见 `MountCredentialStore.delete`、`local_import_cleanup.dart`）。
3. **偏好备份与诊断日志零凭据外泄**：
   - 剪贴板偏好导出（`PrefsBackup`）与诊断日志导出（`DiagnosticReportService` + `LogSanitizer`）严格不包含任何钥匙串凭据。
4. **轻量偏好存储的存量边界**：
   - 应用设置（`SettingsStore`）、阅读器偏好（`ReaderPrefsStore`）与更新偏好（`UpdatePrefsStore`）当前出于"不额外引入 `shared_preferences` 依赖"的考量（见 `docs/reader.md`）亦复用 `flutter_secure_storage` 存小型 JSON，并逐字段容错；但明确**禁止**将大体积业务列表、书架索引或图片缓存写入 `flutter_secure_storage`。
5. **可离线单测契约**：
   - `MountCredentialStore.inMemory(...)` 等存储封装提供纯内存构造器，保证单元与 Widget 测试无需原生插件通道即可覆盖读写、回滚与清理路径。

## 理由

- **跨平台系统级密钥托管**：直接依托 Android Keystore 与 iOS Keychain，避免在 Dart 层自研对称加密与密钥派生，消除硬编码密钥风险；
- **零额外原生维护负担**：仓库仅在 Windows/Ubuntu 常规 CI 与 macOS 构建机运行，成熟的官方社区插件免去了两端手写 Keystore/Keychain MethodChannel 与迁移兼容代码；
- **换机与损坏自愈**：`resetOnError: true` 与各 Store 的 `MissingPluginException` / `PlatformException` / `FormatException` 容错兜底，确保钥匙串异常只触发重新认证而非启动崩溃。

## 权衡与风险

- 新增第三方依赖树（`flutter_secure_storage` 及平台实现包）；
- Android 上若用户清除系统锁屏或系统备份还原不带 Keystore 密钥，`resetOnError: true` 会清空加密存储，用户需重新输入服务器 API Key / 网盘密码（属于安全优先下的可接受权衡）；
- 轻量偏好 JSON 复用了加密存储，若未来偏好体积明显膨胀或需要跨 Isolate 同步读取，应另行评估是否迁移至独立非敏感存储。

## 验证

- `apps/app/test/settings_persistence_test.dart`：偏好持久化与损坏 key 容错恢复；
- `apps/app/test/local/local_import_rollback_test.dart`：导入失败回滚同步清理钥匙串密码；
- `apps/app/test/data/remote_mount/`：验证 `MountCredentialStore` 按 `rootId` 隔离存取与 `stripUriUserInfo` 零明文落库。
