# 系列查询参数验证（排序 / 阅读状态）

> 目的：书架上的"排序"和"未读/在读/已读"筛选必须**真的**被服务端支持。
> 假实现只能证明"我把参数发出去了"，不能证明 Komga 认这些值。
> 本文记录 2026-11-17 对真实 Komga **1.30.1** 实例的验证。

## 环境

- 服务端：`komga-1.30.1.jar`，`http://127.0.0.1:25600`
- 账号：`komga@example.com`（本机测试库）
- 认证：用 Basic 调 `POST /api/v2/users/me/api-keys` 建一把临时 Key，
  之后所有请求带 `X-API-Key`（与客户端的正式用法一致）

```powershell
$b64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('komga@example.com:komga'))
$key = (Invoke-RestMethod -Method Post -Uri 'http://127.0.0.1:25600/api/v2/users/me/api-keys' `
  -Headers @{ Authorization = "Basic $b64" } -ContentType 'application/json' `
  -Body '{"comment":"KomgaNative verify E2 2026-11-17"}').key
$hk = @{ 'X-API-Key' = $key }
```

## 排序：`sort=property,asc|desc`

| 请求 | 结果（系列标题顺序） |
|---|---|
| `GET /api/v1/series?size=20&sort=metadata.titleSort,asc` | Akira v01 → Frieren → Sunny v01 → Vagabond v01 → Verify Series #1 |
| `GET /api/v1/series?size=20&sort=metadata.titleSort,desc` | 与 asc 完全相反 |
| `GET /api/v1/series?size=5&sort=createdDate,desc` | Frieren → Verify Series #1 → Vagabond v01 → Sunny v01 → Akira v01 |
| `GET /api/v1/series?size=5&sort=readProgress.lastModified,desc` | Akira v01 → Sunny v01 → Vagabond v01 → Verify Series #1 → Frieren |
| `GET /api/v1/series?size=20&sort=booksCount,desc` | Frieren（2 本）→ 其余（各 1 本） |
| `GET /api/v1/series?size=20&sort=booksCount,asc` | 与 desc 相反（1 本的在前，Frieren 最后） |
| `GET /api/v1/series?size=20&sort=booksMetadata.releaseDate,desc` | Sunny v01（2020）→ Vagabond v01（2010）→ Akira v01（1990）→ 无日期 |
| `GET /api/v1/series?size=20&sort=booksMetadata.releaseDate,asc` | 无日期 → Akira v01（1990）→ Vagabond v01（2010）→ Sunny v01（2020） |

结论：

- `sort` 是**数组**参数（OpenAPI 里 `type: array`），单个 `property,asc` 写法服务端接受；
- 上述 8 个取值都返回 200，且顺序符合语义（标题排序正反序对称，最近阅读与最近添加各成一套顺序；
  `booksCount` 与 `booksMetadata.releaseDate` 正反序也对称）。
- **发行日期的验证方法**：这个测试库的图书原本没有 `releaseDate`，先对三本书
  `PATCH /api/v1/books/{bookId}/metadata` 写入 `{"releaseDate":"1990-01-01"}` 等值，
  再查 `/series` 的 `booksMetadata.releaseDate` 排序；返回的 `booksMetadata.releaseDate`
  与顺序一致。无日期的系列在 `desc` 时排最后、`asc` 时排最前（服务端空值排序行为，
  客户端不要依赖这个先后，只保证"有日期的按日期"）。

### 已补与仍未补的排序（UI-P2-7）

2026-11-19 在本机 Komga 1.30.1 上补验了：

| 枚举 | wire 值 | 结果 |
|---|---|---|
| `SeriesSort.booksCountDesc` | `booksCount,desc` | 通过（2 本 → 1 本，asc 对称） |
| `SeriesSort.releaseDateDesc` | `booksMetadata.releaseDate,desc` | 通过（2020 → 2010 → 1990，asc 对称） |

仍未补：Panels 有 Manual / File size / Length / Type 等排序，但 Komga 的
OpenAPI 没有给出对应可排序属性，也没有真实响应可验证；`manual` 更依赖客户端维护顺序，
不适合在没有服务端语义的情况下猜。按"API 真值规则"先停在这里。

契约测试目前钉的是**格式**（`komga_api/test/contract_test.dart`：每个排序都能解析成
`属性[,asc|desc]`、方向只有 asc/desc）；属性名的正确性靠这张实测表。

## 阅读状态：`read_status=UNREAD|READ|IN_PROGRESS`

| 请求 | `totalElements` | 返回系列 |
|---|---|---|
| `read_status=UNREAD` | 2 | Sunny v01（1/1 未读）、Vagabond v01（1/1 未读） |
| `read_status=READ` | 3 | Frieren、Verify Series #1、Akira v01 |
| `read_status=IN_PROGRESS` | 0 | （该测试库当时没有"读了一部分"的系列） |

