# ADR 0017: iOS 端 CBR / CB7 原生解码桥方案（提案）

- **状态**：提案（未实施；阻塞于 macOS 构建/验证环境）
- **关联文档**：ADR 0010（Android 原生归档桥）、ADR 0016（Android RAR5）、[docs/local-archive-formats.md](../local-archive-formats.md)
- **相关代码**：
  - `apps/app/ios/Runner/SceneDelegate.swift`（`NativeArchiveBridgePlugin` 占位实现）
  - `apps/app/ios/Runner.xcodeproj/project.pbxproj`（SPM 本地包 `FlutterGeneratedPluginSwiftPackage`）
  - `packages/yomu_platform/lib/src/native_archive.dart`（桥协议）
  - `packages/yomu_local_archive/lib/src/solid_window_cache.dart`（固实包窗口缓存，已与平台无关）

## 背景

iOS 端 `yomu/native_archive` 通道目前对 `listEntries` / `extractEntry` / `extractWindow` 一律返回
`UNSUPPORTED`，因此 `.cbr` / `.cb7` 在 iOS 上既不能导入也不能阅读。Android 侧已用 junrar 8.1.2 +
commons-compress 覆盖 RAR4/RAR5/7z（ADR 0016），两端能力不对称。

约束：
- iOS 工程是 **Swift Package Manager** 形态（Runner 引用本地 `Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage`），
  没有 `Podfile`；引入原生库需要 Xcode 工程级改动。
- 本仓库开发环境为 Windows，**无法编译、运行或验证任何 iOS 原生改动**；`build-ios.yml` 是唯一的 iOS 编译门禁。
- 目标部署版本：iOS 15.0。

## 候选方案

| 方案 | 覆盖 | 许可 | 集成成本 | 风险 |
|---|---|---|---|---|
| **A. 自建静态 `libarchive.xcframework`** | RAR4 / RAR5 / 7z / ZIP | BSD-2（libarchive） | 一次 macOS 构建脚本 + 二进制入库；单桥接 | xcframework 体积需实测；需确认 RAR5 固实/分卷边界 |
| **B. UnrarKit + PLzmaSDK** | RAR4 / RAR5（UnrarKit）；7z（PLzmaSDK） | UnrarKit podspec 声明 BSD（内置 UnRAR 源码，许可证限制"不得用于开发 RAR 兼容压缩器"）；PLzmaSDK 许可需在 Mac 上核准 | 两个依赖、两套 API；需给当前 SPM 工程加 CocoaPods | 依赖版本/模块集成不确定；两套错误语义要分别映射 |
| **C. 维持不支持** | — | — | 0 | 功能缺口持续；已用 iOS 专属文案如实说明（见下） |

关键事实（本 ADR 已核实）：
- libarchive 自 **3.4.0** 起提供 RAR 5.0 读取支持（<https://github.com/libarchive/libarchive/releases/tag/v3.4.0>）；
- UnrarKit 以 CocoaPods / Carthage 分发，仓库 `master` 无 `Package.swift`（不支持 SPM），podspec 声明 `s.license = "BSD"`；
- 现有 `libarchive-swift` 类 SPM 包装（如 `everpcpc/libarchive-swift`）默认构建只启用 zlib、关闭 lzma/zstd，
  **不足以解 7z**，因此不能直接采用，必须自建带 lzma 的版本。

## 推荐方案

**A：自建静态 `libarchive.xcframework`（zlib + lzma + bzip2 + zstd）+ 单个 `NativeArchiveBridgePlugin` 实现。**

理由：
1. 一套 C API 同时覆盖 RAR4 / RAR5 / 7z，与 Android 的能力边界最接近；
2. 只新增一个原生依赖，错误语义只需映射一次；
3. 固实包的窗口策略已经在 Dart 侧（`SolidArchiveWindowCache`），iOS 只需实现单趟 `extractWindow`；
4. 不引入 CocoaPods，不改变当前 SPM 工程形态（以 binary target 或 vendored xcframework 接入）。

## 实施步骤（需要 macOS）

1. `tool/build_ios_libarchive.sh`：在 macOS 上以 `-DLZMA -lz -lbz2 -lzstd` 交叉编译 arm64 + arm64-simulator，
   汇总为 `apps/app/ios/Frameworks/libarchive.xcframework`；
2. Xcode 工程把 xcframework 作为 binary target 链入 Runner（SPM `binaryTarget` 或 Frameworks 组）；
3. `SceneDelegate.swift` 的 `NativeArchiveBridgePlugin` 按 `yomu_platform` 协议实现：
   - `listEntries` → `archive_read_support_format_rar/rar5/7z` + `archive_read_next_header`，回传 `entries` / `isSolid` / `format`；
   - `extractEntry` / `extractWindow` → 按条目名顺序读取到内存，语义对齐 Android（缺密码/错密码 → `INVALID_PASSWORD`，
     不支持的压缩 → `UNSUPPORTED`，损坏 → `CORRUPTED`）；
   - `closeArchive` → 释放句柄；
4. 夹具与验证：与 Android 相同的三类样本（RAR5 solid、RAR4、头部加密 RAR5）在模拟器上跑通导入 + 翻页；
5. 更新 `docs/local-archive-formats.md` 与 `AGENTS.md` 的平台限定。

## 本轮已完成的折中（C 的 UX 部分）

在 iOS 上，格式不支持 / 导入失败不再复用 Android 的「Yomu 支持 … CBR、CB7 …」文案，改为如实提示
「iOS 版暂不支持 CBR / CB7，请先转成 CBZ；也可能是 AES-256 等不支持的加密方式」。
实现见 `apps/app/lib/src/l10n/failure_text.dart`、`import_failure_text.dart` 与对应 ARB 键，测试见
`apps/app/test/failure_l10n_test.dart`（通过 `debugDefaultTargetPlatformOverride` 覆盖 iOS 分支）。
