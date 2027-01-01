/// Map physical turns to logical pages. An odd final page always stands
/// alone, even when the following chapter has already been appended.
class ComicSpreads {
  ComicSpreads(Iterable<int> lengths) {
    var start = 0;
    for (final length in lengths) {
      for (var local = 0; local < length; local += 2) {
        final index = start + local;
        final paired = local + 1 < length;
        _turns.add(_pages.length);
        if (paired) _turns.add(_pages.length);
        _pages.add((first: index, second: paired ? index + 1 : null));
      }
      start += length;
    }
  }

  final _pages = <({int first, int? second})>[];
  final _turns = <int>[];
  int get length => _pages.length;
  int turnOf(int page) => _turns[page];
  ({int first, int? second}) operator [](int turn) => _pages[turn];
}
