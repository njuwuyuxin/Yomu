# ADR 0016: RAR5 支持（junrar 8.x）与 Android minSdk 26

- **状态**：已采纳（2026-12-03）
- **关联文档**：ADR 0010（CBR/CB7 原生桥）、[docs/local-archive-formats.md](../local-archive-formats.md)
- **相关代码**：
  - `apps/app/android/app/build.gradle.kts`
  - `apps/app/android/app/src/main/kotlin/dev/komganative/komga_native/NativeArchiveHandler.kt`
  - `packages/yomu_platform/lib/src/native_archive.dart`

## 背景

WinRAR 5 起默认产出 **RAR5**（签名版本字节 `0x01`），而 junrar 7.5.5 只实现到 RAR4：
遇 RAR5 抛 `UnsupportedRarV5Exception`，UI 只能显示「格式不支持」。这导致"新压出来的 `.cbr` 基本打不开"，
是本地格式兼容性上的头号缺口（`docs/competitor-analysis-2026-11.md` GAP-01）。

junrar 8.0.0（2026-07）落地了 RAR5：主头/文件头/服务头解析、KDF 与头/数据解密、Blake2s 校验、
固实流跳过与回放；8.1.2 又修复了固实流重放与未知大小条目的边界。

## 决策

1. **依赖升级**：`com.github.junrar:junrar` 7.5.5 → **8.1.2**（纯 JVM，零 NDK、APK 体积不变）。
2. **错误映射对齐 junrar 8**：
   - 新增 `WrongPasswordException` → `INVALID_PASSWORD`（RAR5 头部加密缺密码/错密码、数据加密错密码）；
   - 新增 `UnsupportedRarVersionException` / `UnsupportedRarMethodException` /
     `UnsupportedDictionarySizeException` → `UNSUPPORTED`（不再一律误报 `CORRUPTED`）；
   - 删除对 `UnsupportedRarV5Exception` 的捕获——该类在 8.0.0 已移除，继续引用会编译失败。
3. **格式回传**：`listEntries` 通过 `Archive.getFormat() == RarFormat.RAR50` 回传 `rar5`（此前恒为 `rar4`），
   Dart 侧 `NativeArchiveFormat.rar5` 早在枚举里，无需改协议。
4. **Android `minSdk` 24 → 26**：junrar 8 的 `FileHeader` 使用 `java.nio.file.attribute.FileTime`（API 26+），
   解析任何 RAR 头都会触碰，无法在 API 24/25 上兜底。

## 备选方案与取舍

| 方案 | 结论 |
|---|---|
| 预编译 libarchive AAR（`me.zhanghai.android.libarchive`，4.7 MB AAR / arm64 ≈ 2.4 MB `.so`） | 可一次覆盖 RAR4/RAR5/7z/ZIP AES 且 API 21+，但违背 ADR 0010「零 NDK ABI 膨胀」的取舍并显著增包；保留为 iOS 与 ZIP AES 的候选 |
| 保持 junrar 7，继续拒绝 RAR5 | 不解决缺口，否决 |
| 纯 Dart 实现 RAR5 解码 | RAR5 的 LZ + 自定义 Huffman + 过滤器工程量与回归风险不可接受，否决 |
| 分 API 双实现（<26 用旧库） | 同一包名两套类无法共存，否决 |

## 后果

- Android 8.0+ 可导入并阅读 RAR4 / RAR5（含固实包、头部/数据加密），密码流程与 RAR4 完全一致；
- Android 7.0/7.1（API 24/25）不再接收新版本：存量占比极低，GitHub 侧载用户可停留在 0.2.7；
- iOS 端 CBR/CB7 仍不可用（`yomu/native_archive` 返回 `UNSUPPORTED`）；iOS 无 Podfile（SPM 工程），
  接入 UnrarKit / PLzmaSDK / libarchive 需要 macOS 环境与原生库体积评估，另行推进；
- CB7（7z）维持 `commons-compress` 实现不变。

## 验证

- **JVM**：junrar 8.1.2 读取 junrar 官方夹具 `rar5.rar`、`solid/rar5-solid.rar`（正序 + 逆序抽取）、
  `password/rar5-encrypted-junrar.rar`（缺密码/错密码均抛 `WrongPasswordException`，正确密码可抽取）。
- **模拟器（API 36，x86_64，release 包）**：
  - RAR5 固实 CBR（3 页，第 2 页为 1600×1200 宽页）导入成功、页数 3、逐页翻页正常；
  - RAR4 固实 CBR 回归：导入成功、宽页正常；
  - RAR5 头部加密 CBR：弹出「需要解压密码」，输入密码后解锁、封面与内页均正常。
