# 架构评审：多源双栖重构之后（2026-11-26）

- 评审范围：`68094ee` 及当时工作区（含外部目录导入相关未提交改动，未逐行审查）
- 评审重点：整体架构合理性、功能鲁棒性、后续扩展性，以及需求开发（LMA / LMB 两轮）是否破坏了原有架构
- 门禁基线：评审时 `dart run tool/ci.dart check` 全绿（codegen / format / analyze / layers / goldens / tests，共 852 个用例）
- 相关文档：`docs/adr/0008-local-first-multi-source-architecture.md`、`docs/architecture-review-remediation-plan-2026-11.md`

## 总分：72 / 100

| 维度 | 分数 | 说明 |
|---|---|---|
| 工程治理与门禁 | 92 | 生成、格式、分析、分层、黄金图、规模红线齐全，ADR 完整 |
| 分层与包边界 | 82 | 纯 Dart 包隔离干净，screen / widget 不碰 `komga_api` |
| 多源架构（ADR 0008）落地程度 | 55 | 抽象设计合理，但作用域注入实际不生效，大量代码仍默认"只有一个 Komga" |
| 鲁棒性 | 70 | 错误模型统一、失败不清空、进度 outbox 扎实；跨源路径有正确性缺口 |
| 扩展性（Kavita / OPDS） | 60 | "是否本地"靠 ID 前缀和 `komgaSessionProvider` 判断，接第三种源时改动分散 |

**总体判断**：门禁与规模控制很好；但 LMA / LMB 两轮需求开发削弱了"Repository 为唯一出口"的原有架构，主要表现为：

1. 多源抽象在 provider 层只做了一半；
2. 业务代码用 ID 前缀 `'local:'` 判断能力，绕开了 `SourceCapabilities`。

---

## 问题清单（按严重程度从高到低）

### 🔴 P0-1：跨源打开系列 / 阅读器时，局部作用域对派生 provider 不生效

**现状**：`ScopedSourceScope`（`apps/app/lib/src/widgets/scoped_source_scope.dart`）在嵌套 `ProviderScope` 中覆盖 `readerRepositoryProvider` / `libraryRepositoryProvider` 等。但页面实际读取的是派生 family：

- `readerBookProvider`、`readerPagesProvider`、`readerPageImageProvider`、`readerPageThumbnailProvider`（`providers/reader_providers.dart`）
- `seriesDetailProvider`、`seriesBooksProvider`（`providers/library_providers.dart`）

这些 provider **都没有声明 `dependencies:`**。在 Riverpod 3 中，未声明依赖的 provider 挂载在根容器，读到的仍是根容器里的值。

**证据**：评审时在 Riverpod 3.5.0 下写了最小探针（跑完已删除），输出：

```
PROBE direct=scoped derived=active
```

即直接读被覆盖的 provider 能拿到局部值，派生 provider 拿到的仍是**当前激活源**。探针代码如下，可放进 `apps/app/test/` 复现：

```dart
final repoProvider = Provider<String>((ref) => 'active');
final derivedProvider = FutureProvider.family<String, int>(
  (ref, int id) async => ref.watch(repoProvider),
);

testWidgets('nested override reaches family without dependencies?', (t) async {
  String? direct;
  String? derived;
  await t.pumpWidget(ProviderScope(
    child: ProviderScope(
      overrides: [repoProvider.overrideWithValue('scoped')],
      child: Consumer(builder: (c, ref, _) {
        direct = ref.watch(repoProvider);
        derived = ref.watch(derivedProvider(1)).value;
        return const SizedBox();
      }),
    ),
  ));
  await t.pump();
  // direct == 'scoped', derived == 'active'
});
```

**出错场景**：书架停在 Komga 分组，从「正在读」或「历史」打开一本本地书，`KomgaReaderRepository.pages('local:…')` 会去请求 Komga，得到 404 或错误页。反方向（本机分组打开云端书）同理。

**为什么门禁没拦住**：没有测试覆盖"激活源 ≠ 书籍源"；`ScopedSourceScope` 在 `test/` 中零引用。

**修法**：

- 短期：所有派生 provider 补 `dependencies: [readerRepositoryProvider]` 等声明；
- 推荐：仓库查找改为以 `(sourceKey, id)` 为 family 参数，直接经 `registry.bundleFor(sourceKey)` 解析，彻底不依赖作用域覆盖；
- 补一个"在 Komga 分组下打开本地书"的组件测试，修复前应为红。

### 🔴 P0-2：进度、书签、偏好的分区键各算各的

ADR 0008 不变量 4 规定"每本书只向它所属的 sourceKey 回写"，但现在同一件事有三套算法：

