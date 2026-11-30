/// 零散本地系列自动归并规划器（纯 Dart，零外部依赖）。
library;

import 'package:yomu_local_archive/src/comic_title_parser.dart';

/// 参与「智能整理」分析的本地系列快照。
final class OrganizeSeriesCandidate {
  const OrganizeSeriesCandidate({
    required this.id,
    required this.title,
    required this.booksCount,
    required this.createdAt,
    this.bookNames = const <String>[],
    this.authors = const <String>[],
    this.metadataLocked = false,
  });

  final String id;
  final String title;
  final int booksCount;
  final DateTime createdAt;
  final List<String> bookNames;
  final List<String> authors;
  final bool metadataLocked;
}

/// 建议合并的命中依据。
enum SeriesMergeReason {
  /// 去除卷号与版本标签后规范化系列名一致。
  sameNormalizedTitle,

  /// 分散在不同目录下，但各卷书名/EPUB 标题指向同一规范化系列名。
  bookTitleMatch,

  /// 同一作者下的主标题前缀匹配（如带副标题的各卷）。
  authorPrefixMatch,
}

/// 单组「智能整理」合并建议（供 UI 预览与用户勾选确认）。
final class SeriesMergeSuggestion {
  const SeriesMergeSuggestion({
    required this.targetSeriesId,
    required this.sourceSeriesIds,
    required this.suggestedTitle,
    required this.totalBooksCount,
    required this.memberTitles,
    required this.reason,
  });

  final String targetSeriesId;
  final List<String> sourceSeriesIds;
  final String suggestedTitle;
  final int totalBooksCount;
  final List<String> memberTitles;
  final SeriesMergeReason reason;

  int get mergedSeriesCount => sourceSeriesIds.length;
}

