part of '../comic_reader_page.dart';

/// A chapter request can be promoted to foreground without starting another
/// whole-chapter download. No signed resource URLs are persisted.
class _ComicFlight {
  final request = BackendRequest();
  final age = Stopwatch()..start();
  late final Future<List<ComicImage>?> pages;
  bool done = false;
  bool failed = false;
}

extension _ComicReaderPrefetch on _ComicReaderPageState {
  void _clearAhead() {
    for (final flight in _ahead.values) {
      flight.request.cancel();
    }
    _ahead.clear();
  }

  void _warmNext() {
    if (!mounted ||
        !_appActive ||
        _preload == 0 ||
        _spans.isEmpty ||
        _loading ||
        widget.offlineOnly ||
        _nextImageRequest != null ||
        _nextChapterError != null) {
      return;
    }
    final end = math.min(widget.chapters.length - 1, _chapterIndex + _preload);
    // Only one speculative chapter in flight. Core-backed chapters may
    // already contain hundreds of requests, so don't fan out across books.
    if (_ahead.values.any((f) => !f.done)) return;
    for (var i = _spans.last.chapter + 1; i <= end; i++) {
      final existing = _ahead[i];
      if (existing != null) {
        if (existing.failed) break;
        continue;
      }
      final chapter = widget.chapters[i];
      if (chapter.disabled) break;
      final flight = _ComicFlight();
      _ahead[i] = flight;
      flight.pages = _requestChapterImages(
        chapter,
        flight.request,
      ).then<List<ComicImage>?>((pages) => pages, onError: (Object _) => null);
      unawaited(
        flight.pages.then((pages) {
          flight.done = true;
          flight.failed = pages == null;
          if (!mounted || !identical(_ahead[i], flight)) return;
          if (pages == null) return;
          flight.age.reset();
          _warmNext();
        }),
      );
      break;
    }
  }

  Future<List<ComicImage>> _takeChapter(
    int index,
    BackendRequest request,
  ) async {
    final flight = _ahead.remove(index);
    if (flight != null &&
        (!flight.done || flight.age.elapsed < const Duration(minutes: 2))) {
      final cancel = flight.request.cancel;
      if (request.register(cancel)) {
        try {
          final pages = await flight.pages;
          if (pages != null) return pages;
        } finally {
          request.unregister(cancel);
        }
      }
    }
    if (request.isCancelled) throw BackendRequestAborted('请求已取消');
    return _requestChapterImages(widget.chapters[index], request);
  }

  void _setContinuous(bool value) {
    _continuous = value;
    if (value) {
      _scheduleRestore();
      return;
    }
    _nextImageRequest?.cancel();
    _nextImageRequest = null;
    _nextChapterError = null;
    if (_spans.length <= 1) return;
    // Detach joined chapters without a network round trip or losing the
    // current page. All indices in the reader now refer to this chapter.
    final span = _spanAt(_visiblePage);
    final end = span.start + span.length;
    final position = (_logicalPosition() - span.start).clamp(
      0.0,
      span.length.toDouble(),
    );
    final ready = [
      for (final page in _readyImages)
        if (page >= span.start && page < end) page - span.start,
    ];
    _cancelRefreshes();
    ++_loadGeneration;
    _images = _images.sublist(span.start, end);
    _ratios = _ratios.sublist(span.start, end);
    _readyImages
      ..clear()
      ..addAll(ready);
    _spans
      ..clear()
      ..add((chapter: span.chapter, start: 0, length: span.length));
    _spreads = null;
    _visiblePage -= span.start;
    _lastReadPage = _visiblePage;
    _lastPosition = position;
    _progressReady = _readyImages.contains(_visiblePage);
    _resetComicLayout(position);
    _clearAhead();
  }

  void _resetComicLayout(double position) {
    _pageController?.dispose();
    _pageController = null;
    _layout = null;
    _previousLayout = null;
    _restoring = true;
    _restoreAnchor = _pagedMode ? null : position;
    ++_layoutRevision;
    ++_restoreTicket;
  }

  void _syncSpreads() {
    final dual =
        _autoDual && _wide && _chosenMode != ComicReadingMode.pageVertical;
    if (dual == _dualActive) return;
    final page = _visiblePage;
    _dualActive = dual;
    if (_images.isNotEmpty) _resetComicLayout(page.toDouble());
  }
}