| 位置 | 分区键来源 |
|---|---|
| `screens/reader_screen.dart`（`_bookScope`） | `'local:'` 前缀 → `book.isCloud` → 回退 `activeServerKeyProvider` |
| `providers/reader_toc_providers.dart`（书签） | `'local:'` 前缀，否则 **`komgaSessionProvider`** 的 baseUrl |
| `providers/progress_providers.dart`、`data/progress/progress_sync_service.dart` | `'local:'` 前缀，否则**当前已连接的那台** Komga |

阅读偏好（`reader_prefs_provider.dart`、`reader_settings_sheet.dart`）则读 `activeServerKeyProvider`，依赖 P0-1 中不可靠的作用域覆盖。

**后果**：

- 服务器 B 激活时读服务器 A 的书，书签写进 B 的分区；
- A 的进度虽然入了 A 的队列，但 `_flushLoop` 只冲洗当前激活分区，`_uploadProgress` 遇到 `scope != active` 直接抛 `NetworkFailure`，A 的进度一直滞留，直到用户切回 A。

**修法**：在 Reader 入口一次性确定 `sourceKey`，作为参数显式向下传递；下游（进度、书签、偏好、会话统计）不再自行推断。

### 🟠 P1-1：用 ID 前缀 `'local:'` 判断能力，绕开 `SourceCapabilities`

screens / widgets / providers 中有 **13 处** `startsWith('local:')`，例如：

- `screens/series_detail_screen.dart`（编辑、合并入口显隐）
- `widgets/series_book_row.dart`（下载按钮、本地菜单项）
- `widgets/reader_top_bar.dart`（设为封面）
- `providers/local_catalog_mutator_provider.dart`

而 `SourceCapabilities`（`canMutateCatalog`、`canDownloadOffline` 等）在 UI 中只用了 3 次。这是"需求开发破坏原有架构"最典型的地方：能力描述符已存在却无人使用。

接入 OPDS 时，`!startsWith('local:')` 会被当成"可下载"而出错；`bookId` 本应是不透明字符串，现在被赋予了语义。

**修法**：UI 一律经 `bundleFor(book.sourceKey).source.capabilities` 判断；`'local:'` 前缀只允许出现在 `data/local/` 内部，并在 `ci.dart layers` 中加规则拦截。

### 🟠 P1-2：仍以"单一活动 Komga 会话"为中心

- `sourceRegistryProvider` 为每台已保存服务器都建了 Bundle，但以下仍只认唯一的 `komgaSessionProvider`：
  - `downloadServiceProvider`（`providers/download_providers.dart`）
  - 进度上传（`providers/progress_providers.dart`）
  - 书签（`providers/reader_toc_providers.dart`）
  - `crossSourceOndeckProvider` 只聚合当前已连接的那一台（`providers/cross_source_reading_provider.dart`）
- `ActiveSourceController.selectSource` 切分组时顺带调用 `sessionProvider.switchTo()`，把"浏览哪个分组"和"登录哪个会话"绑死。

ADR 0008 承诺的"新增源只需挂一个 Bundle，对其他代码零侵入"因此不成立。

**修法**：把进度同步、下载、书签下沉进 `SourceBundle`（例如新增 `ProgressSink` / `DownloadBackend`）；全局单会话只留给连接管理页。

### 🟠 P1-3：`SourceRegistry` 每次重建都重新创建所有会话与仓库

`sourceRegistryProvider` 依赖 `sessionProvider`、`komgaSessionProvider`、`serverListProvider`、`httpCacheProvider`、`progressSyncProvider`，任一变化都会：

- 给所有非活动服务器新建 `KomgaSession`（新的 Dio 连接池）；
- 丢弃所有 `KomgaLibraryRepository` 的封面 LRU；
- 即使用户从不访问某台服务器，也为它建连接池。

另外 `SourceRegistry.bundleFor()` 遇到未知 sourceKey **静默回退本机源**，把配置错误伪装成"找不到书"。

**修法**：按 `server.id` 做 family，懒加载并缓存；未知 key 返回 `null` 或抛错，由调用方显式处理。

### 🟡 P2-1：Wi-Fi 传书安全默认值偏弱

`data/local/wifi_transfer_server.dart`、`providers/wifi_transfer_provider.dart`：

- 绑定 `anyIPv4`；
- **PIN 默认关闭**（`pinEnabled = false`）；
- PIN 仅 4 位，无失败次数限制 / 锁定；
- PIN 可通过 query string 传递（会进日志与浏览器历史）；
- 无上传大小上限。

公共 Wi-Fi 下同网段任何人都能写入沙盒直至磁盘写满。**修法**：默认开启 PIN、失败退避、仅接受 header 传 PIN、限制单文件与总量大小。

### 🟡 P2-2：CPU 密集解码在 UI isolate 上执行

全仓库没有一处 `Isolate.run` / `compute`。以下均在主 isolate 同步执行：