/// 分析现有本地系列列表，生成零散漫画自动归并建议（纯函数，绝不修改原数据）。
List<SeriesMergeSuggestion> planAutoOrganizeSeries(
  List<OrganizeSeriesCandidate> candidates,
) {
  if (candidates.length < 2) return const <SeriesMergeSuggestion>[];

  final titleKeyById = <String, String>{};
  final bookKeyById = <String, String>{};
  final cleanTitleById = <String, String>{};

  for (final c in candidates) {
    final parsed = parseComicTitleAndVolume(c.title);
    final clean = parsed.seriesTitle.isNotEmpty
        ? parsed.seriesTitle
        : parsed.bookTitle;
    cleanTitleById[c.id] = clean;

    final tKey = canonicalKeyFromCleanTitle(clean);
    if (_isValidCanonicalKey(tKey)) {
      titleKeyById[c.id] = tKey;
    }

    final bKey = _consensusBookCanonicalKey(c.bookNames);
    if (bKey != null && _isValidCanonicalKey(bKey)) {
      bookKeyById[c.id] = bKey;
    }
  }

  // 1) 统计哪些标题规范键出现 >= 2 次，优先按系列标题聚合。
  final keyGroups = <String, List<OrganizeSeriesCandidate>>{};
  final groupReasons = <String, SeriesMergeReason>{};
  final assigned = <String>{};

  final titleKeyCounts = <String, int>{};
  for (final key in titleKeyById.values) {
    titleKeyCounts[key] = (titleKeyCounts[key] ?? 0) + 1;
  }

  for (final c in candidates) {
    final tKey = titleKeyById[c.id];
    if (tKey != null && (titleKeyCounts[tKey] ?? 0) >= 2) {
      keyGroups.putIfAbsent(tKey, () => <OrganizeSeriesCandidate>[]).add(c);
      groupReasons[tKey] = SeriesMergeReason.sameNormalizedTitle;
      assigned.add(c.id);
    }
  }

  // 2) 对未命中标题聚合的散落系列，检查其书籍标题是否指向同一系列（如分散在网盘A/网盘B的同系列 EPUB）。
  final bookGroups = <String, List<OrganizeSeriesCandidate>>{};
  for (final c in candidates) {
    if (assigned.contains(c.id)) continue;
    final bKey = bookKeyById[c.id];
    if (bKey == null) continue;
    if (keyGroups.containsKey(bKey)) {
      keyGroups[bKey]!.add(c);
      groupReasons[bKey] = SeriesMergeReason.bookTitleMatch;
      assigned.add(c.id);
      continue;
    }
    bookGroups.putIfAbsent(bKey, () => <OrganizeSeriesCandidate>[]).add(c);
  }
  for (final c in candidates) {
    if (assigned.contains(c.id)) continue;
    final tKey = titleKeyById[c.id];
    if (tKey != null && bookGroups.containsKey(tKey)) {
      final list = bookGroups[tKey]!;
      if (!list.any((e) => e.id == c.id)) list.add(c);
    }
  }
  for (final entry in bookGroups.entries) {
    if (entry.value.length < 2) continue;
    keyGroups[entry.key] = entry.value;
    groupReasons[entry.key] = SeriesMergeReason.bookTitleMatch;
    for (final c in entry.value) {
      assigned.add(c.id);
    }
  }

  // 3) 作者校验前缀归并：针对带不同副标题的同作者散卷（如 "作品名：上篇" 与 "作品名"）。
  final unassigned = candidates.where((c) => !assigned.contains(c.id)).toList();
  if (unassigned.isNotEmpty) {
    _mergeAuthorPrefixMatches(
      unassigned: unassigned,
      allCandidates: candidates,
      keyGroups: keyGroups,
      groupReasons: groupReasons,
      titleKeyById: titleKeyById,
      cleanTitleById: cleanTitleById,
      assigned: assigned,
    );
  }

  // 4) 产出预览建议（跳过整组全部已锁定的系列，尊重用户手工整理结果）。
  final suggestions = <SeriesMergeSuggestion>[];
  for (final entry in keyGroups.entries) {
    final members = entry.value;
    if (members.length < 2 || members.every((m) => m.metadataLocked)) continue;

    final sorted = List<OrganizeSeriesCandidate>.from(members)
      ..sort(_compareAnchorPriority);
    final anchor = sorted.first;
    final suggestedTitle = _chooseSuggestedTitle(sorted, anchor, entry.key);
    var totalBooks = 0;
    for (final m in sorted) {
      totalBooks += m.booksCount;
    }
    suggestions.add(
      SeriesMergeSuggestion(
        targetSeriesId: anchor.id,
        sourceSeriesIds: sorted.map((m) => m.id).toList(growable: false),
        suggestedTitle: suggestedTitle,
        totalBooksCount: totalBooks,
        memberTitles: sorted.map((m) => m.title).toList(growable: false),
        reason:
            groupReasons[entry.key] ?? SeriesMergeReason.sameNormalizedTitle,
      ),
    );
  }

  suggestions.sort((a, b) {
    final c = b.totalBooksCount.compareTo(a.totalBooksCount);
    if (c != 0) return c;
    return a.suggestedTitle.compareTo(b.suggestedTitle);
  });
  return List<SeriesMergeSuggestion>.unmodifiable(suggestions);
}

void _mergeAuthorPrefixMatches({
  required List<OrganizeSeriesCandidate> unassigned,
  required List<OrganizeSeriesCandidate> allCandidates,
  required Map<String, List<OrganizeSeriesCandidate>> keyGroups,
  required Map<String, SeriesMergeReason> groupReasons,
  required Map<String, String> titleKeyById,
  required Map<String, String> cleanTitleById,
  required Set<String> assigned,
}) {
  final anchors =
      allCandidates
          .where((c) => c.authors.isNotEmpty && titleKeyById.containsKey(c.id))
          .toList()
        ..sort(
          (a, b) =>
              titleKeyById[a.id]!.length.compareTo(titleKeyById[b.id]!.length),
        );

  for (final item in unassigned) {
    if (assigned.contains(item.id) || item.authors.isEmpty) continue;
    final itemClean = normalizeFullWidthAscii(
      cleanTitleById[item.id] ?? item.title,
    ).trim();
    final itemAuthors = _normalizedAuthors(item.authors);
    if (itemAuthors.isEmpty) continue;

    for (final anchor in anchors) {
      if (anchor.id == item.id) continue;
      final anchorClean = normalizeFullWidthAscii(
        cleanTitleById[anchor.id] ?? anchor.title,
      ).trim();
      final anchorKey = titleKeyById[anchor.id]!;
      if (anchorClean.length >= itemClean.length) continue;
      if (!_isPrefixWithDelimiter(itemClean, anchorClean)) continue;
      if (_normalizedAuthors(anchor.authors)
          .intersection(itemAuthors)
          .isEmpty) {
        continue;
      }

      if (keyGroups.containsKey(anchorKey)) {
        keyGroups[anchorKey]!.add(item);
        assigned.add(item.id);
      } else if (!assigned.contains(anchor.id)) {
        keyGroups[anchorKey] = <OrganizeSeriesCandidate>[anchor, item];
        groupReasons[anchorKey] = SeriesMergeReason.authorPrefixMatch;
        assigned
          ..add(anchor.id)
          ..add(item.id);
      }
      break;
    }
  }
}

