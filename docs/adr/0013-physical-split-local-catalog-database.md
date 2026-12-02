# ADR 0013: 物理拆分本地编目库 `local_catalog.sqlite`（取代 ADR 0011）

- **状态**：已采纳（2026-12-02）
- **取代**：`ADR 0011`
- **关联 ADR**：`ADR 0002`、`ADR 0003`、`ADR 0008`、`ADR 0009`、`ADR 0012`

## 背景

`ADR 0011` 曾基于“需要原生 SQL JOIN、避免存量热搬迁”的判断，暂将 7 张本地/外部挂载编目表（`local_*`）与 4 张跨源用户阅读资产表合存在单一数据库 `komga_native.sqlite`（`ProgressDatabase`）中，并寄望以逻辑分界兜底。

实际演进中暴露出三个实质性失守：

1. **高频编目演进绑架了极稳定的阅读进度库**：从 v4 到 v8，几乎每一次版本升级都是本地编目与外部挂载协议（`mount_root_id`、`source_relative_path`、`source_etag`、`config_json`）驱动的，却每次都必须触碰存储用户核心资产（跨设备同步进度 Outbox 与阅读会话历史）的迁移链路；
2. **原先的 SQL JOIN 前提在实际代码中从未成立**：核查全部 `data/local/**` 实现，本机书架查询、继续阅读推导、文件夹树拼装全都是按 `bookIds` 批量读取进度后在内存中做 Map 拼装，删除/合并时的用户态清理也只是独立 `DELETE`，并无跨上下文 SQL JOIN；
3. **上帝库叠加 extension DAO 穿透了分层边界**：14 个 `extension on ProgressDatabase` 合计超过 2700 行，14 个 Provider 绕过仓储层直连 `progressDatabaseProvider`。

## 决策

**正式演进为三库物理隔离架构，并在门禁层面彻底锁死 Provider 不直连数据库/DAO 的边界：**

1. **跨源用户阅读资产库 `komga_native.sqlite`（`ProgressDatabase`，`schemaVersion = 9`，4 张表）**：
   - `local_progress`、`pinned_series_rows`、`reading_sessions`、`page_bookmarks_rows`；
   - 跨本机源与所有远程 Komga 服务器共享，结构极稳定，只承载不可再生阅读资产与同步 Outbox。
2. **本地与外部挂载编目库 `local_catalog.sqlite`（`LocalCatalogDatabase`，`schemaVersion = 2`，7 张编目表 + `local_catalog_meta_rows` 元信息表）**：
   - `local_series_rows`、`local_books_rows`、`local_pages_rows`、`local_book_chapters_rows`、`local_mounted_roots_rows`、`local_collections_rows`、`local_read_lists_rows`、`local_catalog_meta_rows`；
   - 编目侧后续新增字段、FTS5 全文索引或新挂载协议元数据，只递增本库 `schemaVersion`，绝不惊动 `ProgressDatabase`。
3. **可再生缓存库 `komga_cache.sqlite`（`HttpCacheDatabase`，保持不变）**：
   - HTTP 响应缓存、离线整本下载页图与下载队列，可随时清空重建。

## 存量无损迁移与跨库协调

- **一次性幂等无损迁移（并发锁安全 + 持久化完成标记 + 零不可逆删旧表）**：
  - 全三库连接均配置 `PRAGMA busy_timeout = 10000`，并在装配根通过 `waitForLegacyDbReady: progressDb.ensureReady` 确保 `LocalCatalogDatabase` 首次迁移前等待 `ProgressDatabase` 完成 `onUpgrade` 与首次 `VACUUM`，叠加 `SQLITE_BUSY` 指数退避重试，根除双后台 Isolate 冷启动撞锁静默跳过风险；
  - 对 7 张 `local_*` 表动态读取 `PRAGMA table_info` 列交集，在单个原子事务内执行 `INSERT OR IGNORE INTO main."<table>" (<common>) SELECT <common> FROM legacy_user."<table>"` 并同步向 `local_catalog_meta_rows` 写入 `legacy_progress_migrated = '1'`；天然兼容从历史 v4 / v5 / v6 / v7 / v8 任意版本直接升级；
  - 绝不删除旧库中残留的历史 `local_*` 表作为回滚安全垫；一旦落标，后续冷启动 0 开销直接跳过，且用户日后清空本地书库时绝不会从旧库“幽灵复活”；若极端异常导致未落标，下次重启仍可基于 `INSERT OR IGNORE` 无损补迁而不覆盖用户新建数据。
- **跨库读取与级联清理**：
  - 查询侧：`LocalLibraryRepository`、`LocalCollectionsRepository`、`LocalFolderTreeRepository` 通过显式回调 `ProgressDatabase.localReadProgressMap(bookIds)` 在内存拼装领域对象 `ReadProgress`；
  - 写入侧：`LocalCatalogRepository`、`MountedRootsRepository`、`ExternalDirectoryScanner` 在删除/合并编目事务完成后，显式调用 `ProgressDatabase.purgeLocalBookAssets(...)` 与 `unpinLocalSeries(...)` 清理用户态；
  - 超长 PDF 升级通过 `ProgressDatabase.remapLocalUnfinishedProgressPage(...)` 完成进度页码映射。
- **门禁锁死**：
  - `tool/ci_checks.dart` 禁止 `apps/app/lib/src/providers/**`（除 3 个永久组合根外）直接 import `*_database.dart` / `*_dao.dart` / `package:drift/`，所有业务 Provider 必须经由数据层 Repository 访问。

## 验证

- Drift Schema 快照固化三库结构：`drift_schemas/progress_database/drift_schema_v9.json`、`drift_schemas/local_catalog_database/drift_schema_v2.json`、`drift_schemas/http_cache_database/drift_schema_v9.json`；
- `apps/app/test/data/progress_database_full_migration_test.dart` 覆盖 v1–v7 → v9 用户库升级、v4/v5/v7/v8 → `LocalCatalogDatabase` v2 无损拆库迁移、`auto_vacuum = 0` 大库双后台 Isolate 并发冷启动迁移、删空不复活、异常中断后带新数据补迁及 v1 → v2 升级。
