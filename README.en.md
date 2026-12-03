<div align="center">

<img src="docs/assets/app_icon.png" alt="Yomu" width="120" height="120" />

# Yomu

**A Local-First Cross-Platform Native Comic Reader for Local Libraries, WebDAV / SMB & [Komga](https://komga.org)**

Reading-First Experience · Android / iOS / Android E-Ink

[简体中文](README.md) | **English**

[![CI](https://github.com/njuwuyuxin/Yomu/actions/workflows/ci.yml/badge.svg)](https://github.com/njuwuyuxin/Yomu/actions/workflows/ci.yml)
[![Android Build](https://github.com/njuwuyuxin/Yomu/actions/workflows/build-android.yml/badge.svg)](https://github.com/njuwuyuxin/Yomu/actions/workflows/build-android.yml)
[![iOS Build](https://github.com/njuwuyuxin/Yomu/actions/workflows/build-ios.yml/badge.svg)](https://github.com/njuwuyuxin/Yomu/actions/workflows/build-ios.yml)
![Flutter](https://img.shields.io/badge/Flutter-3.50.0-02569B?logo=flutter&logoColor=white)
![Platform](https://img.shields.io/badge/Platform-Android%20%7C%20iOS%20%7C%20E--Ink-2E7D32)

</div>

---

## Overview

**Yomu** is a cross-platform native comic reader built with Flutter. It starts **login-free for local comics**, natively mounts **WebDAV & SMB (v2/v3)** network folders, includes **Wi-Fi LAN transfer**, and connects to multiple self-hosted **[Komga](https://komga.org)** servers — focusing on fluid reading, reliable offline caching & multi-device progress sync, and adaptive layouts for phones, tablets, and E-Ink devices.

> Website: [yomu.yasai.site/en](https://yomu.yasai.site/en/) (screenshots, install guidance) · 中文: [yomu.yasai.site](https://yomu.yasai.site/)

## Screenshots

<p align="center">
  <img src="docs/assets/screenshots/library.png" alt="Library shelf" width="280" />
  &nbsp;&nbsp;&nbsp;
  <img src="docs/assets/screenshots/reader_curl.png" alt="Single-page shader curl" width="280" />
</p>

## Features

### Reading Experience
- **Three Reading Modes**: **Single Page**, **Double-Page Spread** (smart cover & wide-page detection, plus per-book manual spread offset adjustment), and **Vertical Continuous (Webtoon, with tiled GPU texture caching for ultra-tall strips)**, automatically adapting to series reading direction and screen orientation.
- **Visual & Page-Turn Controls**: Realistic shader page curl, slide, fade, or instant transitions; fit modes (fit screen, fill screen, fit width, fit height), automatic margin cropping, pinch & double-tap zoom with zoom lock, dynamic/immersive edge-color backgrounds, in-app brightness dimming, keep screen awake, and webtoon auto-scroll.
- **Flexible Controls & Reader Tools**: Five customizable tap-zone presets with direction inversion, Android volume-key page turning, keyboard & Bluetooth page turner support, quick `AA` settings sheet, per-series setting overrides, reusable reading presets, chapter/volume TOC & page bookmarks, thumbnail scrubber, incognito mode, page sharing, and one-tap image saving (with automatic left/right stitching for double-page spreads).

### Local Library, WebDAV / SMB Mounts & Wi-Fi Transfer
- **Login-Free Local Library**: Import `CBZ / ZIP / CBR / CB7 / PDF / EPUB / MOBI / AZW / CBT` archives and image folders, open external files with "Open in Yomu", mount external directories in-place (Android SAF / iOS Bookmark), parse `ComicInfo.xml`, merge/split/auto-organize local series, customize covers, and manage local collections & read lists.
- **WebDAV & SMB Remote Directory Mounting**: Mount NAS, Alist/OpenList, Nextcloud, or Windows/Samba folders read-only in-place; stream `CBZ/ZIP/EPUB/MOBI/CBT/TAR` and image folders on demand without full downloads, stage `PDF/CBR/CB7` into an LRU cache on open, auto-failover between primary/fallback URLs, support WebDAV Basic/Digest + HTTPS TOFU pinning, Android native SMBv2/v3 (SMBv1 disabled), and save individual books locally for offline reading. See [docs/remote-mount.md](docs/remote-mount.md).
- **Wi-Fi LAN Transfer**: Built-in LAN HTTP upload server with PIN protection to batch-transfer comics from any desktop or tablet browser straight into the local library.

### E-Ink & Adaptive Layouts
- **Dedicated E-Ink Optimization**: Zero-animation, zero-shadow, high-contrast black-on-white theme and reading canvas; automatic Android E-Ink device detection (Boox, Meebook, Boyue/LikeBook, Hisense, etc.) with manual override.
- **Responsive Phone & Tablet UI**: Automatic two-pane library (library rail + shelf) and two-pane series detail on wide screens (`≥ 1024dp`), configurable default tablet layout (auto / single / double), and highest display refresh-rate request on Android.
- **Accessibility & Localization**: Screen-reader semantics, minimum touch targets, dynamic text scaling support, and bilingual UI (**简体中文** / **English**, system-following or manual).

### Multi-Source Shelf, Collections & Search
- **Reading Now Home**: Unified cross-source home aggregating continue reading, recent reading history, and recently added series across local books, mounted folders, and all connected Komga servers.
- **Library & Series Management**: Series and folder-tree views, grid/list layouts, adjustable cover sizes, sorting, read-status and library filters, savable filter presets, pinned series, unread count badges, and multi-select batch actions.
- **Collections & Read Lists**: Cover collages, local search & sorting, plus creating, renaming, deleting, and curating collections.
- **Global Search**: Search across both series and books with search history and read-status / tag facets.

### Offline Cache, Downloads & Progress Sync
- **Local-First Progress Sync & Three-Database Isolation**: User reading assets (`komga_native.sqlite`), local/mounted catalog (`local_catalog.sqlite`), and regenerable offline cache (`komga_cache.sqlite`) are physically separated; reading progress is persisted locally first and synced automatically on reconnect, resume, or cold start.
- **Offline Response & Image Caching**: Automatically caches visited shelves, metadata, covers, and pages (256 MB LRU image budget, native lossy WebP/JPEG cover thumbnails, and SQLite incremental vacuum) with seamless offline fallback. See [docs/offline-cache.md](docs/offline-cache.md).
- **Full-Book & Batch Downloads**: Download individual books, an entire series, or the next N unread books with a persistent download queue, pause/resume/retry controls, Wi-Fi-only option, configurable concurrency, and auto-delete after marking read.

### Security, Diagnostics & Self-Update
- **Credential Isolation**: Komga account login exchanges credentials for a dedicated revocable API key (**passwords are never stored**); Komga API keys, WebDAV/SMB credentials, and archive passwords are stored exclusively in OS Keychain / Keystore, never in plaintext SQLite.
- **Reverse-Proxy & LAN Friendly**: Supports LAN HTTP, reverse-proxy subpaths (e.g. `https://host/komga`), automatic `http` → `https` upgrade on HTTPS-only ports, and **TOFU (Trust On First Use)** SHA-256 fingerprint pinning for self-signed or expired certificates.
- **Multi-Server Isolation, Insights & Redacted Diagnostics**: Complete per-source isolation across multiple Komga servers; local reading history, streaks, 12-week heatmap, clipboard preference backup/restore (excluding credentials), rolling file diagnostic logs with source-level privacy redaction, and SHA-256 verified in-app updates for GitHub builds (cleanly stripped for store builds via compile-time flag).

---

## Installation & Usage

### 1. Download Prebuilt Packages

- **Official Releases (Recommended)**: Download signed Android APKs (`arm64-v8a`, `armeabi-v7a`, `x86_64`, `universal`, plus `SHA256SUMS.txt`) from [GitHub Releases](https://github.com/njuwuyuxin/Yomu/releases).
- **Development Builds**: Per-commit CI artifacts are also available on [GitHub Actions](https://github.com/njuwuyuxin/Yomu/actions) (retained for 14 days; requires a GitHub account):

| Platform | Workflow | Artifact |
|---|---|---|
| **Android** | `Release` (`release.yml`) | Signed release APKs on GitHub Releases (split-per-ABI + universal) |
| **Android (Dev)** | `Android` (`build-android.yml`) | `komga-native-apk` — development `app-release.apk` (debug-signed) |
| **iOS** | `iOS` (`build-ios.yml`) | `komga-native-ios-unsigned` — unsigned `Runner.app.zip` (requires Xcode signing for physical devices) |

### 2. Get Started (Local / Remote Mount / Komga)

1. **Read Local Comics Immediately**: Launch the app without signing in, import archives/folders, mount external directories (including WebDAV / SMB), or start Wi-Fi LAN transfer from the Local Library center.
2. **Connect to a Komga Server (Optional)**: Go to `Settings → Servers` and enter your Komga URL (e.g., `http://192.168.1.10:25600` or `https://comics.example.com/komga`):
   - **Account**: Enter your email and password. The client requests a dedicated API key from Komga and stores only that key (revocable anytime from Komga settings).
   - **API Key**: Create a key under Komga `Account Settings → API Keys` and paste it directly (recommended when 2FA is enabled).
3. **LAN & Reverse Proxy Notes**:
   - Plain `http://` works out of the box on local networks. If the port serves HTTPS only, the client detects the proxy response and upgrades to `https://` automatically.
   - For self-signed or expired certificates, a verification sheet displays the certificate CN, issuer, validity period, and SHA-256 fingerprint. Trusting pins only that leaf certificate and prompts again if it changes.

See [docs/tls-and-proxy.md](docs/tls-and-proxy.md) and [docs/remote-mount.md](docs/remote-mount.md) for details.

---

## Building from Source

### Prerequisites

- **Flutter**: `3.50.0` (see `.fvmrc`)
- **Dart SDK**: `^3.14.0`
- **Android builds**: JDK 17 + Android SDK
- **iOS builds**: macOS + Xcode

> On Windows, you can check or bootstrap the toolchain without administrator privileges using:
> ```powershell
> powershell -NoProfile -ExecutionPolicy Bypass -File tool\bootstrap.ps1 -CheckOnly
> powershell -NoProfile -ExecutionPolicy Bypass -File tool\bootstrap.ps1
> ```
> See [docs/environment-setup.md](docs/environment-setup.md) for details.

### Run & Build Locally

> Note: Generated Drift and localization files (`*.g.dart` / `app_localizations*.dart`) are git-ignored. **Run code generation once after a fresh clone.**

```bash
# 1. Clone the repository
git clone https://github.com/njuwuyuxin/Yomu.git
cd Yomu

# 2. Fetch workspace dependencies
cd apps/app && flutter pub get && cd ../..

# 3. Generate Drift and localization code
dart run tool/ci.dart codegen

# 4. Run on a connected device or emulator
cd apps/app && flutter run
```

Build release binaries:

```bash
# Android APK (GitHub distribution, includes in-app updater)
cd apps/app && flutter build apk --release

# Android AAB (Google Play compliant build: omits REQUEST_INSTALL_PACKAGES & updater UI)
cd apps/app && flutter build appbundle --release --dart-define=YOMU_ENABLE_SELF_UPDATE=false

# iOS (unsigned verification build; configure signing and use `flutter build ipa` for distribution)
cd apps/app && flutter build ios --release --no-codesign
```

Run the full local quality gate (codegen + format + strict analyze + layer rules + all unit/widget/golden tests):

```bash
dart run tool/ci.dart check
```

---

## Project Structure

Yomu uses a Dart Pub Workspace monorepo with layered boundaries enforced by `tool/ci.dart layers`:

```text
Yomu/
├── apps/app                      # Flutter application (Android / iOS)
├── packages/
│   ├── yomu_domain               # Pure Dart domain models (zero dependencies)
│   ├── yomu_reader               # Pure Dart reader geometry (spreads, tall tiles, zoom, tap zones, auto-scroll, edge color)
│   ├── yomu_sync                 # Pure Dart progress outbox & multi-device reconciliation
│   ├── yomu_local_archive        # Pure Dart local/remote archive random access (CBZ/ZIP/EPUB/MOBI/TAR, range cache, ComicInfo.xml)
│   ├── komga_api                 # Komga REST transport, error model, URL contract & cache interface
│   ├── yomu_design_system        # Design tokens, Light / Dark / E-Ink themes & glass components
│   └── yomu_platform             # Platform abstractions (size class, E-Ink probe, hardware keys, SMB/external roots & native archives)
├── tool/                         # Unified CI runner (ci.dart), environment bootstrap & local helpers
└── docs/                         # Architecture docs, guides, ADRs & development notes
```

Dependency direction: `apps/app → (yomu_design_system, yomu_platform, komga_api, yomu_local_archive, yomu_reader, yomu_sync, yomu_domain)`; pure Dart packages (`yomu_domain / yomu_reader / yomu_sync / yomu_local_archive`) must never import Flutter, Dio, Drift, or GoRouter.

---

## License

This project is licensed under the [MIT License](LICENSE).