bool _isPrefixWithDelimiter(String full, String prefix) {
  if (!full.toLowerCase().startsWith(prefix.toLowerCase())) return false;
  if (full.length <= prefix.length) return false;
  final nextChar = full[prefix.length];
  return nextChar == ' ' ||
      nextChar == ':' ||
      nextChar == '：' ||
      nextChar == '-' ||
      nextChar == '—' ||
      nextChar == '(' ||
      nextChar == '[' ||
      nextChar == '·' ||
      nextChar == '・' ||
      nextChar == '~';
}

Set<String> _normalizedAuthors(List<String> authors) => <String>{
  for (final a in authors)
    if (a.trim().isNotEmpty) normalizeFullWidthAscii(a).trim().toLowerCase(),
};

String? _consensusBookCanonicalKey(List<String> bookNames) {
  if (bookNames.isEmpty) return null;
  String? sharedKey;
  var anyVolumeToken = false;
  for (final name in bookNames) {
    final parsed = parseComicTitleAndVolume(name);
    if (parsed.seriesTitle.isEmpty) return null;
    if (parsed.hasVolumeToken) anyVolumeToken = true;
    final key = canonicalKeyFromCleanTitle(parsed.seriesTitle);
    if (key.isEmpty) return null;
    if (sharedKey == null) {
      sharedKey = key;
    } else if (sharedKey != key) {
      return null;
    }
  }
  return anyVolumeToken ? sharedKey : null;
}

bool _isValidCanonicalKey(String key) {
  if (key.isEmpty) return false;
  final hasNonAscii = key.codeUnits.any((c) => c > 0x7F);
  return hasNonAscii ? key.length >= 2 : key.length >= 3;
}

int _compareAnchorPriority(
  OrganizeSeriesCandidate a,
  OrganizeSeriesCandidate b,
) {
  if (a.metadataLocked != b.metadataLocked) {
    return a.metadataLocked ? -1 : 1;
  }
  final booksCmp = b.booksCount.compareTo(a.booksCount);
  if (booksCmp != 0) return booksCmp;

  final aClean = !parseComicTitleAndVolume(a.title).hasVolumeToken;
  final bClean = !parseComicTitleAndVolume(b.title).hasVolumeToken;
  if (aClean != bClean) return aClean ? -1 : 1;

  final createdCmp = a.createdAt.compareTo(b.createdAt);
  if (createdCmp != 0) return createdCmp;
  return a.id.compareTo(b.id);
}

String _chooseSuggestedTitle(
  List<OrganizeSeriesCandidate> sorted,
  OrganizeSeriesCandidate anchor,
  String groupKey,
) {
  if (anchor.metadataLocked && anchor.title.trim().isNotEmpty) {
    return anchor.title.trim();
  }
  for (final m in sorted) {
    final parsed = parseComicTitleAndVolume(m.title);
    if (!parsed.hasVolumeToken &&
        !isGenericComicFolderName(m.title) &&
        parsed.seriesTitle.isNotEmpty &&
        canonicalKeyFromCleanTitle(parsed.seriesTitle) == groupKey) {
      return parsed.seriesTitle;
    }
  }
  for (final m in sorted) {
    final parsed = parseComicTitleAndVolume(m.title);
    if (parsed.seriesTitle.isNotEmpty &&
        !isGenericComicFolderName(parsed.seriesTitle) &&
        canonicalKeyFromCleanTitle(parsed.seriesTitle) == groupKey) {
      return parsed.seriesTitle;
    }
  }
  for (final m in sorted) {
    for (final name in m.bookNames) {
      final parsed = parseComicTitleAndVolume(name);
      if (parsed.seriesTitle.isNotEmpty &&
          canonicalKeyFromCleanTitle(parsed.seriesTitle) == groupKey) {
        return parsed.seriesTitle;
      }
    }
  }
  return anchor.title.trim();
}