结论：三种枚举都被接受；`UNREAD` 只返回**一本都没读过**的系列
（不是"存在未读书"的系列）。`IN_PROGRESS` 的完整语义（部分读）没有在这个库里
造出数据验证——UI 文案只说"在读"，不承诺具体判定边界。

## 系列级标记已读/未读

OpenAPI 里 `/api/v1/series/{seriesId}/read-progress` 声明了两个操作：

- `POST`：`summary: Mark series as read`，返回 204；
- `DELETE`：`summary: Mark series as unread`，返回 204。

对真实实例（`Verify Series #1`，1 本书 3 页）验证：

| 请求 | 之后 `booksReadCount` | 书上的 `readProgress` |
|---|---|---|
| `POST /api/v1/series/0S8NJYAVNZ9DJ/read-progress` | 1/1 | `completed=true`, `page=3`（= 该书页数，不是 1） |
| `DELETE /api/v1/series/0S8NJYAVNZ9DJ/read-progress` | 0/1 | `null`（不是 `completed=false`） |

这就是"整系列标记"不需要逐本请求的证据。客户端对应：

- `KomgaSession.markSeriesRead` / `markSeriesUnread` / `markBookUnread`；
- `contract_test.dart` 覆盖 `POST`/`DELETE` 的 series read-progress 与 `DELETE` 的 book read-progress；
- 写服务端之后，`ProgressStore.forceAdopt` 会把本地 outbox 里同一本书的旧进度覆盖掉，
  否则"刚标记未读、书架却还显示读过"。

## 客户端落地

- `packages/yomu_domain/lib/src/queries.dart`：`SeriesSort` / `SeriesReadStatus`（语言无关的枚举）
- `packages/komga_api/lib/src/urls.dart`：`sortWireValue` / `readStatusWireValue`
  ——**wire 值只在这里出现一次**
- `test/contract_test.dart`：把带 `sort` / `read_status` 的 URL 拿去和 OpenAPI 比对参数名
- `test/fixtures/series-read-status-unread.json`：上表第一条 UNREAD 的**真实响应**，
  由 `fixtures_test.dart` 驱动解析并断言"返回的系列确实都是未读"

## LIB-04 复验（2026-11-20）：哪些"看起来能排"的属性其实是空操作

背景：LIB-04 要加"阅读进度 / 未读数 / 最近打开"三种排序。做法是先在本机 Komga
**1.30.1**（`http://127.0.0.1:25600`，`komga@example.com`）上复验，再决定上不上线。

### 方法：用"随机属性"当对照组

Komga 对**不存在的** sort 属性不会报错，而是静默忽略、返回默认顺序。所以
"返回 200"完全不能证明排序生效。对照组：

| 请求 | 返回顺序 |
|---|---|
| `sort=bogusField,desc` | Akira → Sunny → Vagabond → Verify → Frieren（= 默认顺序） |

凡是结果与 `bogusField` 完全一致的属性，都判定为**未被支持**。

### 结果

先造数据：把 Frieren 的两本都标为已读（`PATCH /api/v1/books/{id}/read-progress`），
此时 Frieren 是 0 未读 / 2 已读，任何"按未读/按已读/按最近阅读"的合法排序都应把它排到首位。

| 请求 | 结果 | 判定 |
|---|---|---|
| `sort=booksUnreadCount,asc` | Frieren 仍在**最后** | 不支持（= 默认顺序） |
| `sort=booksReadCount,desc` | Frieren 仍在**最后** | 不支持 |
| `sort=readProgress.lastModified,desc` | Frieren 仍在**最后** | 不支持 |
| `sort=readProgress.readDate,desc` | 与默认顺序一致 | 不支持 |
| `sort=booksCount,desc` | Frieren(2 本) → 其余(1 本) | **生效** |
| `sort=createdDate,desc` | Frieren → Verify → Vagabond → Sunny → Akira | **生效** |
| `sort=metadata.titleSort,asc` | Akira → Frieren → Sunny → Vagabond → Verify | **生效** |
| `sort=booksMetadata.releaseDate,desc` | Sunny → Vagabond → Akira → … | **生效** |

### 结论

- **`SeriesSort.recentlyRead`（"最近阅读"）在本版本上是空操作**，已从枚举与菜单中删除——
  提供一个点了什么都不会发生的排序项，比没有更糟。（此前文档里那次"验证"无法与默认顺序区分，
  属于误判，这里更正。）
- "未读数 / 阅读进度 / 最近打开"三种排序**没有服务端支持**，因此 LIB-04 不新增排序项；
  想要这些视图只能用 `read_status` 筛选（已验证）配合现有排序。
- 判定方法以后按本文的**对照组**做法执行：返回 200 不等于参数被接受。
- 注意区分 `/api/v1/series` 与 `/api/v1/books` 两张实体表：`readProgress.readDate,desc` 在 `/api/v1/series` 上无效，但在 `/api/v1/books?read_status=IN_PROGRESS` 上经对照组验证**生效**（见 `docs/komga-api-verification.md` §3.9 与 `books-in-progress.json`）。