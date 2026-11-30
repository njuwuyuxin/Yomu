part of 'series_detail_screen.dart';

/// 系列详情页的书籍多选与批量操作（标记已读/未读、加入阅读列表、本地移至其他系列）。
mixin _SeriesDetailBatch on ConsumerState<SeriesDetailScreen> {
  String get seriesId;
  String? get _readSourceKey;
  SeriesQuery _seriesQuery(String? sourceKey);
  SeriesBooksQuery _booksQuery(String? sourceKey);

  bool _batchBusy = false;

  Future<void> _markSelectedBooks({required bool read}) async {
    final ids = ref.read(bookSelectionProvider).ids.toList();
    await _markBooks(ids, read: read);
    ref.read(bookSelectionProvider.notifier).exit();
  }

  Future<void> _addSelectedBooksToReadList() async {
    final ids = ref.read(bookSelectionProvider).ids.toList();
    if (ids.isEmpty || _batchBusy) return;
    final changed = await showReadListPickerSheet(
      context,
      bookIds: ids,
      sourceKey: _readSourceKey,
    );
    if (changed && mounted) {
      ref.read(bookSelectionProvider.notifier).exit();
    }
  }

  Future<void> _moveSelectedBooksToSeries() async {
    final ids = ref.read(bookSelectionProvider).ids.toList();
    if (ids.isEmpty || _batchBusy) return;
    final res = await pickAndMoveLocalBooks(
      context,
      ref,
      bookIds: ids,
      currentSeriesId: seriesId,
    );
    if (!res.moved || !mounted) return;
    ref.read(bookSelectionProvider.notifier).exit();
    if (res.emptiedSeriesIds.contains(seriesId)) {
      unawaited(Navigator.of(context).maybePop());
    }
  }

  Future<void> _markManyBooks(List<String> bookIds, {required bool read}) =>
      _markBooks(bookIds, read: read);

  Future<void> _markBooks(List<String> bookIds, {required bool read}) async {
    if (bookIds.isEmpty || _batchBusy || !mounted) return;
    final sourceKey = _readSourceKey;
    setState(() => _batchBusy = true);
    final byId = <String, Book>{
      for (final book
          in ref
                  .read(seriesBooksProvider(_booksQuery(sourceKey)))
                  .value
                  ?.items ??
              const <Book>[])
        book.id: book,
    };
    final reader = ref.read(bookReadProvider.notifier);
    var failed = 0;
    for (final id in bookIds) {
      final book = byId[id];
      if (book == null) continue;
      try {
        await reader.setRead(
          id,
          read: read,
          pagesCount: book.pagesCount,
          seriesId: seriesId,
          sourceKey: sourceKey,
        );
      } on ShelfFailure {
        failed++;
      }
    }
    if (!mounted) return;
    setState(() => _batchBusy = false);
    ref.invalidate(seriesBooksProvider);
    ref.invalidate(seriesDetailProvider(_seriesQuery(sourceKey)));
    final l10n = AppLocalizations.of(context);
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            failed == 0
                ? (read
                      ? l10n.batchMarkedRead(bookIds.length - failed)
                      : l10n.batchMarkedUnread(bookIds.length - failed))
                : l10n.batchPartialDone(bookIds.length - failed, failed),
          ),
        ),
      );
  }
}