- ZIP inflate（`packages/yomu_local_archive/lib/src/zip_entry_extractor.dart`）
- ZipCrypto 解密（`zip_crypto.dart`）
- Shift-JIS / GBK 文件名解码、TAR 解析
- 导入时的封面生成

墨水屏与低端 Android 设备在翻大页、导入大包时会掉帧甚至 ANR。**修法**：归档读取层统一走 isolate 池（`yomu_local_archive` 是纯 Dart，可直接用 `Isolate.run`）。

### 🟡 P2-3：`ProgressDatabase` 职责过重，迁移测试不完整

一个 Drift 库承载 11 张表（生成代码 9247 行），另有 9 个 `extension on ProgressDatabase` 分散在 `data/local/`。它同时负责进度 outbox、本地编目、挂载根目录、章节、书签、收藏集、阅读会话。

本地编目 schema 变化最频繁，却和最需要稳定的用户进度同库，每次给编目加列都要冒险迁移进度数据。

迁移测试只覆盖了 v1 / v3 / v4 / v5 作为起点，**没有 v1 → v6 的全链路升级测试**，也没用 Drift `schema dump` 做校验。

**修法**：本地编目拆为独立库（或至少独立 schema 版本线）；补 Drift schema 快照与全链路迁移测试。

### 🟡 P2-4：UI 层直接 import 数据库类型

- `screens/local_library_center_screen.dart`、`widgets/local_mounted_root_tile.dart` → `data/progress/progress_database.dart`
- `screens/downloads_screen.dart` → `data/cache/http_cache_database.dart`

违背"screen / widget 只经 Repository / provider"约定；`ci.dart layers` 只拦 `komga_api` / `dio`，因此未被发现。**修法**：`layers` 规则扩展到 `data/progress/**`、`data/cache/**`，UI 改用领域值对象。

### 🟢 P3-1：为通过 350 行红线而做的"形式拆分"

- 10 个生产文件集中在 330～350 行，紧贴红线；
- `reader_screen.dart` 用 `part` + 3 个 mixin 拼成 1000+ 行的整体，可读性并不优于单个大文件；
- `local_comic_importer_models.dart` 本次又增 80 行至 309 行。

红线本身正确，但正在诱导"为指标拆文件"。**修法**：Reader 按职责拆出独立 controller（会话计时、进度提交、手势 / 翻页），而非 `part` 切片。

### 🟢 P3-2：`on Object` 兜底捕获 74 处

规则禁 `catch (_)`，但 `on Object {}` 效果等同。集中在 `local_import_provider`（4）、`reading_history_provider`（3）、`downloads_controller`（3）、`local_library_center_provider`（3）。关闭句柄类可以接受，导入与历史主路径不应静默吞错。**修法**：门禁要求 `on Object` 块内必须有日志或说明注释。

### 🟢 P3-3：领域命名与文档措辞

- `yomu_domain` 仍叫 `KomgaCollection`，本地收藏集也用此类型，命名泄漏具体源；接 Kavita 前应改为 `Collection`。
- `invalidateLocalCatalogProviders` 用 `!activeSource.isCloud` 决定是否刷新书架，把"当前激活源"混进数据刷新逻辑。
- ADR 0008 中"100% 零迁移""O(1) 协议扩展""0 侵入"等绝对化表述与 P0 / P1 揭示的现状不符，建议改为如实描述并链接本文。

---

## 做得好的地方（建议保持）

- 纯 Dart 包边界干净，`yomu_local_archive` 无任何 Flutter 依赖；
- `ShelfFailure` / `KomgaError` 错误模型统一，UI 只 `switch`；
- 黄金图有确定性门禁（禁 `DateTime.now()`），三种形态基线齐全；
- 进度 outbox 的 `_needsAnotherPass` 续跑与切服停手逻辑严谨；
- 用户资产库与可再生缓存库物理分离；文档与 ADR 随代码同步更新。

## 建议修复顺序

| 阶段 | 内容 | 对应问题 |
|---|---|---|
| 1 | 补"Komga 分组下打开本地书"失败用例；Reader 与系列详情改为按 `sourceKey` 寻址 | P0-1 |
| 2 | Reader 入口确定 `sourceKey` 并显式下传；进度 / 书签 / 下载接入 `SourceBundle` | P0-2、P1-2 |
| 3 | UI 去掉 `startsWith('local:')`，改用 capabilities；registry 懒加载 + 未知 key 显式失败 | P1-1、P1-3 |
| 4 | Wi-Fi 传书安全默认值；归档解码进 isolate | P2-1、P2-2 |
| 5 | 拆本地编目库、补全链路迁移测试；扩展 `layers` 门禁 | P2-3、P2-4 |
| 6 | Reader 职责拆分、`on Object` 规则、领域改名、ADR 措辞修正 | P3 |
